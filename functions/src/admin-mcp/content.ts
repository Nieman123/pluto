// Pure planning for festival content edits: validates what Claude asks for,
// works out exactly which documents and fields change, and describes the
// change in plain words for the preview. No Firestore access here, so every
// rule is unit-tested without a database.
import { formatLocal, friendlyLocal, parseLocal } from './time';

export const editableCollections = ['artists', 'sets', 'vendors', 'info', 'updates'] as const;
export type EditableCollection = typeof editableCollections[number];

export const infoCategories = ['essentials', 'camping', 'rules', 'principles', 'experiences', 'safety', 'faq'];
export const vendorCategories = ['food', 'drink', 'merch', 'art', 'services'];
export const dietaryTags = ['Vegetarian', 'Vegan', 'Gluten-free', 'Dairy-free', 'Nut-free'];

type Kind = 'string' | 'text' | 'url' | 'bool' | 'int' | 'time' | 'enum' | 'tags' | 'links' | 'stage' | 'artists' | 'pin';
interface Field { kind: Kind; max?: number; values?: string[]; required?: boolean }
interface Spec { label: string; titleField: string; fields: Record<string, Field>; defaults: Record<string, unknown> }

export const specs: Record<EditableCollection, Spec> = {
  artists: { label: 'Lineup artist', titleField: 'name', defaults: { genres: '', bio: '', imageUrl: '', links: [], isPublished: true, sortOrder: 0 }, fields: {
    name: { kind: 'string', max: 120, required: true }, genres: { kind: 'string', max: 200 }, bio: { kind: 'text', max: 4000 },
    imageUrl: { kind: 'url' }, links: { kind: 'links' }, isPublished: { kind: 'bool' }, sortOrder: { kind: 'int' } } },
  sets: { label: 'Set', titleField: 'title', defaults: { artistIds: [], notes: '', isPublished: true }, fields: {
    title: { kind: 'string', max: 160, required: true }, artistIds: { kind: 'artists' }, stageId: { kind: 'stage', required: true },
    startAt: { kind: 'time', required: true }, endAt: { kind: 'time', required: true }, notes: { kind: 'text', max: 1000 }, isPublished: { kind: 'bool' } } },
  vendors: { label: 'Vendor', titleField: 'name', defaults: { category: 'food', description: '', menu: '', hours: '', imageUrl: '', mapPinId: '', dietary: [], isPublished: true, sortOrder: 0 }, fields: {
    name: { kind: 'string', max: 120, required: true }, category: { kind: 'enum', values: vendorCategories }, description: { kind: 'text', max: 2000 },
    menu: { kind: 'text', max: 4000 }, hours: { kind: 'string', max: 200 }, imageUrl: { kind: 'url' }, mapPinId: { kind: 'pin' },
    dietary: { kind: 'tags', values: dietaryTags }, isPublished: { kind: 'bool' }, sortOrder: { kind: 'int' } } },
  info: { label: 'Info section', titleField: 'title', defaults: { body: '', category: 'essentials', holdersOnly: false, isPublished: true, sortOrder: 0 }, fields: {
    title: { kind: 'string', max: 160, required: true }, body: { kind: 'text', max: 10000 }, category: { kind: 'enum', values: infoCategories },
    holdersOnly: { kind: 'bool' }, isPublished: { kind: 'bool' }, sortOrder: { kind: 'int' } } },
  // Announcements. scheduledFor holds a post back until that time; the
  // scheduled worker publishes it (and its push, if sendPush) then.
  updates: { label: 'Update', titleField: 'title', defaults: { body: '', isUrgent: false, isPinned: false, sendPush: true }, fields: {
    title: { kind: 'string', max: 120, required: true }, body: { kind: 'text', max: 2000 }, isUrgent: { kind: 'bool' }, isPinned: { kind: 'bool' },
    sendPush: { kind: 'bool' }, scheduledFor: { kind: 'time' } } },
};

