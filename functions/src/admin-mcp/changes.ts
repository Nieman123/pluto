// Preview, apply and undo for festival content edits. Every change is saved
// in mcpChanges before anything is written: the preview, who asked, the exact
// before and after values, and later when it was applied or undone. That
// record is both the audit trail and what undo restores from.
import { randomBytes } from 'node:crypto';
import { FieldValue, Timestamp, type DocumentData, type Firestore, type Transaction } from 'firebase-admin/firestore';
import { updateAudience } from '../festival-push';
import { festivalFavoritesCollection } from '../festival-access';
import {
  type Context, type Doc, type EditableCollection, type PlannedOp, type RequestedOp, type Values,
  PlanError, describeReverse, editableCollections, fingerprint, managedValues, planChanges, reversePlan, specs,
} from './content';
import { validTimeZone } from './time';

export const changesCollection = 'mcpChanges';
export const PREVIEW_TTL_MS = 15 * 60_000;
const UNAPPLIED_KEEP_MS = 7 * 86400_000;

export interface Actor { uid: string; email: string }
export class ChangeError extends Error {}
const fail = (message: string): never => { throw new ChangeError(message); };

const key = (op: { collection: string; id: string }) => `${op.collection}:${op.id}`;
const newChangeId = () => `chg_${randomBytes(9).toString('base64url')}`;

/** Firestore cannot store undefined. */
function clean<T>(value: T): T {
  if (Array.isArray(value)) return value.map(clean) as T;
  if (value && typeof value === 'object' && !(value instanceof Timestamp) && !(value as object).constructor?.name?.includes('Transform')) {
    return Object.fromEntries(Object.entries(value).filter(([, v]) => v !== undefined).map(([k, v]) => [k, clean(v)])) as T;
  }
  return value;
}

export async function findFestival(db: Firestore, festival: string) {
  const value = String(festival || '').trim();
  if (!value) fail('Say which festival (id or slug). list_festivals shows them.');
  if (/^[A-Za-z0-9_-]{1,128}$/.test(value)) {
    const byId = await db.collection('festivals').doc(value).get();
    if (byId.exists) return byId;
  }
  const bySlug = await db.collection('festivals').where('slug', '==', value.toLowerCase()).limit(2).get();
  if (bySlug.size === 1) return bySlug.docs[0];
  return fail(`No festival "${value}". list_festivals shows them.`);
}

export async function loadContext(db: Firestore, festivalId: string, now = Date.now()) {
  const ref = db.collection('festivals').doc(festivalId);
  const [festivalSnap, stagesSnap, pinsSnap, ...collections] = await Promise.all([
    ref.get(), ref.collection('stages').get(), ref.collection('mapPins').get(),
    ...editableCollections.map(c => ref.collection(c).get()),
  ]);
  if (!festivalSnap.exists) fail('Festival not found.');
  const festival = festivalSnap.data()!;
  const docs = Object.fromEntries(editableCollections.map((c, i) => [c, collections[i].docs.map(d => ({ id: d.id, values: managedValues(c, d.data()), raw: d.data() }) as Doc)])) as Record<EditableCollection, Doc[]>;
  const context: Context = {
    timeZone: validTimeZone(festival.timezone), now, festivalLive: festival.status === 'live', docs,
    stages: stagesSnap.docs.map(d => ({ id: d.id, name: String(d.data().name || 'Stage'), sortOrder: Number(d.data().sortOrder) || 0 }))
      .sort((a, b) => a.sortOrder - b.sortOrder).map(({ id, name }) => ({ id, name })),
    mapPins: pinsSnap.docs.map(d => ({ id: d.id, title: String(d.data().title || 'Pin') })),
    newId: () => ref.collection('sets').doc().id,
  };
  return { ref, festival, context };
}

