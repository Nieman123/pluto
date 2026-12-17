const test = require('node:test');
const assert = require('node:assert/strict');
const { Timestamp } = require('firebase-admin/firestore');
const { pushFestivalUpdate, pushSetChange, sendSetReminders, setSlotKey, shouldPushUpdate, updateAudience, deletePushTokens } = require('../lib/festival-push');

// In-memory Firestore stand-in with subcollections, the filters these
// workers use, updates and transactions.
function fakeDb(seed = {}) {
  const data = new Map(Object.entries(seed));
  const value = v => (v && typeof v.toMillis === 'function' ? v.toMillis() : v);
  const ref = path => ({
    path, id: path.split('/').pop(),
    get: async () => snap(path),
    update: async fields => { data.set(path, { ...data.get(path), ...resolve(fields) }); },
    delete: async () => { data.delete(path); },
    collection: name => collection(`${path}/${name}`),
  });
  const resolve = fields => Object.fromEntries(Object.entries(fields).map(([k, v]) => [k, v && v.constructor && v.constructor.name === 'ServerTimestampTransform' || (v && typeof v === 'object' && 'methodName' in v) ? 'server-time' : v]));
  const snap = path => ({ id: path.split('/').pop(), exists: data.has(path), ref: ref(path), data: () => data.get(path) });
  const collection = prefix => {
    const filters = [];
    const query = {
      where(field, op, v) { filters.push([field, op, v]); return query; },
      doc: id => ref(`${prefix}/${id}`),
      async get() {
        const depth = prefix.split('/').length + 1;
        const docs = [...data.keys()].filter(p => p.startsWith(`${prefix}/`) && p.split('/').length === depth).filter(p => filters.every(([field, op, v]) => {
          const actual = value(data.get(p)[field]);
          if (op === '==') return actual === v;
          if (op === 'in') return v.includes(actual);
          if (op === 'array-contains') return Array.isArray(actual) && actual.includes(v);
          if (op === '>') return actual > value(v);
          if (op === '<=') return actual <= value(v);
          throw new Error(op);
        })).map(snap);
        return { docs, size: docs.length };
      },
    };
    return query;
  };
  return {
    data,
    collection,
    async runTransaction(fn) {
      return fn({ get: async r => snap(r.path), update: (r, fields) => data.set(r.path, { ...data.get(r.path), ...resolve(fields) }) });
    },
  };
}

function recorder(invalid = []) {
  const calls = [];
  const send = async (tokens, message) => { calls.push({ tokens: [...tokens].sort(), message }); return { sent: tokens.length - invalid.length, invalid }; };
  return { calls, send };
}

const live = { status: 'live', name: 'Manafest 2027', shortName: 'Manafest', slug: 'manafest-2027',
  features: { updates: { published: true, visibility: 'holders' } } };

test('only published updates marked for push, not yet sent, are pushed', () => {
  assert.equal(shouldPushUpdate({ isPublished: true, sendPush: true }), true);
  assert.equal(shouldPushUpdate({ isPublished: false, sendPush: true }), false);
  assert.equal(shouldPushUpdate({ isPublished: true, sendPush: false }), false);
  assert.equal(shouldPushUpdate({ isPublished: true, sendPush: true, pushSentAt: 1 }), false);
  assert.equal(shouldPushUpdate({ isPublished: true, sendPush: true, pushClaimedAt: 1 }), false);
});

test('update push goes to holders once, and prunes dead tokens', async () => {
  const db = fakeDb({
    'festivals/mf': live,
    'festivals/mf/updates/u1': { title: 'Gates open', body: 'Come on in', isPublished: true, sendPush: true },
    'festivalAccess/mf_a': { uid: 'a', festivalId: 'mf' },
    'festivalAccess/other_c': { uid: 'c', festivalId: 'other' },
    'festivalFollows/mf_f': { uid: 'f', festivalId: 'mf' },
    'pushTokens/k1': { uid: 'a', token: 'tok-a' },
    'pushTokens/k2': { uid: 'a', token: 'tok-dead' },
    'pushTokens/k3': { uid: 'c', token: 'tok-c' },
    'pushTokens/k4': { uid: 'f', token: 'tok-f' },
  });
  const { calls, send } = recorder(['tok-dead']);
  assert.equal(await pushFestivalUpdate(db, 'mf', 'u1', send), 1);
  assert.deepEqual(calls[0].tokens, ['tok-a', 'tok-dead']);
  assert.equal(calls[0].message.title, 'Manafest: Gates open');
  assert.equal(calls[0].message.route, '/festival/manafest-2027');
  assert.equal(db.data.has('pushTokens/k2'), false);
  assert.equal(db.data.get('festivals/mf/updates/u1').pushRecipients, 1);
  // A retry or a later edit never sends it again.
  assert.equal(await pushFestivalUpdate(db, 'mf', 'u1', send), null);
  assert.equal(calls.length, 1);
});

test('followers hear public updates too', async () => {
  const db = fakeDb({
    'festivalAccess/mf_a': { uid: 'a', festivalId: 'mf' },
    'festivalFollows/mf_f': { uid: 'f', festivalId: 'mf' },
  });
  assert.deepEqual(await updateAudience(db, 'mf', live), ['a']);
  const open = { ...live, features: { updates: { published: true, visibility: 'public' } } };
  assert.deepEqual((await updateAudience(db, 'mf', open)).sort(), ['a', 'f']);
});