export type Values = Record<string, unknown>;
export interface Doc { id: string; values: Values; raw?: Values }
export interface Context {
  timeZone: string;
  now: number;
  festivalLive: boolean;
  docs: Record<EditableCollection, Doc[]>;
  stages: { id: string; name: string }[];
  mapPins: { id: string; title: string }[];
  newId: () => string;
}
export interface RequestedOp { collection: string; action: string; id?: string; fields?: Record<string, unknown> }
export interface PlannedOp {
  collection: EditableCollection; action: 'add' | 'update' | 'remove'; id: string; title: string;
  before: Values | null; after: Values | null; changed: string[];
}
export interface Plan { ops: PlannedOp[]; lines: string[]; warnings: string[]; movedPublishedSetIds: string[]; pushUpdates: number }

const MAX_OPS = 200;
const SET_MAX_MS = 12 * 3600_000;

class PlanError extends Error {}
const bad = (message: string): never => { throw new PlanError(message); };

const norm = (s: string) => s.trim().toLowerCase().replace(/\s+/g, ' ');

/** Firestore values to plain comparable values (Timestamps to epoch ms). */
export function plainValue(value: unknown): unknown {
  if (value && typeof (value as { toMillis?: unknown }).toMillis === 'function') return (value as { toMillis(): number }).toMillis();
  if (Array.isArray(value)) return value.map(plainValue);
  if (value && typeof value === 'object') return Object.fromEntries(Object.entries(value).map(([k, v]) => [k, plainValue(v)]));
  return value;
}

/** Only the fields this tool manages, so worker bookkeeping fields never cause false conflicts. */
export function managedValues(collection: EditableCollection, data: Values | undefined | null): Values {
  const out: Values = {};
  if (!data) return out;
  for (const key of Object.keys(specs[collection].fields)) if (data[key] !== undefined) out[key] = plainValue(data[key]);
  if (collection === 'updates') for (const key of ['isPublished', 'publishedAt', 'pushSentAt']) if (data[key] !== undefined) out[key] = plainValue(data[key]);
  return out;
}

export function fingerprint(values: Values | null): string {
  if (!values) return 'absent';
  const sorted = (v: unknown): unknown => Array.isArray(v) ? v.map(sorted) : v && typeof v === 'object'
    ? Object.fromEntries(Object.keys(v as object).sort().map(k => [k, sorted((v as Values)[k])])) : v;
  return JSON.stringify(sorted(values));
}

function same(a: unknown, b: unknown) { return fingerprint({ v: a } as Values) === fingerprint({ v: b } as Values); }

function str(value: unknown, label: string, max: number) {
  if (value === null || value === undefined) return '';
  if (typeof value !== 'string') bad(`${label} must be text.`);
  const out = (value as string).replace(/\r\n/g, '\n').trim();
  if (out.length > max) bad(`${label} is too long (max ${max} characters).`);
  return out;
}

function url(value: unknown, label: string) {
  const out = str(value, label, 2000);
  if (!out) return '';
  let parsed: URL;
  try { parsed = new URL(out); } catch { return bad(`${label} must be a full https:// link.`); }
  if (parsed.protocol !== 'https:') bad(`${label} must be an https:// link.`);
  return out;
}

function lookupByName<T extends { id: string }>(items: T[], name: (item: T) => string, value: string, label: string): T {
  const byId = items.find(item => item.id === value);
  if (byId) return byId;
  const matches = items.filter(item => norm(name(item)) === norm(value));
  if (matches.length === 1) return matches[0];
  if (matches.length > 1) bad(`More than one ${label} is called "${value}". Use its id instead.`);
  return bad(`No ${label} called "${value}". Known: ${items.map(name).slice(0, 30).join(', ') || 'none yet'}.`);
}