/** Same audience as festivalSetChangePushWorker: people who starred each set in this festival. */
async function setChangeAudience(db: Firestore, festivalId: string, setIds: string[]) {
  let total = 0;
  for (const id of setIds) {
    const rows = await db.collection(festivalFavoritesCollection).where('setIds', 'array-contains', id).get();
    total += rows.docs.filter(row => row.data().festivalId === festivalId).length;
  }
  return total;
}

function previewText(change: { lines: string[]; warnings: string[]; notices: string[] }) {
  return [...change.lines, ...change.warnings.map(w => `WARNING: ${w}`), ...change.notices].join('\n');
}

export async function previewEdit(db: Firestore, actor: Actor, festival: string, summary: string, requested: RequestedOp[], now = Date.now()) {
  const festivalDoc = await findFestival(db, festival);
  const { ref, festival: data, context } = await loadContext(db, festivalDoc.id, now);
  let plan;
  try { plan = planChanges(requested, context); } catch (error) { if (error instanceof PlanError) fail(error.message); throw error; }
  const notices: string[] = [];
  if (context.festivalLive && plan.movedPublishedSetIds.length) {
    const count = await setChangeAudience(db, festivalDoc.id, plan.movedPublishedSetIds);
    notices.push(count ? `PUSH: ${count} "time/stage change" notification(s) go to people who starred the ${plan.movedPublishedSetIds.length} moved set(s).` : 'PUSH: none (nobody starred the moved sets).');
  } else if (plan.movedPublishedSetIds.length) notices.push('PUSH: none (festival is not live, so moved sets stay quiet).');
  if (plan.pushUpdates) {
    const audience = (await updateAudience(db, festivalDoc.id, data)).length;
    notices.push(`PUSH: each posted update notifies about ${audience} people (ticket holders${data.features?.updates?.visibility === 'public' ? ' and followers' : ''}).`);
  }
  const baseline: Record<string, string> = {};
  const ops = plan.ops.map(op => {
    const doc = context.docs[op.collection].find(d => d.id === op.id);
    baseline[key(op)] = op.action === 'add' ? 'absent' : fingerprint(doc!.values);
    return op.action === 'remove' ? { ...op, raw: doc!.raw } : op;
  });
  const id = newChangeId();
  const record = clean({
    kind: 'edit', festivalId: festivalDoc.id, festivalName: String(data.name || festivalDoc.id), summary: String(summary || '').slice(0, 300),
    uid: actor.uid, email: actor.email, status: 'previewed', createdAt: Timestamp.fromMillis(now), expiresAt: Timestamp.fromMillis(now + PREVIEW_TTL_MS),
    deleteAfter: Timestamp.fromMillis(now + UNAPPLIED_KEEP_MS), timeZone: context.timeZone, ops, baseline,
    lines: plan.lines, warnings: plan.warnings, notices,
  });
  await db.collection(changesCollection).doc(id).set(record);
  return { changeId: id, festival: record.festivalName, expiresInMinutes: PREVIEW_TTL_MS / 60_000, preview: previewText(record), edits: ops.length, ref };
}

/** Converts plain planned values to what the app stores (times as Timestamps). */
function toStored(collection: EditableCollection, values: Values, keys = Object.keys(values)): DocumentData {
  const out: DocumentData = {};
  for (const k of keys) {
    const value = values[k];
    out[k] = specs[collection].fields[k]?.kind === 'time' && typeof value === 'number' ? Timestamp.fromMillis(value)
      : ['publishedAt', 'pushSentAt'].includes(k) && typeof value === 'number' ? Timestamp.fromMillis(value)
      : value === undefined ? FieldValue.delete() : value;
  }
  return out;
}

