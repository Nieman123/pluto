import { onDocumentWritten } from 'firebase-functions/v2/firestore';
import { onSchedule } from 'firebase-functions/v2/scheduler';
import { logger } from 'firebase-functions';
import { FieldValue, Timestamp, getFirestore, type Firestore } from 'firebase-admin/firestore';
import { getMessaging } from 'firebase-admin/messaging';
import { workerPolicy } from './ticketing/cost-policy';
import { festivalAccessCollection, festivalFavoritesCollection, festivalFollowsCollection } from './festival-access';

// Device tokens live in pushTokens/{tokenKey} = { uid, token, platform }.
// The app writes them; only these workers read them.
export const pushTokensCollection = 'pushTokens';

export type PushMessage = { title: string; body: string; route: string; data?: Record<string, string> };
export type PushSender = (tokens: string[], message: PushMessage) => Promise<{ sent: number; invalid: string[] }>;

const INVALID_TOKEN_CODES = new Set([
  'messaging/registration-token-not-registered',
  'messaging/invalid-registration-token',
  'messaging/invalid-argument',
]);

/** Sends through FCM in batches of 500 and reports tokens to forget. */
export const fcmSender: PushSender = async (tokens, message) => {
  let sent = 0;
  const invalid: string[] = [];
  for (let i = 0; i < tokens.length; i += 500) {
    const batch = tokens.slice(i, i + 500);
    const result = await getMessaging().sendEachForMulticast({
      tokens: batch,
      notification: { title: message.title, body: message.body },
      data: { route: message.route, ...(message.data || {}) },
      android: { priority: 'high', notification: { sound: 'default' } },
      // Explicit alert headers so iOS shows it right away, also when the app is closed.
      apns: { headers: { 'apns-push-type': 'alert', 'apns-priority': '10' }, payload: { aps: { sound: 'default' } } },
      webpush: { fcmOptions: { link: message.route } },
    });
    sent += result.successCount;
    result.responses.forEach((response, index) => {
      if (!response.success && INVALID_TOKEN_CODES.has(response.error?.code || '')) invalid.push(batch[index]);
    });
  }
  return { sent, invalid };
};

function unique(values: string[]) {
  return [...new Set(values.filter(value => typeof value === 'string' && value.length > 0))];
}

/** Every device token for these people, with the doc ids to prune later. */
export async function tokensFor(db: Firestore, uids: string[]) {
  const byToken = new Map<string, string>();
  const ids = unique(uids);
  for (let i = 0; i < ids.length; i += 30) {
    const rows = await db.collection(pushTokensCollection).where('uid', 'in', ids.slice(i, i + 30)).get();
    for (const row of rows.docs) {
      const token = row.data().token;
      if (typeof token === 'string' && token) byToken.set(token, row.id);
    }
  }
  return byToken;
}

export async function deliver(db: Firestore, uids: string[], message: PushMessage, send: PushSender = fcmSender) {
  const byToken = await tokensFor(db, uids);
  if (byToken.size === 0) return 0;
  const { sent, invalid } = await send([...byToken.keys()], message);
  for (const token of invalid) {
    const id = byToken.get(token);
    if (id) await db.collection(pushTokensCollection).doc(id).delete().catch(() => undefined);
  }
  return sent;
}

/** Holders always; followers too when the festival's updates are public. */
export async function updateAudience(db: Firestore, festivalId: string, festival: any) {
  const uids = (await db.collection(festivalAccessCollection).where('festivalId', '==', festivalId).get()).docs
    .map(doc => doc.data().uid as string);
  const updates = festival?.features?.updates;
  if (updates?.published === true && updates?.visibility === 'public') {
    const follows = await db.collection(festivalFollowsCollection).where('festivalId', '==', festivalId).get();
    uids.push(...follows.docs.map(doc => doc.data().uid as string));
  }
  return unique(uids);
}

export function shouldPushUpdate(update: any) {
  return !!update && update.isPublished === true && update.sendPush === true && !update.pushSentAt && !update.pushClaimedAt;
}