function coerce(collection: EditableCollection, key: string, value: unknown, ctx: Context, artists: Doc[]): unknown {
  const field = specs[collection].fields[key];
  if (!field) bad(`${specs[collection].label}s have no field "${key}". Editable fields: ${Object.keys(specs[collection].fields).join(', ')}.`);
  const label = `${specs[collection].label} ${key}`;
  switch (field.kind) {
    case 'string': case 'text': return str(value, label, field.max || 500);
    case 'url': return url(value, label);
    case 'bool': if (typeof value !== 'boolean') bad(`${label} must be true or false.`); return value;
    case 'int': if (!Number.isInteger(value) || Math.abs(value as number) > 100000) bad(`${label} must be a whole number.`); return value;
    case 'enum': { const v = norm(str(value, label, 40)); if (!field.values!.includes(v)) bad(`${label} must be one of: ${field.values!.join(', ')}.`); return v; }
    case 'tags': {
      if (!Array.isArray(value)) bad(`${label} must be a list.`);
      return [...new Set((value as unknown[]).map(v => { const hit = field.values!.find(t => norm(t) === norm(String(v))); return hit || bad(`${label} must use: ${field.values!.join(', ')}.`); }))];
    }
    case 'links': {
      if (!Array.isArray(value) || value.length > 10) bad(`${label} must be a list of up to 10 { label, url }.`);
      return (value as Values[]).map(link => ({ label: str(link?.label, 'Link label', 60) || 'Link', url: url(link?.url, 'Link url') || bad('Each link needs a url.') }));
    }
    case 'time': {
      if (value === null || value === '') return null;
      try { return parseLocal(value, ctx.timeZone, label); } catch (error) { return bad((error as Error).message); }
    }
    case 'stage': return lookupByName(ctx.stages, s => s.name, str(value, label, 200), 'stage').id;
    case 'pin': { const v = str(value, label, 200); return v ? lookupByName(ctx.mapPins, p => p.title, v, 'map pin').id : ''; }
    case 'artists': {
      if (!Array.isArray(value) || value.length > 20) bad(`${label} must be a list of artist names or ids.`);
      return [...new Set((value as unknown[]).map(v => lookupByName(artists, a => String(a.values.name || ''), str(v, label, 200), 'lineup artist').id))];
    }
  }
}

function show(collection: EditableCollection, key: string, value: unknown, ctx: Context, artists: Doc[]): string {
  const kind = specs[collection].fields[key]?.kind;
  if (kind === 'time') return value === null || value === undefined ? '(none)' : friendlyLocal(value as number, ctx.timeZone);
  if (kind === 'stage') return ctx.stages.find(s => s.id === value)?.name || String(value || '(none)');
  if (kind === 'pin') return ctx.mapPins.find(p => p.id === value)?.title || (value ? String(value) : '(none)');
  if (kind === 'artists') return (value as string[] || []).map(id => String(artists.find(a => a.id === id)?.values.name || id)).join(', ') || '(none)';
  if (kind === 'links') return (value as Values[] || []).map(l => `${l.label} ${l.url}`).join(', ') || '(none)';
  if (Array.isArray(value)) return value.join(', ') || '(none)';
  if (typeof value === 'string') return value.length > 80 ? `"${value.slice(0, 77)}…"` : `"${value}"`;
  return String(value);
}

function slotLine(values: Values, ctx: Context) {
  const stage = ctx.stages.find(s => s.id === values.stageId)?.name || 'no stage';
  return `${friendlyLocal(values.startAt as number, ctx.timeZone)}–${friendlyLocal(values.endAt as number, ctx.timeZone).replace(/^\w+ /, '')} · ${stage}`;
}

