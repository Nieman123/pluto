// Festival times are written and shown as local wall-clock times in the
// festival's own timezone ("2027-05-22 21:30"), never as UTC, so a pasted
// schedule reads the same way the app shows it.

const LOCAL = /^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2})$/;

function offsetMs(utcMs: number, timeZone: string) {
  const parts = Object.fromEntries(new Intl.DateTimeFormat('en-US', {
    timeZone, hourCycle: 'h23', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', second: '2-digit',
  }).formatToParts(new Date(utcMs)).filter(p => p.type !== 'literal').map(p => [p.type, Number(p.value)]));
  return Date.UTC(parts.year, parts.month - 1, parts.day, parts.hour, parts.minute, parts.second) - utcMs;
}

export function validTimeZone(timeZone: unknown): string {
  const zone = typeof timeZone === 'string' && timeZone ? timeZone : 'America/New_York';
  try { new Intl.DateTimeFormat('en-US', { timeZone: zone }); return zone; } catch { return 'America/New_York'; }
}

/** "YYYY-MM-DD HH:mm" in `timeZone` to epoch milliseconds. Rejects times that don't exist (DST gaps). */
export function parseLocal(value: unknown, timeZone: string, label = 'time'): number {
  const match = typeof value === 'string' ? LOCAL.exec(value.trim()) : null;
  if (!match) throw new Error(`${label} must look like 2027-05-22 21:30 (festival local time).`);
  const [y, mo, d, h, mi] = match.slice(1).map(Number);
  if (mo < 1 || mo > 12 || d < 1 || d > 31 || h > 23 || mi > 59) throw new Error(`${label} is not a real date and time.`);
  const wall = Date.UTC(y, mo - 1, d, h, mi);
  let guess = wall - offsetMs(wall, timeZone);
  guess = wall - offsetMs(guess, timeZone);
  if (formatLocal(guess, timeZone) !== `${match[1]}-${match[2]}-${match[3]} ${match[4]}:${match[5]}`) {
    throw new Error(`${label} ${value} does not exist in ${timeZone} (clocks change then).`);
  }
  return guess;
}

export function formatLocal(ms: number | null | undefined, timeZone: string): string {
  if (ms === null || ms === undefined || !Number.isFinite(ms)) return '';
  const p = Object.fromEntries(new Intl.DateTimeFormat('en-US', {
    timeZone, hourCycle: 'h23', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit',
  }).formatToParts(new Date(ms)).filter(x => x.type !== 'literal').map(x => [x.type, x.value]));
  return `${p.year}-${p.month}-${p.day} ${p.hour}:${p.minute}`;
}

/** Friendly label for previews: "Sat 9:30 PM". */
export function friendlyLocal(ms: number | null | undefined, timeZone: string): string {
  if (ms === null || ms === undefined || !Number.isFinite(ms)) return '(no time)';
  return new Intl.DateTimeFormat('en-US', { timeZone, weekday: 'short', hour: 'numeric', minute: '2-digit' }).format(new Date(ms));
}
