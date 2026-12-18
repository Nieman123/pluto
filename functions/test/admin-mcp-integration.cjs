// End-to-end check of the admin connector against the Firestore and Auth
// emulators: Claude-style sign-in, tool calls, preview → apply → undo,
// conflicts, scheduled updates, token rotation and access removal.
const test = require('node:test');
const assert = require('node:assert/strict');
const { createHash, randomBytes } = require('node:crypto');
if (!process.env.FIRESTORE_EMULATOR_HOST?.startsWith('127.0.0.1:') || !process.env.FIREBASE_AUTH_EMULATOR_HOST?.startsWith('127.0.0.1:') || !process.env.GCLOUD_PROJECT?.startsWith('demo-')) {
  throw new Error('Demo Firebase emulators required; never run against production.');
}
const { initializeApp } = require('firebase-admin/app');
const { getFirestore, Timestamp } = require('firebase-admin/firestore');
initializeApp({ projectId: process.env.GCLOUD_PROJECT });
const db = getFirestore();
const { createAdminMcpApp } = require('../lib/admin-mcp');
const { publishScheduledUpdates } = require('../lib/festival-push');
const { parseLocal } = require('../lib/admin-mcp/time');

const run = randomBytes(4).toString('hex');
const fid = `fest-${run}`;
const at = s => Timestamp.fromMillis(parseLocal(s, 'America/New_York'));
const callback = 'https://claude.ai/api/mcp/auth_callback';
let base, server;

async function googleSignIn(email) {
  const postBody = `id_token=${encodeURIComponent(JSON.stringify({ sub: `g-${email}`, email, email_verified: true }))}&providerId=google.com`;
  const res = await fetch(`http://${process.env.FIREBASE_AUTH_EMULATOR_HOST}/identitytoolkit.googleapis.com/v1/accounts:signInWithIdp?key=demo`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ requestUri: 'http://localhost', postBody, returnSecureToken: true }) });
  const body = await res.json();
  assert.ok(body.idToken, JSON.stringify(body));
  return { uid: body.localId, idToken: body.idToken };
}
const json = async (path, init = {}) => { const res = await fetch(base + path, init); return { res, body: await res.json().catch(() => null) }; };
const form = (path, fields) => json(path, { method: 'POST', headers: { 'Content-Type': 'application/x-www-form-urlencoded' }, body: new URLSearchParams(fields).toString() });

async function connect(clientId, idToken) {
  const verifier = randomBytes(40).toString('base64url');
  const challenge = createHash('sha256').update(verifier).digest('base64url');
  const page = await fetch(`${base}/mcp/oauth/authorize?${new URLSearchParams({ response_type: 'code', client_id: clientId, redirect_uri: callback, code_challenge: challenge, code_challenge_method: 'S256', state: 'st8' })}`);
  assert.equal(page.status, 200);
  assert.match(page.headers.get('content-security-policy'), /frame-ancestors 'none'/);
  const request = /data-request="([^"]+)"/.exec(await page.text())[1];
  const approved = await json('/mcp/oauth/approve', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ request, idToken }) });
  return { verifier, request, approved };
}

let rpcId = 0;
async function mcp(token, method, params = {}) {
  const res = await fetch(`${base}/mcp`, { method: 'POST', headers: { 'Content-Type': 'application/json', Accept: 'application/json, text/event-stream', Authorization: `Bearer ${token}` },
    body: JSON.stringify({ jsonrpc: '2.0', id: ++rpcId, method, params }) });
  return { res, body: res.status === 200 ? await res.json() : null };
}
async function tool(token, name, args = {}) {
  const { res, body } = await mcp(token, 'tools/call', { name, arguments: args });
  assert.equal(res.status, 200);
  return { text: body.result.content[0].text, isError: !!body.result.isError };
}