/** Validates a requested batch and turns it into exact document changes plus a readable preview. */
export function planChanges(requested: RequestedOp[], ctx: Context): Plan {
  if (!Array.isArray(requested) || requested.length === 0) bad('Nothing to change.');
  if (requested.length > MAX_OPS) bad(`Up to ${MAX_OPS} edits per change. Split it into smaller changes.`);
  // Artists first, so sets in the same change can name newly added artists.
  const order = (op: RequestedOp) => op.collection === 'artists' ? 0 : 1;
  const sorted = requested.map((op, index) => ({ op, index })).sort((a, b) => order(a.op) - order(b.op) || a.index - b.index).map(x => x.op);
  const working: Record<EditableCollection, Doc[]> = Object.fromEntries(editableCollections.map(c => [c, ctx.docs[c].map(d => ({ ...d }))])) as never;
  const touched = new Set<string>();
  const ops: PlannedOp[] = [];
  const warnings: string[] = [];
  const lines: string[] = [];
  for (const op of sorted) {
    if (!editableCollections.includes(op.collection as EditableCollection)) bad(`Unknown section "${op.collection}". Use one of: ${editableCollections.join(', ')}.`);
    const collection = op.collection as EditableCollection, spec = specs[collection], docs = working[collection];
    const fields = op.fields && typeof op.fields === 'object' ? op.fields : {};
    if (op.action === 'add') {
      const values: Values = { ...spec.defaults };
      for (const [key, value] of Object.entries(fields)) values[key] = coerce(collection, key, value, ctx, working.artists);
      for (const [key, field] of Object.entries(spec.fields)) if (field.required && (values[key] === undefined || values[key] === '' || values[key] === null)) bad(`A new ${spec.label.toLowerCase()} needs ${key}.`);
      const id = ctx.newId();
      docs.push({ id, values });
      ops.push({ collection, action: 'add', id, title: String(values[spec.titleField]), before: null, after: values, changed: Object.keys(values) });
      touched.add(`${collection}/${id}`);
      continue;
    }
    if (op.action !== 'update' && op.action !== 'remove') bad(`Action must be add, update or remove (got "${op.action}").`);
    if (!op.id) bad(`${op.action} needs the ${spec.label.toLowerCase()}'s id (from the read tools).`);
    const doc = docs.find(d => d.id === op.id) || bad(`No ${spec.label.toLowerCase()} with id ${op.id}.`);
    if (touched.has(`${collection}/${doc.id}`)) bad(`${spec.label} "${doc.values[spec.titleField]}" appears twice in this change. Combine the edits into one.`);
    touched.add(`${collection}/${doc.id}`);
    if (op.action === 'remove') {
      working[collection] = docs.filter(d => d !== doc);
      ops.push({ collection, action: 'remove', id: doc.id, title: String(doc.values[spec.titleField] || doc.id), before: doc.values, after: null, changed: [] });
      continue;
    }
    if (collection === 'updates' && doc.values.isPublished === true && 'scheduledFor' in fields) bad('That update is already posted, so it cannot be scheduled.');
    if (collection === 'updates' && doc.values.pushSentAt && 'sendPush' in fields) bad('That update\'s push was already sent.');
    const after: Values = { ...doc.values };
    const changed: string[] = [];
    for (const [key, value] of Object.entries(fields)) {
      const next = coerce(collection, key, value, ctx, working.artists);
      if (!same(after[key], next)) { after[key] = next; changed.push(key); }
    }
    if (spec.fields[spec.titleField]?.required && !after[spec.titleField]) bad(`${spec.label} ${spec.titleField} cannot be empty.`);
    if (changed.length === 0) { warnings.push(`${spec.label} "${doc.values[spec.titleField]}": already matches, skipped.`); continue; }
    ops.push({ collection, action: 'update', id: doc.id, title: String(after[spec.titleField] || doc.id), before: doc.values, after, changed });
    doc.values = after;
  }

  const movedPublishedSetIds: string[] = [];
  let pushUpdates = 0;
  for (const op of ops) {
    const spec = specs[op.collection];
    if (op.collection === 'sets' && op.after) {
      const { startAt, endAt } = op.after as { startAt: number; endAt: number };
      if (!(endAt > startAt)) bad(`Set "${op.title}" must end after it starts.`);
      if (endAt - startAt > SET_MAX_MS) bad(`Set "${op.title}" is longer than 12 hours. Check the times.`);
    }
    if (op.collection === 'updates' && op.after) {
      const at = op.after.scheduledFor as number | null | undefined;
      if (at !== null && at !== undefined && op.after.isPublished !== true) {
        if (at < ctx.now + 60_000) bad(`Update "${op.title}" is scheduled in the past. Leave scheduledFor out to post it right away.`);
        if (at > ctx.now + 120 * 86400_000) bad(`Update "${op.title}" is scheduled more than 120 days out.`);
      }
    }
    const name = `${spec.label} "${op.title}"`;
    if (op.action === 'add') {
      if (op.collection === 'sets') lines.push(`ADD ${name}: ${slotLine(op.after!, ctx)}${op.after!.isPublished ? '' : ' (hidden draft)'}`);
      else if (op.collection === 'updates') {
        const at = op.after!.scheduledFor as number | undefined;
        const push = op.after!.sendPush ? (ctx.festivalLive ? ' with a push notification' : ' (no push: festival is not live)') : ' without a push';
        lines.push(`POST ${name}${at ? ` at ${friendlyLocal(at, ctx.timeZone)} (${formatLocal(at, ctx.timeZone)})` : ' now'}${push}`);
        if (op.after!.sendPush && ctx.festivalLive) pushUpdates++;
      } else lines.push(`ADD ${name}${op.after!.isPublished === false ? ' (hidden draft)' : ''}`);
    } else if (op.action === 'remove') {
      lines.push(`REMOVE ${name}${op.collection === 'sets' ? ` (was ${slotLine(op.before!, ctx)})` : ''}`);
    } else {
      const detail = op.collection === 'sets' && op.changed.some(k => ['startAt', 'endAt', 'stageId'].includes(k))
        ? [`${slotLine(op.before!, ctx)} → ${slotLine(op.after!, ctx)}`, ...op.changed.filter(k => !['startAt', 'endAt', 'stageId'].includes(k)).map(k => `${k}: ${show(op.collection, k, op.before![k], ctx, working.artists)} → ${show(op.collection, k, op.after![k], ctx, working.artists)}`)]
        : op.changed.map(k => `${k}: ${show(op.collection, k, op.before![k], ctx, working.artists)} → ${show(op.collection, k, op.after![k], ctx, working.artists)}`);
      lines.push(`CHANGE ${name}: ${detail.join('; ')}`);
    }
    if (op.collection === 'sets' && op.action === 'update' && op.before!.isPublished === true && op.after!.isPublished === true &&
        (Math.floor((op.before!.startAt as number) / 60000) !== Math.floor((op.after!.startAt as number) / 60000) || op.before!.stageId !== op.after!.stageId)) {
      movedPublishedSetIds.push(op.id);
    }
  }
  // Same-stage overlaps in the resulting schedule are allowed but flagged.
  const sets = working.sets.filter(s => s.values.isPublished !== false && typeof s.values.startAt === 'number');
  const changedSetIds = new Set(ops.filter(o => o.collection === 'sets').map(o => o.id));
  for (let i = 0; i < sets.length; i++) for (let j = i + 1; j < sets.length; j++) {
    const a = sets[i].values, b = sets[j].values;
    if (a.stageId !== b.stageId || !(changedSetIds.has(sets[i].id) || changedSetIds.has(sets[j].id))) continue;
    if ((a.startAt as number) < (b.endAt as number) && (b.startAt as number) < (a.endAt as number)) {
      warnings.push(`Overlap on ${ctx.stages.find(s => s.id === a.stageId)?.name || 'a stage'}: "${a.title}" (${slotLine(a, ctx)}) and "${b.title}" (${slotLine(b, ctx)}).`);
    }
  }
  for (const op of ops) if (op.collection === 'artists' && op.action === 'remove') {
    const using = working.sets.filter(s => (s.values.artistIds as string[] || []).includes(op.id));
    if (using.length) warnings.push(`Artist "${op.title}" is still listed on ${using.length} set(s): ${using.map(s => s.values.title).join(', ')}.`);
  }
  if (ops.length === 0) bad(`Nothing would change. ${warnings.join(' ')}`);
  return { ops, lines, warnings, movedPublishedSetIds, pushUpdates };
}

/** The reverse of an applied plan, for undo. */
export function reversePlan(ops: PlannedOp[]): PlannedOp[] {
  return [...ops].reverse().map(op => ({
    collection: op.collection, id: op.id, title: op.title,
    action: op.action === 'add' ? 'remove' : op.action === 'remove' ? 'add' : 'update',
    before: op.after, after: op.before, changed: op.changed,
  }));
}

export function describeReverse(ops: PlannedOp[], ctx: Context): string[] {
  return ops.map(op => {
    const name = `${specs[op.collection].label} "${op.title}"`;
    if (op.action === 'add') return `RESTORE ${name}${op.collection === 'sets' ? `: ${slotLine(op.after!, ctx)}` : ''}`;
    if (op.action === 'remove') return `REMOVE ${name} (added by the change being undone)`;
    if (op.collection === 'sets' && op.changed.some(k => ['startAt', 'endAt', 'stageId'].includes(k))) return `CHANGE ${name} back: ${slotLine(op.before!, ctx)} → ${slotLine(op.after!, ctx)}`;
    return `CHANGE ${name} back: ${op.changed.join(', ')}`;
  });
}

export { PlanError };
