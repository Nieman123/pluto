// Shared plumbing for the admin connector: who may use it, rate limits and
// the audit log.
import { createHash, randomBytes } from 'node:crypto';
import { FieldValue, Timestamp, type Firestore } from 'firebase-admin/firestore';
import { logger } from 'firebase-functions';

// mcpAdmins/{uid} = { enabled: true, email, note }. Firestore rules deny all
// app access, so nobody can add themselves from the app: only someone with
// Firebase console access can grant it. Being a Pluto admin (adminUsers) is
// also required, so removing either entry cuts access off on the next call.
export const mcpAdminsCollection = 'mcpAdmins';
export const auditCollection = 'mcpAuditLog';
const rateLimitCollection = 'mcpRateLimits';
const AUDIT_KEEP_MS = 400 * 86400_000;

export const sha256 = (value: string) => createHash('sha256').update(value).digest('hex');
export const randomToken = (prefix: string) => `${prefix}_${randomBytes(32).toString('base64url')}`;

export class HttpError extends Error {
  constructor(readonly status: number, message: string, readonly code = 'error') { super(message); }
}

export async function connectorAccess(db: Firestore, uid: string) {
  const [admin, grant] = await Promise.all([db.collection('adminUsers').doc(uid).get(), db.collection(mcpAdminsCollection).doc(uid).get()]);
  return admin.exists && grant.exists && grant.data()?.enabled === true;
}

export async function rateLimit(db: Firestore, identity: string, lane: string, limit: number, windowMs: number) {
  const bucket = Math.floor(Date.now() / windowMs);
  const ref = db.collection(rateLimitCollection).doc(sha256(`${lane}:${windowMs}:${bucket}:${identity}`));
  await db.runTransaction(async tx => {
    const count = (await tx.get(ref)).data()?.count || 0;
    if (count >= limit) throw new HttpError(429, 'Too many requests. Try again in a little while.', 'rate_limited');
    tx.set(ref, { count: count + 1, expiresAt: Timestamp.fromMillis((bucket + 2) * windowMs) });
  });
}

export interface AuditEntry { event: string; uid?: string; email?: string; ip?: string; detail?: Record<string, unknown>; ok?: boolean }

/** Every sign-in, refusal and tool call. Kept about 13 months. */
export async function audit(db: Firestore, entry: AuditEntry) {
  const record = Object.fromEntries(Object.entries({ ...entry, ok: entry.ok ?? true, at: FieldValue.serverTimestamp(),
    deleteAfter: Timestamp.fromMillis(Date.now() + AUDIT_KEEP_MS) }).filter(([, v]) => v !== undefined));
  logger.info('admin-mcp', { event: entry.event, uid: entry.uid, ok: record.ok, ...(entry.detail || {}) });
  await db.collection(auditCollection).add(record).catch(error => logger.error('admin-mcp audit write failed', error));
}
