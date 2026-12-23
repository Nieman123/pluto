const assert = require('node:assert/strict');
const { randomUUID, createHash } = require('node:crypto');
const { createRequire } = require('node:module');
const { resolve } = require('node:path');
const { chromium } = require('playwright');
const fillSignIn = require('../ci/app-sign-in.cjs');
assert.equal(process.env.GCLOUD_PROJECT, 'demo-pluto-ticketing');
assert.equal(process.env.FIRESTORE_EMULATOR_HOST, '127.0.0.1:8185');
const backend = createRequire(resolve(__dirname, '../../functions/package.json'));
backend('firebase-admin/app').initializeApp({ projectId: 'demo-pluto-ticketing' });
const db = backend('firebase-admin/firestore').getFirestore();
const { Catalog } = require('../../functions/lib/ticketing/catalog');
const { fixture } = require('../../functions/test/ticketing-fixture.cjs');
process.env.FIREBASE_AUTH_EMULATOR_HOST ||= '127.0.0.1:9095';
const auth = backend('firebase-admin/auth').getAuth();
const base = 'http://127.0.0.1:4173', uid = `checkout-return-${randomUUID()}`;
const planBuyer = { uid: `plan-${uid}`, email: `plan-${uid}@preview.invalid`, password: 'Local-plan-buyer-2026!', emailVerified: true, displayName: 'Plan Buyer' };
const events = [];
(async () => {
  let browser;
  try {
    await db.collection('adminUsers').doc(uid).set({ role: 'admin' });
    const catalog = new Catalog();
    for (const mode of ['tickets', 'rsvp', 'rsvp-approval', 'free-ticket']) {
      const eventId = randomUUID(), draft = fixture();
      draft.slug = `native-return-${eventId}`; draft.registrationMode = mode === 'free-ticket' ? 'tickets' : mode;
      draft.offers = [draft.offers[0]];
      if (mode !== 'tickets') { draft.offers[0].unitAmount = 0; draft.offers[0].maxPerOrder = 1; }
      await catalog.save(eventId, draft, 0, uid); await catalog.publish(eventId, 'publish', 1, uid);
      events.push({ eventId, slug: draft.slug });
    }
    browser = await chromium.launch({ headless: true });
    // Provider completion is simulated; real Stripe redirect construction is
    // checked by the backend integration test with its fake Stripe service.
    for (const flow of ['paid', 'free', 'rsvp', 'pending-approval', 'cancel-paid', 'web']) {
      const context = await browser.newContext({ viewport: { width: 390, height: 844 } });
      const page = await context.newPage(), requests = []; let orderId, submitted;
      await context.addInitScript(() => {
        window.Stripe = () => ({ createEmbeddedCheckoutPage: async options => {
          window.finishNativeCheckout = options.onComplete;
          return { mount() {}, destroy() {} };
        } });
      });
      await page.route('**/tickets/api/rsvp/verification', route => route.fulfill({ json: { verified: true } }));
      for (const endpoint of ['checkout', 'rsvp']) await page.route(`**/tickets/api/${endpoint}`, route => {
        submitted = route.request().postDataJSON();
        orderId = createHash('sha256').update(submitted.accessKey).digest('hex');
        return route.fulfill({ json: { orderId, status: flow === 'free' || flow === 'rsvp' || flow === 'web' ? 'paid' : flow === 'pending-approval' ? 'pending-approval' : 'open',
          clientSecret: 'fake_checkout_secret', publishableKey: 'pk_test_fixture', expiresAt: Date.now() + 1800000 } });
      });
      await page.route('**/tickets/api/cancel', route => route.fulfill({ json: { status: 'paid' } }));
      page.on('request', request => requests.push(request.url()));
      const event = events[flow === 'rsvp' ? 1 : flow === 'pending-approval' ? 2 : flow === 'free' ? 3 : 0];
      await page.goto(`${base}/events/${event.slug}${flow === 'web' ? '' : '?native_app=1'}`);
      if (flow !== 'web') assert.equal(await page.locator('#native-checkout-form a[href*="tickets"]').getAttribute('href'), 'events.pluto.app.staging://tickets');
      await page.locator('[name=buyerName]').fill('Native checkout guest');
      await page.locator('[name=email]').fill('native-checkout@preview.invalid');
      await page.locator('[data-ticket-quantity]').first().selectOption('1');
      await page.locator('#native-checkout-form [type=submit]').click();
      if (['paid', 'cancel-paid'].includes(flow)) {
        await page.waitForFunction(() => !!window.finishNativeCheckout);
        if (flow === 'paid') await page.evaluate(() => window.finishNativeCheckout());
        else await page.locator('#checkout-cancel').click();
      }
      await page.waitForURL(flow === 'web' ? '**/app/tickets?order=*' : '**/tickets/checkout-return?order=*');
      assert.equal(submitted.nativeApp, flow === 'web' ? undefined : true);
      assert.equal(new URL(page.url()).searchParams.get('order'), orderId);
      assert.equal(await page.evaluate(eventId => localStorage.getItem(`pluto-checkout-${eventId}`), event.eventId), null);
      assert.equal(await page.evaluate(order => localStorage.getItem(`pluto-order-${order}`), orderId), submitted.accessKey);
      if (flow !== 'web') {
        assert.equal(await page.locator('#native-checkout-return').getAttribute('href'), `events.pluto.app.staging://tickets?order=${orderId}`);
        assert.equal(requests.some(url => url.includes('/app/main.dart.js')), false, 'native completion never boots the Flutter web app');
        assert.equal(await page.getByRole('link', { name: 'Continue in browser' }).getAttribute('href'), `/app/tickets?order=${orderId}`);
        await page.screenshot({ path: 'tmp/native-checkout-return-mobile.png' });
      }
      await context.close();
    }
    // Someone signed out inside the app's browser signs in for a payment plan.
    // The trip through sign-in must not turn the checkout into a website one.
    const eventId = randomUUID(), draft = fixture(), day = 86400000;
    const startAt = new Date(Date.now() + 150 * day).toISOString(), endAt = new Date(Date.now() + 152 * day).toISOString();
    Object.assign(draft, { slug: `native-plan-${eventId}`, startAt, endAt, admissionStartsAt: startAt, offers: [draft.offers[0]] });
    Object.assign(draft.offers[0], { validFrom: startAt, validUntil: endAt, salesEnd: endAt });
    draft.paymentPlan = { enabled: true, depositAmount: 5000, feeAmount: 1000, maxTickets: 4, capacityPercent: 30, cadences: ['monthly'] };
    await catalog.save(eventId, draft, 0, uid); await catalog.publish(eventId, 'publish', 1, uid);
    events.push({ eventId, slug: draft.slug }); await auth.createUser(planBuyer);
    for (const native of [true, false]) {
      const context = await browser.newContext({ viewport: { width: 390, height: 844 } }), page = await context.newPage();
      const planId = createHash('sha256').update(`${native}-${eventId}`).digest('hex'); let submitted, authorization;
      await context.addInitScript(() => {
        window.Stripe = () => ({ createEmbeddedCheckoutPage: async options => { window.finishNativeCheckout = options.onComplete; return { mount() {}, destroy() {} }; } });
      });
      await page.route('**/tickets/api/plan/checkout', route => {
        submitted = route.request().postDataJSON(); authorization = route.request().headers().authorization;
        return route.fulfill({ json: { planId, status: 'open', clientSecret: 'fake_checkout_secret', publishableKey: 'pk_test_fixture', expiresAt: Date.now() + 1800000 } });
      });
      await page.goto(`${base}/events/${draft.slug}${native ? '?native_app=1' : ''}`);
      await page.locator('[name=buyerName]').fill('Plan Buyer'); await page.locator('[name=email]').fill(planBuyer.email);
      await page.locator('[data-ticket-quantity]').first().selectOption('2');
      await page.locator('[name=payPlan][value=monthly]').check();
      await page.getByRole('button', { name: 'Sign in to pay over time', exact: true }).click();
      await page.waitForURL('**/app/sign-on?returnTo=*');
      await page.locator('flt-semantics-placeholder').evaluate(el => el.click(), { timeout: 15000 }).catch(() => {});
      await fillSignIn(page, planBuyer.email, planBuyer.password);
      await page.getByRole('button', { name: 'Sign in', exact: true }).click();
      await page.waitForURL(`${base}/events/${draft.slug}*`);
      await page.getByRole('button', { name: 'Continue to deposit', exact: true }).waitFor();
      assert.equal(await page.locator('[data-ticket-quantity]').first().inputValue(), '2', 'the cart survives sign-in');
      assert.ok(await page.locator('[name=payPlan][value=monthly]').isChecked(), 'the plan choice survives sign-in');
      assert.equal(new URL(page.url()).searchParams.get('native_app'), native ? '1' : null, 'only app checkouts keep the app marker');
      await page.locator('[name=planAgree]').check();
      await page.getByRole('button', { name: 'Continue to deposit', exact: true }).click();
      await page.waitForFunction(() => !!window.finishNativeCheckout);
      assert.equal(submitted.nativeApp, native ? true : undefined); assert.match(authorization, /^Bearer /);
      await page.evaluate(() => window.finishNativeCheckout());
      await page.waitForURL(native ? '**/tickets/checkout-return?plan=*' : '**/app/tickets?plan=*');
      if (native) assert.equal(await page.locator('#native-checkout-return').getAttribute('href'), `events.pluto.app.staging://tickets?plan=${planId}`);
      await context.close();
    }
    const response = await browser.newPage();
    for (const query of ['order=invalid', `order=${'a'.repeat(64)}&order=${'b'.repeat(64)}`, '']) {
      assert.equal((await response.request.get(`${base}/tickets/checkout-return?${query}`)).status(), 400);
    }
    console.log('Native paid, free, RSVP, approval, settled cancellation, payment plan sign-in and web checkout return checks passed.');
  } finally {
    await browser?.close();
    for (const event of events) {
      await db.recursiveDelete(db.collection('ticketingEvents').doc(event.eventId));
      await db.collection('publishedEvents').doc(event.eventId).delete();
      await db.collection('eventSlugs').doc(event.slug).delete();
    }
    await db.collection('adminUsers').doc(uid).delete();
    await db.collection('userProfiles').doc(planBuyer.uid).delete(); await auth.deleteUser(planBuyer.uid).catch(() => {});
  }
})().catch(error => { console.error(error); process.exit(1); });