test.before(async () => {
  server = createAdminMcpApp(db).listen(0, '127.0.0.1');
  await new Promise(done => server.once('listening', done));
  base = `http://127.0.0.1:${server.address().port}`;
  const ref = db.collection('festivals').doc(fid);
  await ref.set({ name: 'Manafest 2027', slug: `manafest-${run}`, status: 'live', timezone: 'America/New_York', eventIds: [`ev-${run}`],
    features: { updates: { published: true, visibility: 'holders' } } });
  await ref.collection('stages').doc('main').set({ name: 'Main Stage', sortOrder: 0 });
  await ref.collection('stages').doc('forest').set({ name: 'Forest', sortOrder: 1 });
  await ref.collection('artists').doc('a1').set({ name: 'Sunset Collective', isPublished: true });
  await ref.collection('sets').doc('s1').set({ title: 'Sunset Collective', artistIds: ['a1'], stageId: 'main', startAt: at('2027-05-22 21:00'), endAt: at('2027-05-22 22:30'), notes: '', isPublished: true, createdAt: 1 });
  await ref.collection('sets').doc('s2').set({ title: 'Moss', artistIds: [], stageId: 'forest', startAt: at('2027-05-22 20:00'), endAt: at('2027-05-22 21:00'), notes: '', isPublished: true });
  await db.collection('festivalFavorites').doc(`${fid}_fan`).set({ festivalId: fid, uid: 'fan', setIds: ['s1'] });
  // Another festival's favorites with the same set id must not be counted.
  await db.collection('festivalFavorites').doc(`other-${run}_fan`).set({ festivalId: `other-${run}`, uid: 'fan', setIds: ['s1'] });
  await db.collection('festivalAccess').doc(`${fid}_fan`).set({ festivalId: fid, uid: 'fan' });
  await db.collection('ticketingEvents').doc(`ev-${run}`).set({ status: 'published', draft: { title: 'Manafest 2027', startAt: '2027-05-21T16:00:00.000Z', offers: [{ name: 'GA', unitAmount: 15000, active: true, pools: { ga: 1 } }] } });
  await db.collection('ticketingEvents').doc(`ev-${run}`).collection('pools').doc('ga').set({ name: 'General admission', capacity: 500, sold: 320, held: 5 });
});
test.after(() => new Promise(done => server.close(done)));

