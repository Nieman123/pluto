const test = require('node:test');
const assert = require('node:assert/strict');
const { createHash } = require('node:crypto');
const { parseLocal, formatLocal } = require('../lib/admin-mcp/time');
const { planChanges, reversePlan, fingerprint, managedValues } = require('../lib/admin-mcp/content');
const { verifyPkce, ALLOWED_REDIRECTS } = require('../lib/admin-mcp/oauth');
const { consentPage, consentPolicy } = require('../lib/admin-mcp/consent');

const tz = 'America/New_York';
const at = s => parseLocal(s, tz);
let n = 0;
function ctx(overrides = {}) {
  return {
    timeZone: tz, now: at('2027-05-20 12:00'), festivalLive: true, newId: () => `new${++n}`,
    stages: [{ id: 'main', name: 'Main Stage' }, { id: 'forest', name: 'Forest' }],
    mapPins: [{ id: 'p1', title: 'Food court' }],
    docs: {
      artists: [{ id: 'a1', values: { name: 'Sunset Collective', isPublished: true } }, { id: 'a2', values: { name: 'Moss', isPublished: true } }],
      sets: [
        { id: 's1', values: { title: 'Sunset Collective', artistIds: ['a1'], stageId: 'main', startAt: at('2027-05-22 21:00'), endAt: at('2027-05-22 22:30'), notes: '', isPublished: true } },
        { id: 's2', values: { title: 'Moss', artistIds: ['a2'], stageId: 'forest', startAt: at('2027-05-22 20:00'), endAt: at('2027-05-22 21:00'), notes: '', isPublished: true } },
      ],
      vendors: [], info: [{ id: 'i1', values: { title: 'What to bring', body: 'Water', category: 'essentials', isPublished: true } }], updates: [],
    },
    ...overrides,
  };
}

test('local festival times round-trip and reject impossible ones', () => {
  assert.equal(formatLocal(at('2027-05-22 21:30'), tz), '2027-05-22 21:30');
  assert.equal(new Date(at('2027-05-22 21:30')).toISOString(), '2027-05-23T01:30:00.000Z');
  assert.equal(new Date(at('2027-01-15 09:00')).toISOString(), '2027-01-15T14:00:00.000Z');
  assert.throws(() => at('2027-03-14 02:30'), /does not exist/);
  assert.throws(() => at('May 22 9pm'), /look like/);
});

test('a rain delay moves sets, names stages, counts moved published sets and previews in plain words', () => {
  const plan = planChanges([
    { collection: 'sets', action: 'update', id: 's1', fields: { startAt: '2027-05-22 23:00', endAt: '2027-05-23 00:30', stageId: 'forest' } },
    { collection: 'sets', action: 'update', id: 's2', fields: { notes: 'Acoustic' } },
  ], ctx());
  assert.equal(plan.ops.length, 2);
  assert.deepEqual(plan.ops[0].changed.sort(), ['endAt', 'stageId', 'startAt']);
  assert.match(plan.lines[0], /CHANGE Set "Sunset Collective": Sat 9:00 PM–10:30 PM · Main Stage → Sat 11:00 PM–12:30 AM · Forest/);
  assert.match(plan.lines[1], /notes: "" → "Acoustic"/);
  assert.deepEqual(plan.movedPublishedSetIds, ['s1']);
  assert.equal(plan.ops[0].before.stageId, 'main');
});

test('adds resolve artists by name, including ones added in the same change, and flag same-stage overlaps', () => {
  const plan = planChanges([
    { collection: 'sets', action: 'add', fields: { title: 'Late jam', artistIds: ['moss', 'New Act'], stageId: 'Main Stage', startAt: '2027-05-22 22:00', endAt: '2027-05-22 23:00' } },
    { collection: 'artists', action: 'add', fields: { name: 'New Act' } },
  ], ctx());
  const set = plan.ops.find(o => o.collection === 'sets');
  assert.equal(plan.ops[0].collection, 'artists', 'artists are planned first');
  assert.deepEqual(set.after.artistIds, ['a2', plan.ops[0].id]);
  assert.equal(set.after.isPublished, true);
  assert.ok(plan.warnings.some(w => /Overlap on Main Stage/.test(w)));
});

