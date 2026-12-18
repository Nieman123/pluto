// Sign-in for the admin connector (OAuth 2.1 authorization code + PKCE, the
// flow Claude's custom connectors use).
//
// 1. Claude registers itself (dynamic client registration). Only Claude's own
//    callback address is accepted, so codes can never be sent anywhere else.
// 2. Claude opens /mcp/oauth/authorize. That page makes the person sign in
//    with Google right then (nothing remembered), shows what Claude will be
//    able to do, and waits for Allow.
// 3. The server checks the fresh Google sign-in, that the account is a Pluto
//    admin AND on the mcpAdmins list, then hands Claude a one-time code.
// 4. Claude swaps the code for a 1-hour access token and a 30-day refresh
//    token. Only SHA-256 hashes of tokens are stored. Refresh tokens rotate on
//    every use; replaying an old one revokes the whole connection.
// 5. Every MCP call re-checks the token and both access lists, so removing
//    someone takes effect on their very next request.
import express, { type NextFunction, type Request, type Response } from 'express';
import { getAuth } from 'firebase-admin/auth';
import { FieldValue, Timestamp, type Firestore } from 'firebase-admin/firestore';
import { deploymentConfig } from '../deployment-config';
import { consentPage, consentScript, consentStyles, consentPolicy, errorPage } from './consent';
import { HttpError, audit, connectorAccess, randomToken, rateLimit, sha256 } from './security';
import type { Actor } from './changes';

export const ALLOWED_REDIRECTS = ['https://claude.ai/api/mcp/auth_callback', 'https://claude.com/api/mcp/auth_callback'];
export const SCOPE = 'pluto-festival-admin';
const ACCESS_TTL = 3600_000;
const REFRESH_TTL = 30 * 86400_000;
const CODE_TTL = 2 * 60_000;
const REQUEST_TTL = 10 * 60_000;
const SIGN_IN_FRESH_MS = 10 * 60_000;

const col = {
  clients: 'mcpOAuthClients', requests: 'mcpAuthRequests', codes: 'mcpAuthCodes', grants: 'mcpGrants', tokens: 'mcpTokens',
};

export function urls() {
  const base = deploymentConfig().baseUrl;
  return {
    issuer: base, resource: `${base}/mcp`,
    authorize: `${base}/mcp/oauth/authorize`, token: `${base}/mcp/oauth/token`, register: `${base}/mcp/oauth/register`, revoke: `${base}/mcp/oauth/revoke`,
    resourceMetadata: `${base}/.well-known/oauth-protected-resource/mcp`,
  };
}

export function verifyPkce(verifier: unknown, challenge: string) {
  if (typeof verifier !== 'string' || !/^[A-Za-z0-9._~-]{43,128}$/.test(verifier)) return false;
  return Buffer.from(sha256(verifier), 'hex').toString('base64url') === challenge;
}

const noStore = (res: Response) => res.set({ 'Cache-Control': 'no-store', Pragma: 'no-cache' });
const oauthError = (res: Response, status: number, error: string, description: string) => noStore(res).status(status).json({ error, error_description: description });
const ipOf = (req: Request) => req.ip || 'unknown';

function redirectWith(uri: string, params: Record<string, string>) {
  const url = new URL(uri);
  for (const [k, v] of Object.entries(params)) if (v) url.searchParams.set(k, v);
  return url.toString();
}

async function issueTokens(db: Firestore, grant: { id: string; uid: string; email: string; clientId: string }) {
  const access = randomToken('pma'), refresh = randomToken('pmr'), now = Date.now();
  const batch = db.batch();
  batch.set(db.collection(col.tokens).doc(sha256(access)), { kind: 'access', grantId: grant.id, uid: grant.uid, email: grant.email, clientId: grant.clientId,
    expiresAt: Timestamp.fromMillis(now + ACCESS_TTL), deleteAfter: Timestamp.fromMillis(now + ACCESS_TTL + 86400_000) });
  batch.set(db.collection(col.tokens).doc(sha256(refresh)), { kind: 'refresh', grantId: grant.id, uid: grant.uid, email: grant.email, clientId: grant.clientId,
    expiresAt: Timestamp.fromMillis(now + REFRESH_TTL), deleteAfter: Timestamp.fromMillis(now + REFRESH_TTL + 86400_000) });
  await batch.commit();
  return { access_token: access, token_type: 'Bearer', expires_in: ACCESS_TTL / 1000, refresh_token: refresh, scope: SCOPE };
}