function writeOp(tx: Transaction, festivalRef: FirebaseFirestore.DocumentReference, op: PlannedOp & { raw?: DocumentData }, actor: Actor, changeId: string, now: number) {
  const ref = festivalRef.collection(op.collection).doc(op.id);
  const stamp = { updatedAt: FieldValue.serverTimestamp(), lastEditedBy: { via: 'claude', email: actor.email, changeId } };
  if (op.action === 'remove') { tx.delete(ref); return; }
  if (op.action === 'add') {
    if (op.raw) { tx.create(ref, { ...op.raw, ...stamp }); return; }
    const data: DocumentData = { ...toStored(op.collection, op.after!), createdAt: FieldValue.serverTimestamp(), ...stamp };
    if (op.collection === 'updates') {
      const scheduled = typeof op.after!.scheduledFor === 'number';
      data.isPublished = !scheduled;
      data.scheduledFor = scheduled ? Timestamp.fromMillis(op.after!.scheduledFor as number) : null;
      if (!scheduled) data.publishedAt = Timestamp.fromMillis(now);
    }
    tx.create(ref, data);
    return;
  }
  const data: DocumentData = { ...toStored(op.collection, op.after!, op.changed), ...stamp };
  // Clearing the schedule on a held-back update posts it now.
  if (op.collection === 'updates' && op.changed.includes('scheduledFor') && op.after!.scheduledFor === null && op.before!.isPublished !== true) {
    data.isPublished = true;
    data.publishedAt = Timestamp.fromMillis(now);
  }
  tx.update(ref, data);
}

export async function applyChange(db: Firestore, actor: Actor, changeId: string, now = Date.now()) {
  if (!/^chg_[A-Za-z0-9_-]{6,40}$/.test(String(changeId))) fail('That is not a change id from a preview.');
  const changeRef = db.collection(changesCollection).doc(changeId);
  return db.runTransaction(async tx => {
    const change = (await tx.get(changeRef)).data();
    if (!change) return fail('No such change. Preview it again.');
    if (change.uid !== actor.uid) fail('Only the person who previewed a change can apply it.');
    if (change.status === 'applied') fail('That change was already applied.');
    if (change.status !== 'previewed') fail(`That change is ${change.status}.`);
    if (change.expiresAt.toMillis() < now) fail('That preview expired (they last 15 minutes). Preview it again so you see the current schedule.');
    const festivalRef = db.collection('festivals').doc(change.festivalId);
    const ops = change.ops as (PlannedOp & { raw?: DocumentData })[];
    const original = change.undoOf ? db.collection(changesCollection).doc(change.undoOf) : null;
    const [festival, snaps, originalSnap] = await Promise.all([
      tx.get(festivalRef), Promise.all(ops.map(op => tx.get(festivalRef.collection(op.collection).doc(op.id)))), original ? tx.get(original) : null,
    ]);
    if (!festival.exists) fail('That festival no longer exists.');
    const conflicts = ops.filter((op, i) => {
      const now = snaps[i].exists ? fingerprint(managedValues(op.collection, snaps[i].data())) : 'absent';
      return now !== change.baseline[key(op)];
    });
    if (conflicts.length) {
      tx.update(changeRef, { status: 'conflict', conflictAt: Timestamp.fromMillis(now) });
      return { applied: false, conflicts: conflicts.map(op => `${specs[op.collection].label} "${op.title}"`) };
    }
    if (originalSnap && originalSnap.data()?.status !== 'applied') fail('The change being undone is no longer applied.');
    for (const op of ops) writeOp(tx, festivalRef, op, actor, changeId, now);
    tx.update(changeRef, { status: 'applied', appliedAt: Timestamp.fromMillis(now), deleteAfter: FieldValue.delete() });
    if (original) tx.update(original, { status: 'undone', undoneAt: Timestamp.fromMillis(now), undoneBy: changeId, undoneByEmail: actor.email });
    return { applied: true, conflicts: [], festivalId: change.festivalId, edits: ops.length, kind: change.kind as string, summary: change.summary as string };
  });
}

