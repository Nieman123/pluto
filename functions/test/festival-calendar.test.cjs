const test = require('node:test');
const assert = require('node:assert/strict');
const { buildFestivalCalendar, icsText, parseSetIds, scheduleIsPublic } = require('../lib/festival-calendar');

const ts = ms => ({ toMillis: () => ms });

test('set ids are cleaned, deduped and capped', () => {
  assert.deepEqual(parseSetIds('a,b,,a, c ,bad/id'), ['a', 'b', 'c']);
  assert.deepEqual(parseSetIds(undefined), []);
  assert.equal(parseSetIds(Array.from({ length: 200 }, (_, i) => `s${i}`).join(',')).length, 80);
});

test('the feed is served only for a live festival with a public schedule', () => {
  const schedule = { published: true, visibility: 'public' };
  assert.equal(scheduleIsPublic({ status: 'live', features: { schedule } }), true);
  assert.equal(scheduleIsPublic({ status: 'draft', features: { schedule } }), false);
  assert.equal(scheduleIsPublic({ status: 'live', features: { schedule: { ...schedule, visibility: 'holders' } } }), false);
  assert.equal(scheduleIsPublic({ status: 'live', features: {} }), false);
});

test('calendar lists starred published sets in order with stage, artists and a reminder', () => {
  const start = Date.UTC(2027, 8, 18, 2, 0);
  const ics = buildFestivalCalendar({
    festivalId: 'mf',
    festival: { name: 'Manafest 2027', shortName: 'Manafest', slug: 'manafest-2027', locationLabel: 'Avalon' },
    sets: [
      { id: 's2', data: { title: 'Late, late set', stageId: 'grove', startAt: ts(start + 3_600_000), endAt: ts(start + 7_200_000), artistIds: ['a1', 'a2'], isPublished: true } },
      { id: 's1', data: { title: 'Citron', stageId: 'main', startAt: ts(start), isPublished: true } },
      { id: 's3', data: { title: 'Draft', stageId: 'main', startAt: ts(start), isPublished: false } },
    ],
    stages: new Map([['main', 'Main Stage'], ['grove', 'Grove Stage']]),
    artists: new Map([['a1', 'Citron'], ['a2', 'Moss']]),
    siteUrl: 'https://pluto.events',
    now: start,
  });
  const flat = ics.replace(/\r\n /g, '');
  assert.match(ics, /^BEGIN:VCALENDAR\r\n/);
  assert.match(ics, /END:VCALENDAR\r\n$/);
  assert.equal((ics.match(/BEGIN:VEVENT/g) || []).length, 2);
  assert.ok(ics.indexOf('UID:mf-s1@') < ics.indexOf('UID:mf-s2@'));
  assert.match(ics, /DTSTART:20270918T020000Z\r\nDTEND:20270918T030000Z/);
  assert.match(flat, /SUMMARY:Late\\, late set · Grove Stage/);
  assert.match(flat, /DESCRIPTION:Citron b2b Moss\\nhttps:\/\/pluto.events\/app\/festival\/manafest-2027/);
  assert.match(ics, /TRIGGER:-PT15M/);
  assert.doesNotMatch(ics, /Draft/);
  for (const line of ics.split('\r\n')) assert.ok(Buffer.byteLength(line) <= 75, line);
});

test('text escaping follows the calendar spec', () => {
  assert.equal(icsText('a;b,c\\d\ne'), 'a\\;b\\,c\\\\d\\ne');
});