/** Sends one update's push at most once, even when the trigger retries. */
export async function pushFestivalUpdate(db: Firestore, festivalId: string, updateId: string, send: PushSender = fcmSender) {
  const ref = db.collection('festivals').doc(festivalId).collection('updates').doc(updateId);
  const claimed = await db.runTransaction(async tx => {
    const update = (await tx.get(ref)).data();
    if (!shouldPushUpdate(update)) return null;
    tx.update(ref, { pushClaimedAt: FieldValue.serverTimestamp() });
    return update;
  });
  if (!claimed) return null;
  const festival = (await db.collection('festivals').doc(festivalId).get()).data();
  if (!festival || festival.status !== 'live') {
    await ref.update({ pushSentAt: FieldValue.serverTimestamp(), pushRecipients: 0, pushSkipped: 'festival-not-live' });
    return 0;
  }
  const uids = await updateAudience(db, festivalId, festival);
  const title = `${festival.shortName || festival.name || 'Festival'}: ${String(claimed.title || 'Update').slice(0, 80)}`;
  const body = String(claimed.body || '').slice(0, 180) || 'Tap to read the update.';
  const sent = await deliver(db, uids, { title, body, route: `/festival/${festival.slug || festivalId}`, data: { festivalId, updateId } }, send);
  await ref.update({ pushSentAt: FieldValue.serverTimestamp(), pushRecipients: sent });
  logger.info('festival-update-push', { festivalId, updateId, audience: uids.length, sent });
  return sent;
}

export const festivalUpdatePushWorker = onDocumentWritten(
  { ...workerPolicy().serial, document: 'festivals/{festivalId}/updates/{updateId}' },
  async event => {
    if (!shouldPushUpdate(event.data?.after?.data())) return;
    await pushFestivalUpdate(getFirestore(), event.params.festivalId, event.params.updateId);
  },
);

/** Reminders go out for starred sets starting 10 to 15 minutes from now. */
export const REMINDER_LEAD_MS = 15 * 60_000;
export const REMINDER_WINDOW_MS = 5 * 60_000;

function millis(value: any): number | null {
  if (value instanceof Timestamp) return value.toMillis();
  if (value && typeof value.toMillis === 'function') return value.toMillis();
  if (typeof value === 'number') return value;
  return null;
}

export async function sendSetReminders(db: Firestore, now = Date.now(), send: PushSender = fcmSender) {
  let total = 0;
  const live = await db.collection('festivals').where('status', '==', 'live').get();
  for (const festivalDoc of live.docs) {
    const festival = festivalDoc.data();
    const start = millis(festival.startAt), end = millis(festival.endAt);
    // Cheap exit for every day that isn't festival weekend.
    if (start === null || end === null || now < start - REMINDER_LEAD_MS - 60 * 60_000 || now > end) continue;
    const from = Timestamp.fromMillis(now + REMINDER_LEAD_MS - REMINDER_WINDOW_MS);
    const to = Timestamp.fromMillis(now + REMINDER_LEAD_MS);
    const sets = await festivalDoc.ref.collection('sets').where('startAt', '>', from).where('startAt', '<=', to).get();
    const stages = new Map((await festivalDoc.ref.collection('stages').get()).docs.map(doc => [doc.id, doc.data().name as string]));
    for (const setDoc of sets.docs) {
      const set = setDoc.data();
      if (set.isPublished !== true) continue;
      const claimed = await db.runTransaction(async tx => {
        const fresh = (await tx.get(setDoc.ref)).data();
        if (!fresh || millis(fresh.reminderSentFor) === millis(fresh.startAt)) return false;
        tx.update(setDoc.ref, { reminderSentFor: fresh.startAt });
        return true;
      });
      if (!claimed) continue;
      const favorites = await db.collection(festivalFavoritesCollection).where('setIds', 'array-contains', setDoc.id).get();
      const uids = favorites.docs.map(doc => doc.data()).filter(row => row.festivalId === festivalDoc.id).map(row => row.uid as string);
      if (uids.length === 0) continue;
      const stage = stages.get(set.stageId);
      total += await deliver(db, uids, {
        title: `Starting in 15 minutes: ${String(set.title || 'Your set').slice(0, 80)}`,
        body: stage ? `${stage} · ${festival.shortName || festival.name || ''}`.trim() : `${festival.shortName || festival.name || 'Festival'}`,
        route: `/festival/${festival.slug || festivalDoc.id}`,
        data: { festivalId: festivalDoc.id, setId: setDoc.id },
      }, send);
    }
  }
  return total;
}

/**
 * Posts updates that were written ahead of time (scheduledFor, set by the
 * admin connector) once their time comes. Publishing triggers the normal
 * update push worker, so a scheduled post pushes exactly like a manual one.
 */