async function revokeGrant(db: Firestore, grantId: string, reason: string) {
  await db.collection(col.grants).doc(grantId).set({ revokedAt: FieldValue.serverTimestamp(), revokedReason: reason }, { merge: true });
}

/** Resolves a bearer token to the admin it belongs to, or null. */
export async function authenticate(db: Firestore, header: string | undefined): Promise<Actor | null> {
  const match = /^Bearer ([A-Za-z0-9_-]{20,200})$/.exec(header || '');
  if (!match || !match[1].startsWith('pma_')) return null;
  const token = (await db.collection(col.tokens).doc(sha256(match[1])).get()).data();
  if (!token || token.kind !== 'access' || token.expiresAt.toMillis() < Date.now()) return null;
  const grant = (await db.collection(col.grants).doc(token.grantId).get()).data();
  if (!grant || grant.revokedAt) return null;
  if (!(await connectorAccess(db, token.uid))) return null;
  return { uid: token.uid, email: token.email };
}

export function bearerChallenge(res: Response, error?: string) {
  const parts = [`resource_metadata="${urls().resourceMetadata}"`, `scope="${SCOPE}"`];
  if (error) parts.unshift(`error="${error}"`);
  res.set('WWW-Authenticate', `Bearer ${parts.join(', ')}`);
}

