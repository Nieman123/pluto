const test = require('node:test');
const assert = require('node:assert/strict');
const {
  ticketGrantsFestival, syncFestivalAccess, syncTicketOwners, backfillFestivalAccess,
  ticketChangeAffectsAccess, orderChangeAffectsAccess, deleteFestivalUserData, eventIdsOf,
} = require('../lib/festival-access');

// Minimal in-memory stand-in for the Admin Firestore calls festival access uses.
function fakeDb(seed = {}) {
  const data = new Map(Object.entries(seed).map(([path, value]) => [path, structuredClone(value)]));
  const snap = (path) => ({ id: path.split('/').pop(), exists: data.has(path), data: () => data.has(path) ? structuredClone(data.get(path)) : undefined,
    ref: { delete: async () => { data.delete(path); } } });
  const db = {
    data,
    collection(name) {
      const filters = [];
      const query = {
        where(field, op, value) { filters.push([field, op, value]); return query; },
        async get() {
          const docs = [...data.keys()].filter(path => path.split('/').length === 2 && path.startsWith(`${name}/`)).filter(path => filters.every(([field, op, value]) => {
            const actual = data.get(path)[field];
            return op === '==' ? actual === value : op === 'array-contains' ? Array.isArray(actual) && actual.includes(value) : false;
          })).map(snap);
          return { docs, size: docs.length };
        },
        doc(id) { const path = `${name}/${id}`; return { path, id, get: async () => snap(path) }; },
      };
      return query;
    },
    async runTransaction(fn) {
      return fn({
        get: async ref => snap(ref.path),
        set: (ref, value) => data.set(ref.path, { ...value, updatedAt: 'now' }),
        delete: ref => data.delete(ref.path),
      });
    },
  };
  return db;
}

const festival = { eventIds: ['manafest-2027', 'manafest-camping'] };

test('ticket eligibility follows the My tickets usable rules', () => {
  assert.equal(ticketGrantsFestival({ status: 'valid' }, {}), true);
  assert.equal(ticketGrantsFestival({ status: 'refunded' }, {}), false);
  assert.equal(ticketGrantsFestival({ status: 'valid', refunded: true }, {}), false);
  assert.equal(ticketGrantsFestival({ status: 'valid' }, { financialBlocked: true }), false);
  assert.equal(ticketGrantsFestival({ status: 'valid', rsvp: true }, { rsvpStatus: 'pending' }), false);
  assert.equal(ticketGrantsFestival({ status: 'valid', rsvp: true }, { rsvpStatus: 'approved' }), true);
  assert.deepEqual(eventIdsOf({ eventIds: ['a', 'a', '', 4, 'b'] }), ['a', 'b']);
});

test('any ticket type for a linked event unlocks, and refunds revoke', async () => {
  const db = fakeDb({
    'festivals/mf27': festival,
    'ticketingTickets/t1': { ownerUid: 'u1', eventId: 'manafest-camping', status: 'valid', orderId: 'o1' },
    'ticketingOrders/o1': { ownerUid: 'u1' },
  });
  assert.equal(await syncFestivalAccess(db, 'mf27', festival.eventIds, 'u1'), true);
  assert.deepEqual(db.data.get('festivalAccess/mf27_u1').sources, { ticket: true });
  db.data.get('ticketingTickets/t1').status = 'refunded';
  assert.equal(await syncFestivalAccess(db, 'mf27', festival.eventIds, 'u1'), false);
  assert.equal(db.data.has('festivalAccess/mf27_u1'), false);
});

test('manual grants survive ticket changes, tickets for other events do not unlock', async () => {
  const db = fakeDb({
    'festivals/mf27': festival,
    'festivalAccess/mf27_crew': { uid: 'crew', festivalId: 'mf27', sources: { manual: true } },
    'ticketingTickets/t2': { ownerUid: 'crew', eventId: 'some-party', status: 'valid' },
  });
  assert.equal(await syncFestivalAccess(db, 'mf27', festival.eventIds, 'crew'), true);
  assert.deepEqual(db.data.get('festivalAccess/mf27_crew').sources, { manual: true });
});

test('transfers move access between owners', async () => {
  const db = fakeDb({
    'festivals/mf27': festival,
    'festivalAccess/mf27_a': { uid: 'a', festivalId: 'mf27', sources: { ticket: true } },
    'ticketingTickets/t3': { ownerUid: 'b', eventId: 'manafest-2027', status: 'valid' },
  });
  assert.equal(ticketChangeAffectsAccess({ ownerUid: 'a', status: 'valid', eventId: 'manafest-2027' }, { ownerUid: 'b', status: 'valid', eventId: 'manafest-2027' }), true);
  assert.equal(ticketChangeAffectsAccess({ ownerUid: 'b', status: 'valid', eventId: 'x', version: 1 }, { ownerUid: 'b', status: 'valid', eventId: 'x', version: 2 }), false);
  await syncTicketOwners(db, 'manafest-2027', ['a', 'b']);
  assert.equal(db.data.has('festivalAccess/mf27_a'), false);
  assert.equal(db.data.get('festivalAccess/mf27_b').uid, 'b');
});

test('linking an event backfills existing holders; account deletion clears festival records', async () => {
  const db = fakeDb({
    'festivals/mf27': festival,
    'ticketingTickets/t4': { ownerUid: 'early', eventId: 'manafest-2027', status: 'valid' },
    'ticketingTickets/t5': { ownerUid: 'pending', eventId: 'manafest-2027', status: 'valid', rsvp: true, orderId: 'o5' },
    'ticketingOrders/o5': { rsvpStatus: 'pending' },
    'festivalFollows/mf27_early': { uid: 'early', festivalId: 'mf27' },
  });
  assert.equal(await backfillFestivalAccess(db, 'mf27', festival.eventIds, ['manafest-2027']), 2);
  assert.equal(db.data.has('festivalAccess/mf27_early'), true);
  assert.equal(db.data.has('festivalAccess/mf27_pending'), false);
  assert.equal(orderChangeAffectsAccess({ rsvpStatus: 'pending' }, { rsvpStatus: 'approved' }), true);
  await deleteFestivalUserData(db, 'early');
  assert.equal(db.data.has('festivalAccess/mf27_early'), false);
  assert.equal(db.data.has('festivalFollows/mf27_early'), false);
});