test('bad input is refused with a clear reason and nothing is planned', () => {
  const c = ctx();
  assert.throws(() => planChanges([{ collection: 'sets', action: 'update', id: 's1', fields: { stageId: 'Moon' } }], c), /No stage called "Moon"/);
  assert.throws(() => planChanges([{ collection: 'sets', action: 'update', id: 's1', fields: { endAt: '2027-05-22 20:00' } }], c), /must end after it starts/);
  assert.throws(() => planChanges([{ collection: 'sets', action: 'update', id: 'nope', fields: {} }], c), /No set with id nope/);
  assert.throws(() => planChanges([{ collection: 'sets', action: 'update', id: 's1', fields: { title: 'x' } }, { collection: 'sets', action: 'remove', id: 's1' }], c), /appears twice/);
  assert.throws(() => planChanges([{ collection: 'orders', action: 'remove', id: 'o1' }], c), /Unknown section/);
  assert.throws(() => planChanges([{ collection: 'sets', action: 'update', id: 's1', fields: { price: 5 } }], c), /no field "price"/);
  assert.throws(() => planChanges([{ collection: 'artists', action: 'update', id: 'a1', fields: { imageUrl: 'javascript:alert(1)' } }], c), /https/);
  assert.throws(() => planChanges([{ collection: 'sets', action: 'update', id: 's1', fields: { title: 'Sunset Collective' } }], c), /Nothing would change/);
  assert.throws(() => planChanges(Array.from({ length: 201 }, () => ({ collection: 'info', action: 'add', fields: { title: 't' } })), c), /Up to 200/);
});

test('updates post now or on a schedule, and scheduling in the past is refused', () => {
  const now = planChanges([{ collection: 'updates', action: 'add', fields: { title: 'Rain delay', body: 'Gates at 4' } }], ctx());
  assert.match(now.lines[0], /POST Update "Rain delay" now with a push notification/);
  assert.equal(now.pushUpdates, 1);
  const later = planChanges([{ collection: 'updates', action: 'add', fields: { title: 'Gates open soon', scheduledFor: '2027-05-21 13:00', sendPush: true } }], ctx());
  assert.match(later.lines[0], /at Fri 1:00 PM \(2027-05-21 13:00\)/);
  assert.equal(later.ops[0].after.scheduledFor, at('2027-05-21 13:00'));
  assert.throws(() => planChanges([{ collection: 'updates', action: 'add', fields: { title: 'Old', scheduledFor: '2027-05-19 13:00' } }], ctx()), /in the past/);
  const quiet = planChanges([{ collection: 'updates', action: 'add', fields: { title: 'Hi' } }], ctx({ festivalLive: false }));
  assert.match(quiet.lines[0], /no push: festival is not live/);
});

test('undo reverses every op in reverse order', () => {
  const plan = planChanges([
    { collection: 'sets', action: 'update', id: 's1', fields: { startAt: '2027-05-22 22:00', endAt: '2027-05-22 23:00' } },
    { collection: 'info', action: 'remove', id: 'i1' },
    { collection: 'vendors', action: 'add', fields: { name: 'Tacos', category: 'Food', dietary: ['vegan'], mapPinId: 'Food court' } },
  ], ctx());
  assert.deepEqual(plan.ops.find(o => o.collection === 'vendors').after.dietary, ['Vegan']);
  assert.equal(plan.ops.find(o => o.collection === 'vendors').after.mapPinId, 'p1');
  const back = reversePlan(plan.ops);
  assert.deepEqual(back.map(o => `${o.collection}:${o.action}`), ['vendors:remove', 'info:add', 'sets:update']);
  assert.equal(back[2].after.startAt, at('2027-05-22 21:00'));
});

test('conflict fingerprints ignore worker bookkeeping fields and key order', () => {
  const { Timestamp } = require('firebase-admin/firestore');
  const a = managedValues('sets', { title: 'X', startAt: Timestamp.fromMillis(1000), changeAlertFor: 'k1', reminderSentFor: 5, updatedAt: 1 });
  const b = managedValues('sets', { reminderSentFor: 9, startAt: Timestamp.fromMillis(1000), title: 'X' });
  assert.equal(fingerprint(a), fingerprint(b));
  assert.notEqual(fingerprint(a), fingerprint({ ...a, title: 'Y' }));
});

test('PKCE S256 and the Claude-only redirect list', () => {
  const verifier = 'a'.repeat(50);
  const challenge = createHash('sha256').update(verifier).digest('base64url');
  assert.equal(verifyPkce(verifier, challenge), true);
  assert.equal(verifyPkce('b'.repeat(50), challenge), false);
  assert.equal(verifyPkce('short', challenge), false);
  assert.deepEqual(ALLOWED_REDIRECTS, ['https://claude.ai/api/mcp/auth_callback', 'https://claude.com/api/mcp/auth_callback']);
});

test('consent page escapes values, uses no inline script and a strict policy', () => {
  const html = consentPage({ request: 'pmq_x"<b>', redirectHost: 'claude.ai', environment: 'staging',
    web: { apiKey: 'k</script>', authDomain: 'demo.firebaseapp.com', projectId: 'demo', appId: '1:1:web:a', messagingSenderId: '1', storageBucket: 'b' } });
  assert.ok(!html.includes('pmq_x"<b>')); assert.ok(html.includes('pmq_x&quot;&lt;b&gt;'));
  assert.ok(!html.includes('k</script>'));
  assert.ok(!/<script(?![^>]*(type="application\/json"|src=))/i.test(html));
  assert.match(html, /STAGING/);
  const policy = consentPolicy('demo.firebaseapp.com');
  assert.match(policy, /frame-ancestors 'none'/); assert.ok(!policy.includes('unsafe-inline'));
});
