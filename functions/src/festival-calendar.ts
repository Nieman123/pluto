import type { Firestore } from 'firebase-admin/firestore';

// A calendar feed of the sets someone starred:
//   /festival-calendar/{festivalId}.ics?sets=a,b,c
// Calendar apps that subscribe to it pick up set-time changes on their own.
// Served only while the festival is live and its schedule is public, so it
// never shows anything the hub would not.

export const MAX_CALENDAR_SETS = 80;

type Row = Record<string, any>;

function millis(value: any): number | null {
  if (value && typeof value.toMillis === 'function') return value.toMillis();
  if (typeof value === 'number') return value;
  return null;
}

/** Escapes text for an iCalendar property value (RFC 5545 3.3.11). */
export function icsText(value: string) {
  return value.replace(/\\/g, '\\\\').replace(/;/g, '\\;').replace(/,/g, '\\,').replace(/\r?\n/g, '\\n');
}

/** Folds lines longer than 75 octets, as the spec asks. */
function fold(line: string) {
  const bytes = Buffer.from(line, 'utf8');
  if (bytes.length <= 75) return line;
  const parts: string[] = [];
  let current = '';
  for (const char of line) {
    if (Buffer.byteLength(current + char, 'utf8') > (parts.length === 0 ? 75 : 74)) {
      parts.push(current);
      current = '';
    }
    current += char;
  }
  parts.push(current);
  return parts.join('\r\n ');
}

function stamp(ms: number) {
  return new Date(ms).toISOString().replace(/[-:]/g, '').replace(/\.\d{3}/, '');
}

export function parseSetIds(raw: unknown): string[] {
  const text = Array.isArray(raw) ? raw.join(',') : typeof raw === 'string' ? raw : '';
  return [...new Set(text.split(',').map(id => id.trim()).filter(id => /^[A-Za-z0-9_-]{1,64}$/.test(id)))].slice(0, MAX_CALENDAR_SETS);
}

export function scheduleIsPublic(festival: Row | undefined) {
  const schedule = festival?.features?.schedule;
  return !!festival && festival.status === 'live' && schedule?.published === true && schedule?.visibility === 'public';
}

export function buildFestivalCalendar(input: {
  festivalId: string;
  festival: Row;
  sets: { id: string; data: Row }[];
  stages: Map<string, string>;
  artists: Map<string, string>;
  siteUrl: string;
  now?: number;
}) {
  const { festivalId, festival, stages, artists, siteUrl } = input;
  const name = String(festival.shortName || festival.name || 'Festival');
  const now = stamp(input.now ?? Date.now());
  const lines = [
    'BEGIN:VCALENDAR',
    'VERSION:2.0',
    'PRODID:-//Pluto Events//Festival schedule//EN',
    'CALSCALE:GREGORIAN',
    'METHOD:PUBLISH',
    `X-WR-CALNAME:${icsText(`${name}: my schedule`)}`,
    'REFRESH-INTERVAL;VALUE=DURATION:PT1H',
    'X-PUBLISHED-TTL:PT1H',
  ];
  const location = String(festival.locationLabel || '');
  const sorted = input.sets
    .filter(set => set.data.isPublished === true && millis(set.data.startAt) !== null)
    .sort((a, b) => millis(a.data.startAt)! - millis(b.data.startAt)!);
  for (const set of sorted) {
    const start = millis(set.data.startAt)!;
    const end = millis(set.data.endAt) ?? start + 60 * 60_000;
    const stage = stages.get(String(set.data.stageId || '')) || '';
    const who = (Array.isArray(set.data.artistIds) ? set.data.artistIds : []).map((id: string) => artists.get(id)).filter(Boolean).join(' b2b ');
    const title = String(set.data.title || who || 'Set');
    const description = [who && who !== title ? who : '', String(set.data.notes || ''), `${siteUrl}/app/festival/${festival.slug || festivalId}`].filter(Boolean).join('\n');
    lines.push(
      'BEGIN:VEVENT',
      `UID:${festivalId}-${set.id}@pluto.events`,
      `DTSTAMP:${now}`,
      `DTSTART:${stamp(start)}`,
      `DTEND:${stamp(Math.max(end, start + 60_000))}`,
      `SUMMARY:${icsText(stage ? `${title} · ${stage}` : title)}`,
      `LOCATION:${icsText([stage, location].filter(Boolean).join(', '))}`,
      `DESCRIPTION:${icsText(description)}`,
      'BEGIN:VALARM',
      'ACTION:DISPLAY',
      `DESCRIPTION:${icsText(`${title} starts in 15 minutes`)}`,
      'TRIGGER:-PT15M',
      'END:VALARM',
      'END:VEVENT',
    );
  }
  lines.push('END:VCALENDAR');
  return lines.map(fold).join('\r\n') + '\r\n';
}

export async function loadFestivalCalendar(db: Firestore, festivalId: string, setIds: string[], siteUrl: string) {
  if (!/^[A-Za-z0-9_-]{1,64}$/.test(festivalId)) return null;
  const festivalRef = db.collection('festivals').doc(festivalId);
  const festival = (await festivalRef.get()).data();
  if (!festival || !scheduleIsPublic(festival)) return null;
  const sets = (await Promise.all(setIds.map(id => festivalRef.collection('sets').doc(id).get())))
    .filter(doc => doc.exists)
    .map(doc => ({ id: doc.id, data: doc.data() as Row }));
  const stages = new Map((await festivalRef.collection('stages').get()).docs.map(doc => [doc.id, String(doc.data().name || '')]));
  const artistIds = [...new Set(sets.flatMap(set => (Array.isArray(set.data.artistIds) ? set.data.artistIds : []) as string[]))];
  const artists = new Map<string, string>();
  for (const id of artistIds.slice(0, 200)) {
    const doc = await festivalRef.collection('artists').doc(String(id)).get();
    if (doc.exists && doc.data()?.isPublished === true) artists.set(doc.id, String(doc.data()?.name || ''));
  }
  return buildFestivalCalendar({ festivalId, festival, sets, stages, artists, siteUrl });
}
