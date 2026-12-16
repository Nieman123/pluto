import { onDocumentWritten } from 'firebase-functions/v2/firestore';
import { FieldValue, getFirestore, type Firestore } from 'firebase-admin/firestore';
import { workerPolicy } from './ticketing/cost-policy';

// Festival hubs unlock for anyone who holds a usable ticket to one of the
// festival's linked events. Access lives in festivalAccess/{festivalId}_{uid}
// so Firestore rules can check it with a single exists() call.
export const festivalAccessCollection = 'festivalAccess';
export const festivalFollowsCollection = 'festivalFollows';
export const festivalFavoritesCollection = 'festivalFavorites';

export function festivalAccessId(festivalId: string, uid: string) {
  return `${festivalId}_${uid}`;
}

/** Mirrors the "usable" checks in the My tickets API that matter for access. */
export function ticketGrantsFestival(ticket: any, order: any): boolean {
  if (!ticket || ticket.status !== 'valid' || ticket.refunded === true) return false;
  if (order?.financialBlocked) return false;
  if (ticket.rsvp && order?.rsvpStatus !== 'approved') return false;
  return true;
}

export function eventIdsOf(festival: any): string[] {
  return Array.isArray(festival?.eventIds)
    ? [...new Set(festival.eventIds.filter((id: unknown) => typeof id === 'string' && id.length > 0) as string[])]
    : [];
}

/** Recomputes the ticket-derived access for one user and one festival. */
export async function syncFestivalAccess(db: Firestore, festivalId: string, eventIds: string[], uid: string) {
  const linked = new Set(eventIds);
  const tickets = (await db.collection('ticketingTickets').where('ownerUid', '==', uid).get()).docs
    .map(doc => doc.data())
    .filter(ticket => linked.has(ticket.eventId) && ticket.status === 'valid');
  let hasTicket = false;
  for (const ticket of tickets) {
    const order = ticket.orderId ? (await db.collection('ticketingOrders').doc(ticket.orderId).get()).data() : undefined;
    if (ticketGrantsFestival(ticket, order)) { hasTicket = true; break; }
  }
  const ref = db.collection(festivalAccessCollection).doc(festivalAccessId(festivalId, uid));
  return db.runTransaction(async tx => {
    const existing = (await tx.get(ref)).data();
    const sources: Record<string, boolean> = { ...(existing?.sources || {}) };
    if (hasTicket) sources.ticket = true; else delete sources.ticket;
    if (!Object.values(sources).some(Boolean)) {
      if (existing) tx.delete(ref);
      return false;
    }
    if (existing?.sources?.ticket === sources.ticket) return true;
    tx.set(ref, { uid, festivalId, sources, updatedAt: FieldValue.serverTimestamp() }, { merge: false });
    return true;
  });
}

async function festivalsForEvent(db: Firestore, eventId: string) {
  return (await db.collection('festivals').where('eventIds', 'array-contains', eventId).get()).docs;
}

export async function syncTicketOwners(db: Firestore, eventId: string, uids: string[]) {
  if (!eventId || !uids.length) return 0;
  let synced = 0;
  for (const festival of await festivalsForEvent(db, eventId)) {
    for (const uid of uids) { await syncFestivalAccess(db, festival.id, eventIdsOf(festival.data()), uid); synced++; }
  }
  return synced;
}

/** Called when a festival's linked events change: re-check every ticket owner. */
export async function backfillFestivalAccess(db: Firestore, festivalId: string, eventIds: string[], touchedEventIds: string[]) {
  const owners = new Set<string>();
  for (const eventId of touchedEventIds) {
    const tickets = await db.collection('ticketingTickets').where('eventId', '==', eventId).get();
    tickets.docs.forEach(doc => { const uid = doc.data().ownerUid; if (typeof uid === 'string' && uid) owners.add(uid); });
  }
  for (const uid of owners) await syncFestivalAccess(db, festivalId, eventIds, uid);
  return owners.size;
}

export function ticketChangeAffectsAccess(before: any, after: any) {
  if (!before || !after) return true;
  return before.ownerUid !== after.ownerUid || before.status !== after.status ||
    before.eventId !== after.eventId || before.refunded !== after.refunded;
}

export function orderChangeAffectsAccess(before: any, after: any) {
  if (!before || !after) return false;
  return before.rsvpStatus !== after.rsvpStatus || Boolean(before.financialBlocked) !== Boolean(after.financialBlocked);
}

const options = { ...workerPolicy().serial, retry: true, timeoutSeconds: 120, maxInstances: 3 };

export const festivalTicketAccessWorker = onDocumentWritten({ ...options, document: 'ticketingTickets/{ticketId}' }, async event => {
  const before = event.data?.before.data(), after = event.data?.after.data();
  if (!ticketChangeAffectsAccess(before, after)) return;
  const uids = [...new Set([before?.ownerUid, after?.ownerUid].filter((uid): uid is string => typeof uid === 'string' && uid.length > 0))];
  const eventIds = [...new Set([before?.eventId, after?.eventId].filter((id): id is string => typeof id === 'string' && id.length > 0))];
  const db = getFirestore();
  for (const eventId of eventIds) await syncTicketOwners(db, eventId, uids);
});

export const festivalOrderAccessWorker = onDocumentWritten({ ...options, document: 'ticketingOrders/{orderId}' }, async event => {
  const before = event.data?.before.data(), after = event.data?.after.data();
  if (!orderChangeAffectsAccess(before, after)) return;
  const db = getFirestore();
  const tickets = await db.collection('ticketingTickets').where('orderId', '==', event.params.orderId).get();
  const byEvent = new Map<string, Set<string>>();
  tickets.docs.forEach(doc => {
    const { eventId, ownerUid } = doc.data();
    if (typeof eventId !== 'string' || typeof ownerUid !== 'string' || !ownerUid) return;
    if (!byEvent.has(eventId)) byEvent.set(eventId, new Set());
    byEvent.get(eventId)!.add(ownerUid);
  });
  for (const [eventId, uids] of byEvent) await syncTicketOwners(db, eventId, [...uids]);
});

export const festivalAccessBackfillWorker = onDocumentWritten({ ...options, timeoutSeconds: 540, maxInstances: 1, document: 'festivals/{festivalId}' }, async event => {
  const before = eventIdsOf(event.data?.before.data()), after = eventIdsOf(event.data?.after.data());
  if (!event.data?.after.exists) return; // Access docs for a deleted festival are inert; rules need the festival.
  const touched = [...new Set([...before, ...after])].filter(id => before.includes(id) !== after.includes(id));
  if (!touched.length) return;
  await backfillFestivalAccess(getFirestore(), event.params.festivalId, after, touched);
});

/** Account deletion: remove per-user festival records. */
export async function deleteFestivalUserData(db: Firestore, uid: string) {
  for (const name of [festivalAccessCollection, festivalFollowsCollection, festivalFavoritesCollection]) {
    const rows = await db.collection(name).where('uid', '==', uid).get();
    for (const row of rows.docs) await row.ref.delete();
  }
}