test('set reminders reach people who starred the set, once per start time', async () => {
  const now = Date.UTC(2027, 8, 17, 23, 0);
  const at = minutes => Timestamp.fromMillis(now + minutes * 60_000);
  const db = fakeDb({
    'festivals/mf': { ...live, startAt: at(-600), endAt: at(3000) },
    'festivals/mf/stages/main': { name: 'Main Stage' },
    'festivals/mf/sets/s1': { title: 'Citron', stageId: 'main', startAt: at(13), isPublished: true },
    'festivals/mf/sets/s2': { title: 'Later', stageId: 'main', startAt: at(40), isPublished: true },
    'festivals/mf/sets/s3': { title: 'Draft', stageId: 'main', startAt: at(12), isPublished: false },
    'festivalFavorites/mf_a': { uid: 'a', festivalId: 'mf', setIds: ['s1', 's2', 's3'] },
    'festivalFavorites/mf_b': { uid: 'b', festivalId: 'mf', setIds: ['s2'] },
    'pushTokens/k1': { uid: 'a', token: 'tok-a' },
    'pushTokens/k2': { uid: 'b', token: 'tok-b' },
  });
  const { calls, send } = recorder();
  assert.equal(await sendSetReminders(db, now, send), 1);
  assert.deepEqual(calls.map(c => [c.tokens, c.message.title, c.message.body]), [[['tok-a'], 'Starting in 15 minutes: Citron', 'Main Stage · Manafest']]);
  assert.equal(await sendSetReminders(db, now + 60_000, send), 0);
  // Outside festival weekend nothing is queried beyond the festival list.
  assert.equal(await sendSetReminders(db, now + 30 * 86400_000, send), 0);
});

test('account deletion removes device tokens', async () => {
  const db = fakeDb({ 'pushTokens/k1': { uid: 'a', token: 't' }, 'pushTokens/k2': { uid: 'b', token: 'u' } });
  await deletePushTokens(db, 'a');
  assert.deepEqual([...db.data.keys()], ['pushTokens/k2']);
});

test('moving a starred set tells the people who starred it, once per new slot', async () => {
  const base = Date.UTC(2027, 8, 18, 2, 0); // Fri Sep 17, 10:00 PM in New York
  const at = minutes => Timestamp.fromMillis(base + minutes * 60_000);
  const before = { title: 'Citron', stageId: 'main', startAt: at(0), isPublished: true };
  const after = { ...before, startAt: at(90) };
  const db = fakeDb({
    'festivals/mf': live,
    'festivals/mf/stages/main': { name: 'Main Stage' },
    'festivals/mf/stages/grove': { name: 'Grove Stage' },
    'festivals/mf/sets/s1': after,
    'festivalFavorites/mf_a': { uid: 'a', festivalId: 'mf', setIds: ['s1'] },
    'festivalFavorites/mf_b': { uid: 'b', festivalId: 'mf', setIds: ['s9'] },
    'pushTokens/k1': { uid: 'a', token: 'tok-a' },
    'pushTokens/k2': { uid: 'b', token: 'tok-b' },
  });
  const { calls, send } = recorder();
  assert.equal(await pushSetChange(db, 'mf', 's1', before, after, send), 1);
  assert.deepEqual(calls.map(c => [c.tokens, c.message.title, c.message.body]), [[['tok-a'], 'Time change: Citron', 'Now Fri 11:30 PM on Main Stage (was Fri 10:00 PM)']]);
  // A retry, or the worker's own write, sends nothing more.
  assert.equal(await pushSetChange(db, 'mf', 's1', before, after, send), null);

  const grove = { ...after, stageId: 'grove' };
  db.data.set('festivals/mf/sets/s1', grove);
  assert.equal(await pushSetChange(db, 'mf', 's1', after, grove, send), 1);
  assert.equal(calls[1].message.title, 'Stage change: Citron');
  assert.equal(calls[1].message.body, 'Now Fri 11:30 PM on Grove Stage (was Main Stage)');
});

test('set changes stay quiet for drafts, notes edits and festivals not live', async () => {
  const set = { title: 'Citron', stageId: 'main', startAt: Timestamp.fromMillis(0), isPublished: true };
  assert.equal(setSlotKey({ ...set, isPublished: false }), null);
  assert.equal(setSlotKey(set), setSlotKey({ ...set, notes: 'b2b now' }));
  const moved = { ...set, startAt: Timestamp.fromMillis(3_600_000) };
  const db = fakeDb({
    'festivals/mf': { ...live, status: 'upcoming' },
    'festivals/mf/sets/s1': moved,
    'festivalFavorites/mf_a': { uid: 'a', festivalId: 'mf', setIds: ['s1'] },
    'pushTokens/k1': { uid: 'a', token: 'tok-a' },
  });
  const { calls, send } = recorder();
  assert.equal(await pushSetChange(db, 'mf', 's1', set, { ...set, notes: 'x' }, send), null);
  assert.equal(await pushSetChange(db, 'mf', 's1', { ...set, isPublished: false }, moved, send), null);
  assert.equal(await pushSetChange(db, 'mf', 's1', set, moved, send), 0);
  assert.equal(calls.length, 0);
});