export async function previewUndo(db: Firestore, actor: Actor, changeId: string, now = Date.now()) {
  if (!/^chg_[A-Za-z0-9_-]{6,40}$/.test(String(changeId))) fail('That is not a change id.');
  const change = (await db.collection(changesCollection).doc(changeId).get()).data();
  if (!change) return fail('No such change.');
  if (change.status !== 'applied') fail(`Only applied changes can be undone (this one is ${change.status}).`);
  const { ref, context } = await loadContext(db, change.festivalId, now);
  const reverse = reversePlan(change.ops as PlannedOp[]).map(op => {
    const originalOp = (change.ops as (PlannedOp & { raw?: DocumentData })[]).find(o => key(o) === key(op))!;
    return op.action === 'add' && originalOp.raw ? { ...op, raw: originalOp.raw } : op;
  });
  const baseline: Record<string, string> = {};
  const edited: string[] = [];
  for (const op of reverse) {
    const current = context.docs[op.collection].find(d => d.id === op.id);
    baseline[key(op)] = current ? fingerprint(current.values) : 'absent';
    // Refuse to silently overwrite edits made after the original change.
    const expectedPresent = op.action !== 'add';
    if (!!current !== expectedPresent) { edited.push(`${specs[op.collection].label} "${op.title}" was ${current ? 're-added' : 'removed'} since`); continue; }
    if (op.action === 'update' && op.changed.some(k => fingerprint({ v: current!.values[k] } as Values) !== fingerprint({ v: op.before![k] } as Values))) {
      edited.push(`${specs[op.collection].label} "${op.title}" was edited again since`);
    }
  }
  if (edited.length) fail(`Can't undo cleanly: ${edited.join('; ')}. Make the fix as a new change instead.`);
  const id = newChangeId();
  const lines = describeReverse(reverse, context);
  const notices: string[] = [];
  if ((change.ops as PlannedOp[]).some(op => op.collection === 'updates' && op.action === 'add')) {
    notices.push('NOTE: removing a posted update takes it out of the app, but push notifications already delivered cannot be recalled.');
  }
  const movesBack = reverse.filter(op => op.collection === 'sets' && op.action === 'update' && op.before?.isPublished === true && op.after?.isPublished === true &&
    (op.before.startAt !== op.after.startAt || op.before.stageId !== op.after.stageId));
  if (context.festivalLive && movesBack.length) notices.push(`PUSH: people who starred the ${movesBack.length} set(s) moving back get another time/stage change notification.`);
  const record = clean({
    kind: 'undo', undoOf: changeId, festivalId: change.festivalId, festivalName: change.festivalName, summary: `Undo: ${change.summary || changeId}`.slice(0, 300),
    uid: actor.uid, email: actor.email, status: 'previewed', createdAt: Timestamp.fromMillis(now), expiresAt: Timestamp.fromMillis(now + PREVIEW_TTL_MS),
    deleteAfter: Timestamp.fromMillis(now + UNAPPLIED_KEEP_MS), timeZone: context.timeZone, ops: reverse, baseline, lines, warnings: [], notices,
  });
  await db.collection(changesCollection).doc(id).set(record);
  return { changeId: id, undoes: changeId, expiresInMinutes: PREVIEW_TTL_MS / 60_000, preview: previewText(record), ref };
}

export async function recentChanges(db: Firestore, festivalId: string | null, limit = 15) {
  const rows = await db.collection(changesCollection).orderBy('createdAt', 'desc').limit(100).get();
  return rows.docs.map(d => ({ id: d.id, ...d.data() }))
    .filter((c: DocumentData) => c.status !== 'previewed' && (!festivalId || c.festivalId === festivalId))
    .slice(0, limit)
    .map((c: DocumentData) => ({
      changeId: c.id, kind: c.kind, status: c.status, festival: c.festivalName, summary: c.summary, by: c.email,
      at: (c.appliedAt || c.createdAt)?.toDate?.().toISOString(), edits: (c.ops || []).length,
      ...(c.undoneBy ? { undoneBy: c.undoneBy } : {}), ...(c.undoOf ? { undoOf: c.undoOf } : {}),
      lines: (c.lines || []).slice(0, 12),
    }));
}