export async function publishScheduledUpdates(db: Firestore, now = Date.now()) {
  let published = 0;
  const festivals = await db.collection('festivals').where('status', 'in', ['draft', 'live']).get();
  for (const festivalDoc of festivals.docs) {
    const due = await festivalDoc.ref.collection('updates').where('scheduledFor', '<=', Timestamp.fromMillis(now)).get();
    for (const updateDoc of due.docs) {
      const posted = await db.runTransaction(async tx => {
        const fresh = (await tx.get(updateDoc.ref)).data();
        const at = millis(fresh?.scheduledFor);
        if (!fresh || at === null || at > now) return false;
        tx.update(updateDoc.ref, fresh.isPublished === true ? { scheduledFor: null } : {
          isPublished: true, publishedAt: Timestamp.fromMillis(now), scheduledFor: null, postedFromSchedule: Timestamp.fromMillis(at),
          updatedAt: FieldValue.serverTimestamp(),
        });
        return fresh.isPublished !== true;
      });
      if (posted) { published++; logger.info('festival-scheduled-update-posted', { festivalId: festivalDoc.id, updateId: updateDoc.id }); }
    }
  }
  return published;
}

export const festivalSetReminderWorker = onSchedule(
  { ...workerPolicy().serial, schedule: 'every 5 minutes', timeoutSeconds: 120, maxInstances: 1 },
  async () => {
    await publishScheduledUpdates(getFirestore());
    const sent = await sendSetReminders(getFirestore());
    if (sent > 0) logger.info('festival-set-reminders', { sent });
  },
);

/** A set's slot, for spotting moves: start time (to the minute) and stage. */
export function setSlotKey(set: any): string | null {
  const start = millis(set?.startAt);
  if (!set || set.isPublished !== true || start === null) return null;
  return `${Math.floor(start / 60_000)}@${String(set.stageId || '')}`;
}

function clock(ms: number, timeZone: string) {
  return new Intl.DateTimeFormat('en-US', { timeZone, weekday: 'short', hour: 'numeric', minute: '2-digit' }).format(new Date(ms));
}

/**
 * When a published set moves to a new time or stage, tells the people who
 * starred it. Sent once per new slot, even when the trigger retries, and
 * only while the festival is live (schedule drafting months ahead stays
 * quiet).
 */
export async function pushSetChange(db: Firestore, festivalId: string, setId: string, before: any, after: any, send: PushSender = fcmSender) {
  const was = setSlotKey(before), now = setSlotKey(after);
  if (!was || !now || was === now) return null;
  const ref = db.collection('festivals').doc(festivalId).collection('sets').doc(setId);
  const claimed = await db.runTransaction(async tx => {
    const fresh = (await tx.get(ref)).data();
    const key = setSlotKey(fresh);
    if (!key || key !== now || fresh?.changeAlertFor === key) return false;
    tx.update(ref, { changeAlertFor: key });
    return true;
  });
  if (!claimed) return null;
  const festival = (await db.collection('festivals').doc(festivalId).get()).data();
  if (!festival || festival.status !== 'live') return 0;
  const favorites = await db.collection(festivalFavoritesCollection).where('setIds', 'array-contains', setId).get();
  const uids = favorites.docs.map(doc => doc.data()).filter(row => row.festivalId === festivalId).map(row => row.uid as string);
  if (uids.length === 0) return 0;
  const timeZone = typeof festival.timezone === 'string' && festival.timezone ? festival.timezone : 'America/New_York';
  const stages = new Map((await db.collection('festivals').doc(festivalId).collection('stages').get()).docs.map(doc => [doc.id, doc.data().name as string]));
  const startNow = millis(after.startAt)!, startWas = millis(before.startAt)!;
  const stageNow = stages.get(after.stageId) || '';
  const moved = before.stageId !== after.stageId;
  const timeChanged = Math.floor(startNow / 60_000) !== Math.floor(startWas / 60_000);
  const parts = [`Now ${clock(startNow, timeZone)}${stageNow ? ` on ${stageNow}` : ''}`];
  if (timeChanged) parts.push(`(was ${clock(startWas, timeZone)})`);
  else if (moved && stages.get(before.stageId)) parts.push(`(was ${stages.get(before.stageId)})`);
  const sent = await deliver(db, uids, {
    title: `${timeChanged ? 'Time change' : 'Stage change'}: ${String(after.title || 'A set you starred').slice(0, 80)}`,
    body: parts.join(' '),
    route: `/festival/${festival.slug || festivalId}`,
    data: { festivalId, setId },
  }, send);
  logger.info('festival-set-change-push', { festivalId, setId, audience: uids.length, sent });
  return sent;
}

export const festivalSetChangePushWorker = onDocumentWritten(
  { ...workerPolicy().serial, document: 'festivals/{festivalId}/sets/{setId}' },
  async event => {
    const before = event.data?.before?.data(), after = event.data?.after?.data();
    if (!before || !after) return;
    await pushSetChange(getFirestore(), event.params.festivalId, event.params.setId, before, after);
  },
);

export async function deletePushTokens(db: Firestore, uid: string) {
  const rows = await db.collection(pushTokensCollection).where('uid', '==', uid).get();
  for (const row of rows.docs) await row.ref.delete();
}