test('full connector flow', async () => {
  // Discovery and the 401 that starts sign-in.
  const prm = await json('/.well-known/oauth-protected-resource/mcp');
  assert.match(prm.body.resource, /\/mcp$/);
  const meta = await json('/.well-known/oauth-authorization-server');
  assert.deepEqual(meta.body.code_challenge_methods_supported, ['S256']);
  const anonymous = await fetch(`${base}/mcp`, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: '{}' });
  assert.equal(anonymous.status, 401);
  assert.match(anonymous.headers.get('www-authenticate'), /resource_metadata="[^"]+\/\.well-known\/oauth-protected-resource\/mcp"/);

  // Only Claude's callback can register.
  const evil = await json('/mcp/oauth/register', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ redirect_uris: ['https://evil.example/cb'] }) });
  assert.equal(evil.res.status, 400);
  const reg = await json('/mcp/oauth/register', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ client_name: 'Claude', redirect_uris: [callback], token_endpoint_auth_method: 'none' }) });
  assert.equal(reg.res.status, 201);
  const clientId = reg.body.client_id;
  const badRedirect = await fetch(`${base}/mcp/oauth/authorize?client_id=${clientId}&redirect_uri=${encodeURIComponent('https://evil.example/cb')}&response_type=code`, { redirect: 'manual' });
  assert.equal(badRedirect.status, 400, 'never redirects to an unregistered address');

  // A Pluto admin who is not on the connector list is refused.
  const owner = await googleSignIn(`owner-${run}@example.com`);
  const other = await googleSignIn(`crew-${run}@example.com`);
  await db.collection('adminUsers').doc(owner.uid).set({ role: 'admin' });
  await db.collection('adminUsers').doc(other.uid).set({ role: 'admin' });
  await db.collection('mcpAdmins').doc(owner.uid).set({ enabled: true });
  const refused = await connect(clientId, other.idToken);
  assert.equal(refused.approved.res.status, 403);
  assert.match(refused.approved.body.error_description, /not allowed/);

  // The owner connects.
  const ok = await connect(clientId, owner.idToken);
  assert.equal(ok.approved.res.status, 200, JSON.stringify(ok.approved.body));
  const redirect = new URL(ok.approved.body.redirect);
  assert.equal(redirect.origin + redirect.pathname, callback);
  assert.equal(redirect.searchParams.get('state'), 'st8');
  const replayRequest = await json('/mcp/oauth/approve', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ request: ok.request, idToken: owner.idToken }) });
  assert.equal(replayRequest.res.status, 400, 'consent requests are single use');
  const code = redirect.searchParams.get('code');
  const wrong = await form('/mcp/oauth/token', { grant_type: 'authorization_code', code: 'pmk_nope', code_verifier: ok.verifier, client_id: clientId, redirect_uri: callback });
  assert.equal(wrong.body.error, 'invalid_grant');
  const tokens = await form('/mcp/oauth/token', { grant_type: 'authorization_code', code, code_verifier: ok.verifier, client_id: clientId, redirect_uri: callback });
  assert.equal(tokens.res.status, 200, JSON.stringify(tokens.body));
  assert.equal(tokens.res.headers.get('cache-control'), 'no-store');
  const again = await form('/mcp/oauth/token', { grant_type: 'authorization_code', code, code_verifier: ok.verifier, client_id: clientId, redirect_uri: callback });
  assert.equal(again.body.error, 'invalid_grant', 'codes are single use');
  const stored = await db.collection('mcpTokens').get();
  assert.ok(stored.docs.every(d => !JSON.stringify(d.data()).includes(tokens.body.access_token)), 'only token hashes are stored');
  let access = tokens.body.access_token;

  // Tools.
  const init = await mcp(access, 'initialize', { protocolVersion: '2025-06-18', capabilities: {}, clientInfo: { name: 'test', version: '1' } });
  assert.match(init.body.result.instructions, /only call apply_change after they clearly say yes/i);
  const listed = await mcp(access, 'tools/list');
  assert.deepEqual(listed.body.result.tools.map(t => t.name).sort(), ['apply_change', 'get_festival_content', 'list_changes', 'list_festivals', 'preview_changes', 'preview_undo', 'ticket_sales']);
  const content = JSON.parse((await tool(access, 'get_festival_content', { festival: `manafest-${run}`, sections: ['schedule'] })).text);
  assert.equal(content.schedule[0].startAt, '2027-05-22 20:00');
  assert.equal(content.schedule[1].stage, 'Main Stage');

  // Rain delay: preview, then apply.
  const preview = await tool(access, 'preview_changes', { festival: fid, summary: 'Rain delay', changes: [
    { section: 'schedule', action: 'update', id: 's1', fields: { startAt: '2027-05-22 23:00', endAt: '2027-05-23 00:30', stageId: 'Forest' } },
  ] });
  assert.ok(!preview.isError, preview.text);
  assert.match(preview.text, /Sat 9:00 PM–10:30 PM · Main Stage → Sat 11:00 PM–12:30 AM · Forest/);
  assert.match(preview.text, /PUSH: 1 "time\/stage change" notification/);
  const changeId = /Change id: (chg_[\w-]+)/.exec(preview.text)[1];
  assert.equal((await db.collection('festivals').doc(fid).collection('sets').doc('s1').get()).data().stageId, 'main', 'preview changes nothing');
  const applied = await tool(access, 'apply_change', { changeId });
  assert.ok(!applied.isError, applied.text);
  const moved = (await db.collection('festivals').doc(fid).collection('sets').doc('s1').get()).data();
  assert.equal(moved.stageId, 'forest');
  assert.equal(moved.startAt.toMillis(), at('2027-05-22 23:00').toMillis());
  assert.equal(moved.createdAt, 1, 'untouched fields stay');
  assert.equal(moved.lastEditedBy.changeId, changeId);
  assert.ok((await tool(access, 'apply_change', { changeId })).isError, 'a change applies once');

  // Someone edits in the admin app between preview and apply: refused.
  const p2 = await tool(access, 'preview_changes', { festival: fid, summary: 'Moss earlier', changes: [{ section: 'schedule', action: 'update', id: 's2', fields: { startAt: '2027-05-22 19:00' } }] });
  await db.collection('festivals').doc(fid).collection('sets').doc('s2').update({ notes: 'edited in app' });
  const conflict = await tool(access, 'apply_change', { changeId: /Change id: (chg_[\w-]+)/.exec(p2.text)[1] });
  assert.ok(conflict.isError); assert.match(conflict.text, /edited after the preview/);
  assert.equal((await db.collection('festivals').doc(fid).collection('sets').doc('s2').get()).data().startAt.toMillis(), at('2027-05-22 20:00').toMillis());

  // Undo restores the original slot.
  const undo = await tool(access, 'preview_undo', { changeId });
  assert.match(undo.text, /CHANGE Set "Sunset Collective" back: Sat 11:00 PM–12:30 AM · Forest → Sat 9:00 PM–10:30 PM · Main Stage/);
  assert.ok(!(await tool(access, 'apply_change', { changeId: /Change id: (chg_[\w-]+)/.exec(undo.text)[1] })).isError);
  const restored = (await db.collection('festivals').doc(fid).collection('sets').doc('s1').get()).data();
  assert.equal(restored.stageId, 'main'); assert.equal(restored.startAt.toMillis(), at('2027-05-22 21:00').toMillis());
  assert.equal((await db.collection('mcpChanges').doc(changeId).get()).data().status, 'undone');

  // Remove then undo brings the whole document back.
  const rm = await tool(access, 'preview_changes', { festival: fid, summary: 'Cancel Moss', changes: [{ section: 'schedule', action: 'remove', id: 's2' }] });
  const rmId = /Change id: (chg_[\w-]+)/.exec(rm.text)[1];
  await tool(access, 'apply_change', { changeId: rmId });
  assert.equal((await db.collection('festivals').doc(fid).collection('sets').doc('s2').get()).exists, false);
  const back = await tool(access, 'preview_undo', { changeId: rmId });
  await tool(access, 'apply_change', { changeId: /Change id: (chg_[\w-]+)/.exec(back.text)[1] });
  assert.equal((await db.collection('festivals').doc(fid).collection('sets').doc('s2').get()).data().notes, 'edited in app');

  // Scheduled update: held back, then posted by the worker.
  const soon = new Date(Date.now() + 3600_000);
  const local = new Intl.DateTimeFormat('sv-SE', { timeZone: 'America/New_York', year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit' }).format(soon);
  const post = await tool(access, 'preview_changes', { festival: fid, summary: 'Gates reminder', changes: [{ section: 'updates', action: 'add', fields: { title: 'Gates open in 1 hour', scheduledFor: local } }] });
  assert.match(post.text, /PUSH: each posted update notifies about 1 people/);
  await tool(access, 'apply_change', { changeId: /Change id: (chg_[\w-]+)/.exec(post.text)[1] });
  const updates = await db.collection('festivals').doc(fid).collection('updates').get();
  assert.equal(updates.size, 1); assert.equal(updates.docs[0].data().isPublished, false);
  assert.equal(await publishScheduledUpdates(db, Date.now()), 0);
  assert.equal(await publishScheduledUpdates(db, Date.now() + 2 * 3600_000), 1);
  const posted = (await updates.docs[0].ref.get()).data();
  assert.equal(posted.isPublished, true); assert.equal(posted.sendPush, true); assert.equal(posted.scheduledFor, null);

  // Read-only sales.
  const sales = JSON.parse((await tool(access, 'ticket_sales', { festival: fid })).text);
  assert.deepEqual(sales.events[0].capacity[0], { pool: 'General admission', capacity: 500, sold: 320, inCheckouts: 5, remaining: 175 });
  assert.equal(sales.events[0].ticketTypes[0].price, '$150.00');

  const history = JSON.parse((await tool(access, 'list_changes', { festival: fid })).text);
  assert.ok(history.some(c => c.changeId === changeId && c.status === 'undone'));
  const log = await db.collection('mcpAuditLog').where('uid', '==', owner.uid).get();
  assert.ok(log.docs.some(d => d.data().event === 'tool.apply_change'));
  assert.ok(log.docs.some(d => d.data().event === 'oauth.connected'));

  // Refresh tokens rotate; replaying an old one ends the connection.
  const r1 = await form('/mcp/oauth/token', { grant_type: 'refresh_token', refresh_token: tokens.body.refresh_token, client_id: clientId });
  assert.equal(r1.res.status, 200);
  access = r1.body.access_token;
  assert.equal((await mcp(access, 'tools/list')).res.status, 200);
  const replay = await form('/mcp/oauth/token', { grant_type: 'refresh_token', refresh_token: tokens.body.refresh_token, client_id: clientId });
  assert.equal(replay.body.error, 'invalid_grant');
  assert.equal((await mcp(access, 'tools/list')).res.status, 401, 'replay revokes the whole connection');

  // Taking someone off the list cuts them off on the next call.
  const fresh = await connect(clientId, owner.idToken);
  const t2 = await form('/mcp/oauth/token', { grant_type: 'authorization_code', code: new URL(fresh.approved.body.redirect).searchParams.get('code'), code_verifier: fresh.verifier, client_id: clientId, redirect_uri: callback });
  assert.equal((await mcp(t2.body.access_token, 'tools/list')).res.status, 200);
  await db.collection('mcpAdmins').doc(owner.uid).set({ enabled: false });
  assert.equal((await mcp(t2.body.access_token, 'tools/list')).res.status, 401);
});
