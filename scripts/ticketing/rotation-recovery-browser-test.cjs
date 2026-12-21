const assert = require('node:assert/strict');
const { randomUUID, randomBytes } = require('node:crypto');
const { readFile } = require('node:fs/promises');
const { resolve } = require('node:path');
const { createRequire } = require('node:module');
const { chromium } = require('playwright');
const backend = createRequire(resolve(__dirname, '../../functions/package.json'));
const { fixture } = require('../../functions/test/ticketing-fixture.cjs');
process.env.GCLOUD_PROJECT = 'demo-pluto-ticketing'; process.env.FIRESTORE_EMULATOR_HOST = '127.0.0.1:8185';
backend('firebase-admin/app').initializeApp({ projectId: 'demo-pluto-ticketing' });
const db = backend('firebase-admin/firestore').getFirestore(), base = 'http://127.0.0.1:4173';
async function api(page, path, data) {
  return page.evaluate(async ({ path, data }) => {
    const { getAuth } = await import('https://www.gstatic.com/firebasejs/12.1.0/firebase-auth.js');
    const token = await getAuth().currentUser?.getIdToken();
    const response = await fetch(`/tickets/api/${path}`, { method: 'POST', headers: { 'Content-Type': 'application/json', ...(token ? { Authorization: `Bearer ${token}` } : {}) }, body: JSON.stringify(data) });
    const result = await response.json(); if (!response.ok) throw new Error(result.error); return result;
  }, { path, data });
}
async function queue(page) {
  return page.evaluate(() => new Promise((resolve, reject) => {
    const open = indexedDB.open('pluto-admission', 1); open.onerror = () => reject(open.error);
    open.onsuccess = () => { const db = open.result, request = db.transaction('queue').objectStore('queue').getAll(); request.onsuccess = () => { resolve(request.result); db.close(); }; request.onerror = () => reject(request.error); };
  }));
}
// Keep the real admission service worker enabled: it is part of the offline
// scenario. Inject HTTP failures at fetch rather than routing below its network
// layer, and assert consumption so a missed mock cannot admit the fixture.
async function mockApiError(page, path, error) {
  await page.evaluate(({ path, error }) => {
    if (!window.rotationApiMocks) {
      window.rotationApiMocks = new Map();
      const original = window.fetch.bind(window);
      window.fetch = async (input, init) => {
        const request = new Request(input, init);
        const mock = window.rotationApiMocks.get(new URL(request.url).pathname);
        if (!mock || request.method !== 'POST') return original(input, init);
        mock.requests.push(await request.clone().json());
        return new Response(JSON.stringify(mock.body), { status: mock.status, headers: { 'Content-Type': 'application/json' } });
      };
    }
    if (error) window.rotationApiMocks.set(`/tickets/api/${path}`, { ...error, requests: [] });
    else window.rotationApiMocks.delete(`/tickets/api/${path}`);
  }, { path, error });
}
async function mockedRequests(page, path) {
  return page.evaluate(path => window.rotationApiMocks.get(`/tickets/api/${path}`).requests, path);
}
(async () => {
  const browser = await chromium.launch(); let page;
  try {
    const adminContext = await browser.newContext({ ignoreHTTPSErrors: true }), admin = await adminContext.newPage();
    await admin.goto(`${base}/tickets/admin`); await admin.locator('#preview-staff-sign-in').click(); await admin.locator('#staff-controls:not([hidden])').waitFor();
    // A queued close event must not destroy a newly opened review form. Exercise
    // the actual dialog handlers with both transitions in the same browser turn.
    assert.equal(await admin.evaluate(async () => {
      const modal = document.querySelector('#ticketing-dialog'), content = document.querySelector('#ticketing-dialog-content');
      content.textContent = 'Previous order details'; modal.showModal();
      const closed = new Promise(resolve => modal.addEventListener('close', resolve, { once: true }));
      modal.close(); content.innerHTML = '<form data-reopened-review><textarea name="note">Organizer review</textarea></form>'; modal.showModal();
      await closed;
      const retained = !!content.querySelector('[data-reopened-review]');
      const cleaned = new Promise(resolve => modal.addEventListener('close', resolve, { once: true })); modal.close(); await cleaned;
      return retained;
    }), true, 'a stale close event must preserve a reopened review form');
    const eventId = randomUUID(), draft = fixture(true); draft.slug += `-${eventId}`;
    await api(admin, 'staff/save', { eventId, draft, revision: 0 }); await api(admin, 'staff/publish', { eventId, publicationVersion: 0, action: 'publish', revision: 1 });
    const accessKey = randomBytes(32).toString('hex'), order = await api(admin, 'staff/cash', { eventId, accessKey, items: [{ offerId: 'weekend', quantity: 1 }], name: 'Recovery attendee', email: 'rotation@preview.invalid', comp: true, reason: 'Rotation recovery test' });
    const ticket = (await api(admin, 'order', { orderId: order.orderId, accessKey })).tickets[0];
    const pin = await api(admin, 'staff/scanner-pins/create', { eventId, label: 'Emergency recovery door' });
    const context = await browser.newContext({ ignoreHTTPSErrors: true }); page = await context.newPage();
    await page.goto(`${base}/tickets/staff`); await page.locator('#scanner-pin').fill(pin.pin); await page.getByRole('button', { name: 'Start scanning', exact: true }).click(); await page.locator('#scanner-session:not([hidden])').waitFor();
    await page.locator('#admission-sync').click(); await page.locator('#ticketing-message').filter({ hasText: 'prepared for offline use' }).waitFor();
    await page.evaluate(async () => { await navigator.serviceWorker.ready; });
    await context.setOffline(true); await page.locator('[name=qr]').fill(ticket.qr); await page.locator('#admission-form button').click();
    await page.locator('#admission-results > article').filter({ hasText: 'Offline: queued' }).waitFor();
    assert.equal((await queue(page)).length, 1);
    // The backend tests verify actual revocation. This exercises its HTTP error contract and device recovery.
    await mockApiError(page, 'staff/scan', { status: 409, body: { error: 'Invalid ticket. Its signing key is no longer accepted.', code: 'ticket-key-unavailable' } });
    await context.setOffline(false);
    await page.locator('#admission-sync').click(); await page.locator('#ticketing-message').filter({ hasText: '1 previous scan is retained' }).waitFor();
    const revokedRequests = await mockedRequests(page, 'staff/scan');
    assert.equal(revokedRequests.length, 1, 'the simulated revoked-key response must be consumed');
    assert.equal(revokedRequests[0].offline, true); assert.equal(revokedRequests[0].qr, ticket.qr);
    const retained = await queue(page); assert.equal(retained.length, 1); assert.equal(retained[0].keyRotationBlocked, true); assert.equal(retained[0].qr, ticket.qr);
    assert.equal((await db.collection('ticketingTickets').doc(ticket.id).get()).data().admission, null, 'the revoked-key simulation cannot record real admission');
    await page.reload(); await page.locator('#scanner-session:not([hidden])').waitFor();
    // The duplicate guard needs the restored manifest, not just the session.
    await page.locator('#admission-cache-status').filter({ hasText: '1 queued scans' }).waitFor();
    await page.locator('[name=qr]').fill(ticket.qr); await page.locator('#admission-form button').click(); await page.locator('#ticketing-message').filter({ hasText: 'unresolved offline admission' }).waitFor();
    assert.equal((await db.collection('ticketingTickets').doc(ticket.id).get()).data().admission, null);
    const reportDownload = page.waitForEvent('download'); await page.locator('#admission-export').click();
    const report = JSON.parse(await readFile(await (await reportDownload).path(), 'utf8'));
    assert.equal(report.eventId, eventId); assert.equal(report.records[0].qr, ticket.qr); assert.equal(report.records[0].keyRotationBlocked, true);
    assert.equal(report.records[0].orderId, order.orderId);
    assert.equal(await page.locator('#admission-archive-reviewed').isVisible(), false, 'PIN staff cannot archive organizer reviews');
    await page.getByRole('button', { name: 'End scanner session' }).click(); await page.locator('#scanner-login:not([hidden])').waitFor();
    await page.locator('#preview-staff-sign-in').click(); await page.locator('#ticketing-message').filter({ hasText: 'Your assigned events are ready.' }).waitFor(); await page.locator('#staff-event').selectOption(eventId);
    await page.locator('#admission-sync').click();
    // Replay exposes the archive button before sync's final manifest refresh.
    // Wait for sync to finish so that refresh cannot consume the denial intended
    // for the archive submission below.
    await page.locator('#ticketing-message').filter({ hasText: 'Admission is prepared for offline use. 1 previous scan is retained' }).waitFor();
    await page.locator('#admission-sync:not([disabled])').waitFor();
    await page.locator('#admission-archive-reviewed:not([hidden])').waitFor();
    await page.locator('#admission-archive-reviewed').click();
    await page.getByRole('button', { name: 'Review order', exact: true }).click(); await page.locator('#ticketing-dialog').getByText('Recovery attendee', { exact: true }).first().waitFor();
    await page.locator('#ticketing-dialog-close').click(); await page.locator('#admission-archive-reviewed').click();
    await page.locator('#archive-offline-form [name=note]').fill('Organizer verified no admission in the order dashboard; rejected this retained record.');
    await mockApiError(page, 'staff/offline-conflicts', { status: 403, body: { error: 'Manager access was revoked.' } });
    await page.locator('#archive-offline-form button').click(); await page.locator('#ticketing-message').filter({ hasText: 'Manager access was revoked' }).waitFor();
    assert.equal((await mockedRequests(page, 'staff/offline-conflicts')).length, 1, 'the manager denial must be consumed');
    assert.equal((await queue(page)).length, 1, 'failed current manager authorization cannot discard retained evidence');
    await mockApiError(page, 'staff/offline-conflicts', null);
    const authorized = page.waitForResponse(response => new URL(response.url()).pathname === '/tickets/api/staff/offline-conflicts' && response.request().method() === 'POST');
    await page.locator('#archive-offline-form button').click(); assert.equal((await authorized).status(), 200, 'the retry must obtain fresh real manager authorization');
    await page.locator('#ticketing-message').filter({ hasText: 'records archived' }).waitFor();
    assert.equal((await queue(page)).length, 0); assert.equal((await db.collection('ticketingTickets').doc(ticket.id).get()).data().admission, null, 'archiving a device record never grants admission');
    const archivedDownload = page.waitForEvent('download'); await page.locator('#admission-export').click();
    const archived = JSON.parse(await readFile(await (await archivedDownload).path(), 'utf8'));
    assert.equal(archived.records[0].reviewedBy, 'ticketing-preview-admin'); assert.ok(archived.records[0].note);
    // The scanner ignores another scan for 1.8 seconds after the last one.
    // A fast machine can finish the whole review above inside that window.
    await page.waitForTimeout(2000);
    await page.locator('[name=qr]').fill(ticket.qr); await page.locator('#admission-form button').click(); await page.locator('#admission-results > article').filter({ hasText: 'ACCEPTED' }).waitFor();
    assert.ok((await db.collection('ticketingTickets').doc(ticket.id).get()).data().admission, 'a fresh authorized scan works after organizer review clears the device hold');
    console.log('Rotation recovery browser passed: refreshed keys, retained/exported blocked queue, duplicate guard, fresh manager authorization and local review without admission.');
  } catch (error) { if (page) await page.screenshot({ path: 'tmp/rotation-recovery-failure.png', fullPage: true }).catch(() => {}); throw error; }
  finally { await browser.close(); }
})().catch(error => { console.error(error); process.exit(1); });