export function oauthRouter(db: Firestore) {
  const router = express.Router();
  const body = [express.json({ limit: '16kb' }), express.urlencoded({ extended: false, limit: '16kb' })];

  const protectedResource = (_req: Request, res: Response) => {
    const u = urls();
    res.set('Cache-Control', 'public, max-age=300').json({ resource: u.resource, authorization_servers: [u.issuer], scopes_supported: [SCOPE],
      bearer_methods_supported: ['header'], resource_name: 'Pluto festival admin' });
  };
  router.get('/.well-known/oauth-protected-resource/mcp', protectedResource);
  router.get('/.well-known/oauth-protected-resource', protectedResource);
  router.get('/.well-known/oauth-authorization-server', (_req, res) => {
    const u = urls();
    res.set('Cache-Control', 'public, max-age=300').json({
      issuer: u.issuer, authorization_endpoint: u.authorize, token_endpoint: u.token, registration_endpoint: u.register, revocation_endpoint: u.revoke,
      response_types_supported: ['code'], grant_types_supported: ['authorization_code', 'refresh_token'], code_challenge_methods_supported: ['S256'],
      token_endpoint_auth_methods_supported: ['none'], revocation_endpoint_auth_methods_supported: ['none'], scopes_supported: [SCOPE],
    });
  });

  router.post('/mcp/oauth/register', ...body, async (req, res, next) => {
    try {
      await rateLimit(db, ipOf(req), 'register', 20, 3600_000);
      const redirects: unknown = req.body?.redirect_uris;
      if (!Array.isArray(redirects) || !redirects.length || redirects.some(r => !ALLOWED_REDIRECTS.includes(r))) {
        await audit(db, { event: 'oauth.register.refused', ip: ipOf(req), ok: false, detail: { redirects: Array.isArray(redirects) ? redirects.slice(0, 5).map(String) : [] } });
        return oauthError(res, 400, 'invalid_redirect_uri', 'This server only works with Claude (claude.ai).');
      }
      const method = req.body?.token_endpoint_auth_method ?? 'none';
      if (method !== 'none') return oauthError(res, 400, 'invalid_client_metadata', 'Only public clients (PKCE, no client secret) are supported.');
      const clientId = randomToken('pmc'), clientName = String(req.body?.client_name || 'Claude').slice(0, 80);
      await db.collection(col.clients).doc(clientId).set({ clientName, redirectUris: redirects, createdAt: FieldValue.serverTimestamp() });
      noStore(res).status(201).json({ client_id: clientId, client_id_issued_at: Math.floor(Date.now() / 1000), client_name: clientName, redirect_uris: redirects,
        token_endpoint_auth_method: 'none', grant_types: ['authorization_code', 'refresh_token'], response_types: ['code'], scope: SCOPE });
    } catch (error) { next(error); }
  });

  router.get('/mcp/oauth/authorize', async (req, res, next) => {
    try {
      await rateLimit(db, ipOf(req), 'authorize', 60, 3600_000);
      const q = Object.fromEntries(Object.entries(req.query).map(([k, v]) => [k, typeof v === 'string' ? v : '']));
      const client = q.client_id ? (await db.collection(col.clients).doc(q.client_id).get()).data() : undefined;
      // Until the redirect address is proven to be Claude's, errors stay on this page.
      if (!client || !client.redirectUris.includes(q.redirect_uri) || !ALLOWED_REDIRECTS.includes(q.redirect_uri)) {
        return res.status(400).set('Content-Security-Policy', consentPolicy(deploymentConfig().web.authDomain)).send(errorPage('This sign-in link is not valid. Start again from Claude.'));
      }
      const back = (error: string, description: string) => res.redirect(302, redirectWith(q.redirect_uri, { error, error_description: description, state: q.state }));
      if (q.response_type !== 'code') return back('unsupported_response_type', 'Only the code flow is supported.');
      if (!/^[A-Za-z0-9_-]{43}$/.test(q.code_challenge) || q.code_challenge_method !== 'S256') return back('invalid_request', 'PKCE with S256 is required.');
      if (q.resource && q.resource.replace(/\/$/, '') !== urls().resource) return back('invalid_target', 'Unknown resource.');
      const request = randomToken('pmq');
      await db.collection(col.requests).doc(sha256(request)).set({ clientId: q.client_id, redirectUri: q.redirect_uri, state: q.state.slice(0, 500),
        codeChallenge: q.code_challenge, expiresAt: Timestamp.fromMillis(Date.now() + REQUEST_TTL), used: false,
        deleteAfter: Timestamp.fromMillis(Date.now() + 86400_000) });
      noStore(res).set({ 'Content-Security-Policy': consentPolicy(deploymentConfig().web.authDomain), 'X-Frame-Options': 'DENY', 'Referrer-Policy': 'no-referrer', 'X-Content-Type-Options': 'nosniff' })
        .type('html').send(consentPage({ request, redirectHost: new URL(q.redirect_uri).host, web: deploymentConfig().web, environment: deploymentConfig().environment }));
    } catch (error) { next(error); }
  });
  router.get('/mcp/oauth/consent.js', (_req, res) => res.type('text/javascript').set('Cache-Control', 'no-cache').send(consentScript));
  router.get('/mcp/oauth/consent.css', (_req, res) => res.type('text/css').set('Cache-Control', 'no-cache').send(consentStyles));

  // Called by the consent page. The request handle is single-use and expires in 10 minutes.
  async function takeRequest(request: unknown) {
    if (typeof request !== 'string' || !request.startsWith('pmq_')) throw new HttpError(400, 'This sign-in link is not valid. Start again from Claude.');
    const ref = db.collection(col.requests).doc(sha256(request));
    return db.runTransaction(async tx => {
      const data = (await tx.get(ref)).data();
      if (!data || data.used || data.expiresAt.toMillis() < Date.now()) throw new HttpError(400, 'This sign-in link expired. Start again from Claude.');
      tx.update(ref, { used: true });
      return data;
    });
  }

  router.post('/mcp/oauth/approve', express.json({ limit: '16kb' }), async (req, res, next) => {
    try {
      await rateLimit(db, ipOf(req), 'approve', 30, 3600_000);
      let decoded;
      try { decoded = await getAuth().verifyIdToken(String(req.body?.idToken || ''), true); }
      catch { throw new HttpError(401, 'Google sign-in could not be verified. Try again.'); }
      const fresh = decoded.auth_time * 1000 > Date.now() - SIGN_IN_FRESH_MS;
      const provider = decoded.firebase?.sign_in_provider;
      const allowed = fresh && provider === 'google.com' && await connectorAccess(db, decoded.uid);
      if (!allowed) {
        await audit(db, { event: 'oauth.approve.refused', uid: decoded.uid, email: decoded.email, ip: ipOf(req), ok: false, detail: { fresh, provider } });
        throw new HttpError(403, !fresh ? 'Please sign in again.' : provider !== 'google.com' ? 'Use Google sign-in.'
          : 'This account is not allowed to use the Pluto admin connector. Ask the project owner to add you.');
      }
      const request = await takeRequest(req.body?.request);
      const code = randomToken('pmk');
      await db.collection(col.codes).doc(sha256(code)).set({ clientId: request.clientId, redirectUri: request.redirectUri, codeChallenge: request.codeChallenge,
        uid: decoded.uid, email: decoded.email || '', expiresAt: Timestamp.fromMillis(Date.now() + CODE_TTL), deleteAfter: Timestamp.fromMillis(Date.now() + 86400_000) });
      await audit(db, { event: 'oauth.approve', uid: decoded.uid, email: decoded.email, ip: ipOf(req), detail: { clientId: request.clientId } });
      noStore(res).json({ redirect: redirectWith(request.redirectUri, { code, state: request.state }) });
    } catch (error) { next(error); }
  });

  router.post('/mcp/oauth/deny', express.json({ limit: '16kb' }), async (req, res, next) => {
    try {
      const request = await takeRequest(req.body?.request);
      noStore(res).json({ redirect: redirectWith(request.redirectUri, { error: 'access_denied', error_description: 'The request was cancelled.', state: request.state }) });
    } catch (error) { next(error); }
  });

  router.post('/mcp/oauth/token', ...body, async (req, res, next) => {
    try {
      await rateLimit(db, ipOf(req), 'token', 120, 3600_000);
      const p = req.body || {};
      if (p.grant_type === 'authorization_code') {
        const ref = db.collection(col.codes).doc(sha256(String(p.code || '')));
        const code = await db.runTransaction(async tx => {
          const data = (await tx.get(ref)).data();
          if (data) tx.delete(ref);
          return data;
        });
        if (!code || code.expiresAt.toMillis() < Date.now() || code.clientId !== p.client_id || code.redirectUri !== p.redirect_uri || !verifyPkce(p.code_verifier, code.codeChallenge)) {
          return oauthError(res, 400, 'invalid_grant', 'The code is invalid or expired.');
        }
        if (!(await connectorAccess(db, code.uid))) return oauthError(res, 400, 'invalid_grant', 'This account no longer has access.');
        const grant = db.collection(col.grants).doc();
        await grant.set({ uid: code.uid, email: code.email, clientId: code.clientId, createdAt: FieldValue.serverTimestamp() });
        await audit(db, { event: 'oauth.connected', uid: code.uid, email: code.email, ip: ipOf(req), detail: { grantId: grant.id } });
        return noStore(res).json(await issueTokens(db, { id: grant.id, uid: code.uid, email: code.email, clientId: code.clientId }));
      }
      if (p.grant_type === 'refresh_token') {
        const ref = db.collection(col.tokens).doc(sha256(String(p.refresh_token || '')));
        const outcome = await db.runTransaction(async tx => {
          const data = (await tx.get(ref)).data();
          if (!data || data.kind !== 'refresh') return { ok: false as const };
          if (data.usedAt) return { ok: false as const, replay: data };
          tx.update(ref, { usedAt: FieldValue.serverTimestamp() });
          return { ok: true as const, data };
        });
        if (!outcome.ok) {
          if (outcome.replay) {
            await revokeGrant(db, outcome.replay.grantId, 'refresh-token-replay');
            await audit(db, { event: 'oauth.refresh.replay', uid: outcome.replay.uid, email: outcome.replay.email, ip: ipOf(req), ok: false, detail: { grantId: outcome.replay.grantId } });
          }
          return oauthError(res, 400, 'invalid_grant', 'The refresh token is invalid.');
        }
        const t = outcome.data;
        const grant = (await db.collection(col.grants).doc(t.grantId).get()).data();
        if (t.expiresAt.toMillis() < Date.now() || t.clientId !== p.client_id || !grant || grant.revokedAt || !(await connectorAccess(db, t.uid))) {
          return oauthError(res, 400, 'invalid_grant', 'The connection has ended. Reconnect from Claude.');
        }
        return noStore(res).json(await issueTokens(db, { id: t.grantId, uid: t.uid, email: t.email, clientId: t.clientId }));
      }
      return oauthError(res, 400, 'unsupported_grant_type', 'Use authorization_code or refresh_token.');
    } catch (error) { next(error); }
  });

  router.post('/mcp/oauth/revoke', ...body, async (req, res, next) => {
    try {
      const token = (await db.collection(col.tokens).doc(sha256(String(req.body?.token || ''))).get()).data();
      if (token) { await revokeGrant(db, token.grantId, 'revoked-by-client'); await audit(db, { event: 'oauth.revoked', uid: token.uid, email: token.email, ip: ipOf(req) }); }
      noStore(res).status(200).end();
    } catch (error) { next(error); }
  });

  router.use('/mcp/oauth', (error: unknown, _req: Request, res: Response, _next: NextFunction) => {
    const status = error instanceof HttpError ? error.status : 500;
    if (status === 500) console.error('admin-mcp oauth error', error);
    noStore(res).status(status).json({ error: error instanceof HttpError ? error.code : 'server_error',
      error_description: error instanceof HttpError ? error.message : 'Something went wrong. Try again.' });
  });
  return router;
}
