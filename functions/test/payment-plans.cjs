const test = require('node:test');
const assert = require('node:assert/strict');
const { randomUUID } = require('node:crypto');
const { harness } = require('./ticketing-harness.cjs');

const day = 86400000;
function planEvent(h, plan = {}) {
  return h.event(d => {
    const startAt = new Date(Date.now() + 150 * day).toISOString(), endAt = new Date(Date.now() + 152 * day).toISOString();
    Object.assign(d, { startAt, endAt, admissionStartsAt: startAt });
    d.offers.forEach(o => { o.validFrom = startAt; o.validUntil = endAt; o.salesEnd = endAt; });
    d.paymentPlan = { enabled: true, depositAmount: 5000, feeAmount: 1000, maxTickets: 4, capacityPercent: 30, cadences: ['monthly', 'biweekly'], ...plan };
  });
}

function stripeExtras(h) {
  const customers = [], created = [];
  let decline = null;
  const createSession = h.fake.checkout.sessions.create;
  h.fake.checkout.sessions.create = async (p, opts = { idempotencyKey: randomUUID() }) => {
    if (p.mode === 'setup') { const s = { id: `cs_setup_${randomUUID()}`, mode: 'setup', metadata: p.metadata, client_reference_id: p.client_reference_id, livemode: false, status: 'open', url: 'https://checkout.stripe.test/setup' }; h.sessions.set(s.id, s); return s; }
    const s = await createSession(p, opts); s.mode = 'payment'; s.url = 'https://checkout.stripe.test/pay'; return s;
  };
  h.fake.customers = { create: async p => { const c = { id: `cus_${customers.length}`, ...p }; customers.push(c); return c; } };
  h.fake.paymentIntents.create = async (p, opts) => {
    const existing = created.find(i => i.key === opts.idempotencyKey);
    if (existing) { if (existing.error) throw existing.error; return existing.intent; }
    if (decline) {
      const id = `pi_failed_${created.length}`, error = Object.assign(new Error(decline), { type: 'StripeCardError', payment_intent: { id } });
      created.push({ key: opts.idempotencyKey, error }); throw error;
    }
    const intent = { id: `pi_inst_${created.length}`, status: 'succeeded', amount: p.amount, amount_received: p.amount, currency: 'usd', metadata: p.metadata, livemode: false };
    created.push({ key: opts.idempotencyKey, intent, params: p }); h.intents.set(intent.id, intent); return intent;
  };
  h.fake.paymentIntents.search = async () => ({ data: [] });
  return { customers, created, decline: value => { decline = value; } };
}

async function payDeposit(h, planId, card = { brand: 'visa', last4: '4242' }) {
  const plan = (await h.service.plan(planId).get()).data(), s = h.sessions.get(plan.sessionId);
  const charge = { id: `ch_${planId}`, billing_details: { address: { country: 'US', state: 'NC', postal_code: '28801', line1: '1 Main St', city: 'Asheville' } } };
  const intent = { id: `pi_dep_${planId.slice(0, 8)}`, status: 'succeeded', amount_received: s.amount_total, currency: 'usd', metadata: s.metadata, latest_charge: charge, payment_method: { id: 'pm_card', card } };
  h.intents.set(intent.id, intent); s.status = 'complete'; s.payment_status = 'paid'; s.payment_intent = intent;
  await h.service.verifyPlanSession(planId);
  return intent;
}
const pools = async (h, eid) => Object.fromEntries((await h.service.event(eid).collection('pools').get()).docs.map(d => [d.id, d.data()]));
const buyer = h => ({ uid: `${h.prefix}_buyer`, email: `${h.prefix}@example.test`, email_verified: true, name: 'Plan Buyer' });
async function makeDue(h, planId) {
  const ref = h.service.plan(planId), plan = (await ref.get()).data(), next = plan.schedule.findIndex(e => e.paid < e.amount);
  plan.schedule[next].dueAt = Date.now() - 1000;
  await ref.update({ schedule: plan.schedule, nextChargeAt: Date.now() - 1000 });
}
async function cleanupPlans(h, uid) {
  for (const name of ['ticketingPlans', 'ticketingCredits']) for (const doc of (await h.db.collection(name).where('ownerUid', '==', uid).get()).docs) await doc.ref.delete();
  for (const doc of (await h.db.collection('ticketingOrders').where('ownerUid', '==', uid).get()).docs) {
    for (const t of (await h.db.collection('ticketingTickets').where('orderId', '==', doc.id).get()).docs) await t.ref.delete();
    await doc.ref.delete();
  }
}

test('a payment plan holds tickets, charges on schedule and issues tickets only at payoff', async () => {
  const h = harness(), stripe = stripeExtras(h), actor = buyer(h);
  try {
    const eid = await planEvent(h);
    const quote = await h.service.quote({ eventId: eid, items: [{ offerId: 'weekend', quantity: 2 }] }, actor);
    const monthly = quote.plans.find(p => p.cadence === 'monthly');
    assert.equal(monthly.available, true); assert.equal(monthly.dueToday, 6000); assert.equal(monthly.deposit, 5000);
    assert.equal(monthly.installments.reduce((n, e) => n + e.amount, 0), 15000, 'deposit + installments equal the ticket total');
    assert.ok(monthly.installments.length >= 3 && monthly.installments.every(e => e.dueAt < Date.now() + 120 * day + 1000));
    await assert.rejects(h.service.planCheckout({ eventId: eid, accessKey: h.newKey(), name: 'Plan Buyer', cadence: 'monthly', items: [{ offerId: 'weekend', quantity: 2 }] }, actor), /accept the payment plan terms/);
    await assert.rejects(h.service.planCheckout({ eventId: eid, accessKey: h.newKey(), name: 'Plan Buyer', cadence: 'monthly', agreed: true, items: [{ offerId: 'weekend', quantity: 5 }] }, actor), /limited to 4 tickets/);
    await assert.rejects(h.service.planCheckout({ eventId: eid, accessKey: h.newKey(), name: 'x', cadence: 'monthly', agreed: true, items: [{ offerId: 'weekend', quantity: 1 }] }, null), /Sign in/);

    const started = await h.service.planCheckout({ eventId: eid, accessKey: h.newKey(), name: 'Plan Buyer', cadence: 'monthly', agreed: true, items: [{ offerId: 'weekend', quantity: 2 }] }, actor);
    assert.equal(started.status, 'open'); assert.equal(started.dueToday, 6000); assert.ok(started.clientSecret);
    const session = [...h.sessions.values()].find(s => s.metadata?.pluto_plan_id === started.planId);
    assert.equal(session.amount_total, 6000);
    assert.equal((await pools(h, eid)).friday.held, 2); assert.equal((await pools(h, eid)).friday.planned, 2);

    await payDeposit(h, started.planId);
    let plan = (await h.service.plan(started.planId).get()).data();
    assert.equal(plan.status, 'active'); assert.equal(plan.paidAmount, 5000); assert.equal(plan.feePaid, 1000); assert.equal(plan.paymentMethodId, 'pm_card');
    assert.equal((await h.db.collection('ticketingTickets').where('ownerUid', '==', actor.uid).get()).size, 0, 'no ticket or QR exists before payoff');
    const started2 = await h.service.planView(started.planId, actor);
    assert.equal(started2.outstanding, 15000); assert.equal(started2.card.last4, '4242');
    await assert.rejects(h.service.planView(started.planId, { ...actor, uid: 'someone-else' }), /not found/);
    let staffView = await h.service.staffPlans(eid, h.staff);
    assert.equal(staffView.summary.refundable, 5000, 'cash to keep liquid: card money toward tickets on open plans');
    assert.equal(staffView.summary.feesKept, 1000); assert.equal(staffView.summary.refundsPending, 0);
    assert.equal(staffView.plans[0].refundOnCancel, 5000);

    for (let n = 0; n < plan.schedule.length; n++) {
      await makeDue(h, started.planId);
      assert.equal(await h.service.chargeDue(started.planId), 'paid');
    }
    assert.match(stripe.created[0].params.statement_descriptor_suffix, /^PLAN 1\//);
    assert.equal(stripe.created[0].params.off_session, true);
    plan = (await h.service.plan(started.planId).get()).data();
    assert.equal(plan.status, 'paid'); assert.ok(plan.orderId);
    const order = (await h.service.order(plan.orderId).get()).data();
    assert.equal(order.method, 'plan'); assert.equal(order.status, 'paid'); assert.equal(order.total, 20000); assert.equal(order.planFee, 1000);
    const tickets = await h.db.collection('ticketingTickets').where('orderId', '==', plan.orderId).get();
    assert.equal(tickets.size, 2); assert.ok(tickets.docs.every(t => t.data().status === 'valid' && t.data().ownerUid === actor.uid));
    const after = await pools(h, eid);
    assert.equal(after.friday.held, 0); assert.equal(after.friday.sold, 2); assert.equal(after.friday.planned, 0);
    const emails = (await h.db.collection('ticketingEmailJobs').where('planId', '==', started.planId).get()).docs.map(d => d.data().type);
    assert.ok(emails.includes('plan-started') && emails.includes('plan-payment'));

    // Staff refund of one plan ticket goes back to the newest card payments.
    const refund = await h.service.refund(plan.orderId, [tickets.docs[0].id], h.newKey(), h.staff);
    assert.equal(refund.status, 'succeeded');
    const refunded = [...h.refunds.values()].filter(r => r.metadata?.pluto_plan_id === started.planId);
    assert.equal(refunded.reduce((n, r) => n + r.amount, 0), 10000);
  } finally { await cleanupPlans(h, actor.uid); await h.cleanup(); }
});

test('a failed installment retries, then cancels with a card refund of ticket payments (fee kept); credit still applies at checkout', async () => {
  const h = harness(), stripe = stripeExtras(h), actor = buyer(h);
  try {
    const eid = await planEvent(h);
    const started = await h.service.planCheckout({ eventId: eid, accessKey: h.newKey(), name: 'Plan Buyer', cadence: 'biweekly', agreed: true, items: [{ offerId: 'weekend', quantity: 1 }] }, actor);
    await payDeposit(h, started.planId);
    stripe.decline('Your card was declined.');
    await makeDue(h, started.planId);
    assert.equal(await h.service.chargeDue(started.planId), 'failed');
    let plan = (await h.service.plan(started.planId).get()).data();
    assert.equal(plan.status, 'past-due'); assert.equal(plan.failures, 1);
    assert.ok(Math.abs(plan.nextChargeAt - (plan.failedAt + 3 * day)) < 1000, 'first retry after 3 days');
    assert.ok(Math.abs(plan.graceEndsAt - (plan.failedAt + 10 * day)) < 1000, '10-day grace period');
    const view = await h.service.planView(started.planId, actor);
    assert.equal(view.status, 'past-due'); assert.equal(view.lastFailure, 'Your card was declined.');
    // The tickets stay held during grace.
    assert.equal((await pools(h, eid)).friday.held, 1);

    // Retries on day 3, 7 and 10, then the plan is cancelled at the end of grace.
    for (const offset of [3, 7, 10]) {
      await h.service.plan(started.planId).update({ nextChargeAt: Date.now() - 1000 });
      assert.equal(await h.service.chargeDue(started.planId), 'failed', `retry on day ${offset}`);
    }
    plan = (await h.service.plan(started.planId).get()).data();
    assert.equal(plan.nextChargeAt, null); assert.equal(plan.failures, 4);
    const types = (await h.db.collection('ticketingEmailJobs').where('planId', '==', started.planId).get()).docs.map(d => d.data().type);
    assert.ok(types.includes('plan-failed') && types.includes('plan-final-notice'));
    await h.service.plan(started.planId).update({ graceEndsAt: Date.now() - 1000 });
    await h.service.planMaintenance();
    plan = (await h.service.plan(started.planId).get()).data();
    assert.equal(plan.status, 'cancelled');
    const p = await pools(h, eid);
    assert.equal(p.friday.held, 0); assert.equal(p.friday.planned, 0, 'tickets go back on sale');
    const refunds = [...h.refunds.values()].filter(r => r.metadata?.pluto_plan_id === started.planId);
    assert.deepEqual(refunds.map(r => r.amount), [5000], 'the deposit (not the plan fee) is refunded to the card');
    assert.equal(plan.refundPending, false); assert.equal(plan.refundDue, 5000);
    assert.equal(plan.payments[0].refunded, 5000);
    assert.equal((await h.service.credits(actor)).available, 0, 'no credit is issued for card payments');
    const cancelEmail = (await h.db.collection('ticketingEmailJobs').where('planId', '==', started.planId).get()).docs.map(d => d.data()).find(j => j.type === 'plan-cancelled');
    assert.match(cancelEmail.emailPayload.text, /refunding the \$50\.00/); assert.match(cancelEmail.emailPayload.text, /Plan fee kept: \$10\.00/);
    // Repeating the refund step never refunds twice.
    await h.service.plan(started.planId).update({ refundPending: true });
    await h.service.refundCancelledPlan(started.planId);
    assert.equal([...h.refunds.values()].filter(r => r.metadata?.pluto_plan_id === started.planId).length, 1);

    // Ticket credit (e.g. staff-issued) still applies automatically: a 1-ticket order ($100) with $50 credit charges $50 today.
    await h.db.collection('ticketingCredits').doc(`goodwill_${h.prefix}`).set({ ownerUid: actor.uid, email: actor.email, name: 'Plan Buyer', amount: 5000, remaining: 5000, held: 0,
      expiresAt: Date.now() + 300 * day, createdAt: Date.now(), livemode: false, uses: [] });

    // Credit is applied automatically: a 1-ticket order ($100) with $50 credit charges $50 today.
    const quote = await h.service.quote({ eventId: eid, items: [{ offerId: 'weekend', quantity: 1 }] }, actor);
    assert.equal(quote.full.creditApplied, 5000); assert.equal(quote.full.dueToday, 5000);
    const purchase = await h.service.planCheckout({ eventId: eid, accessKey: h.newKey(), name: 'Plan Buyer', items: [{ offerId: 'friday', quantity: 1 }] }, actor);
    assert.equal(purchase.creditApplied, 5000); assert.equal(purchase.dueToday, 1000);
    assert.equal((await h.service.credits(actor)).available, 0, 'credit is held during checkout');
    await payDeposit(h, purchase.planId);
    const done = (await h.service.plan(purchase.planId).get()).data();
    assert.equal(done.status, 'paid');
    const order = (await h.service.order(done.orderId).get()).data();
    assert.equal(order.total, 6000); assert.equal(order.creditApplied, 5000);
    assert.equal((await h.service.credits(actor)).available, 0);
    const remaining = (await h.db.collection('ticketingCredits').where('ownerUid', '==', actor.uid).get()).docs[0].data();
    assert.equal(remaining.remaining, 0); assert.equal(remaining.held, 0);
  } finally { await cleanupPlans(h, actor.uid); await h.cleanup(); }
});

test('extra time from staff, or a resume, is not undone by the next failed retry', async () => {
  const h = harness(), stripe = stripeExtras(h), actor = buyer(h);
  try {
    const eid = await planEvent(h);
    const started = await h.service.planCheckout({ eventId: eid, accessKey: h.newKey(), name: 'Plan Buyer', cadence: 'biweekly', agreed: true, items: [{ offerId: 'weekend', quantity: 1 }] }, actor);
    await payDeposit(h, started.planId);
    stripe.decline('Your card was declined.');
    await makeDue(h, started.planId);
    assert.equal(await h.service.chargeDue(started.planId), 'failed');
    // Grace started 12 days ago and staff gave 7 more days.
    await h.service.plan(started.planId).update({ failedAt: Date.now() - 12 * day, graceEndsAt: Date.now() - 2 * day + 60000 });
    await h.service.staffExtendPlan(started.planId, 7, h.staff);
    let plan = (await h.service.plan(started.planId).get()).data();
    const extended = plan.graceEndsAt;
    assert.ok(extended > Date.now() + 4 * day);
    await h.service.plan(started.planId).update({ nextChargeAt: Date.now() - 1000 });
    assert.equal(await h.service.chargeDue(started.planId), 'failed');
    plan = (await h.service.plan(started.planId).get()).data();
    assert.equal(plan.graceEndsAt, extended, 'the extended deadline stands');
    assert.ok(plan.nextChargeAt === null || plan.nextChargeAt > Date.now(), 'no immediate re-charge from a retry date in the past');
    await h.service.planMaintenance();
    assert.equal((await h.service.plan(started.planId).get()).data().status, 'past-due', 'not cancelled before the new deadline');
  } finally { await cleanupPlans(h, actor.uid); await h.cleanup(); }
});

test('credit that covers the whole order issues tickets with no card payment; a buyer cancel refunds the card and restores credit', async () => {
  const h = harness(); stripeExtras(h); const actor = buyer(h);
  try {
    const eid = await planEvent(h);
    await h.db.collection('ticketingCredits').doc(`test_${h.prefix}`).set({ ownerUid: actor.uid, email: actor.email, name: 'Plan Buyer', amount: 20000, remaining: 20000, held: 0,
      expiresAt: Date.now() + 30 * day, createdAt: Date.now(), livemode: false, uses: [] });
    const result = await h.service.planCheckout({ eventId: eid, accessKey: h.newKey(), name: 'Plan Buyer', items: [{ offerId: 'friday', quantity: 1 }] }, actor);
    assert.equal(result.status, 'paid'); assert.equal(result.dueToday, 0);
    assert.equal((await h.service.credits(actor)).available, 14000);
    assert.equal((await h.db.collection('ticketingTickets').where('ownerUid', '==', actor.uid).get()).size, 1);

    // A plan using credit for part of the deposit, then cancelled by the buyer: card payments are refunded, the credit used comes back.
    const started = await h.service.planCheckout({ eventId: eid, accessKey: h.newKey(), name: 'Plan Buyer', cadence: 'monthly', agreed: true, items: [{ offerId: 'weekend', quantity: 2 }] }, actor);
    assert.equal(started.creditApplied, 14000);
    await payDeposit(h, started.planId);
    // The event page closing its reservation after the deposit went through must not cancel the plan.
    const closedPage = await h.service.cancelByBuyer(started.planId, actor, true);
    assert.equal(closedPage.status, 'active');
    assert.equal((await h.db.collection('ticketingPlans').doc(started.planId).get()).data().status, 'active');
    const cancelled = await h.service.cancelByBuyer(started.planId, actor);
    assert.equal(cancelled.status, 'cancelled'); assert.equal(cancelled.credit, 14000); assert.equal(cancelled.refund, 5000);
    assert.deepEqual([...h.refunds.values()].filter(r => r.metadata?.pluto_plan_id === started.planId).map(r => r.amount), [5000]);
    assert.equal((await h.service.credits(actor)).available, 14000);
    // Expired credit is ignored.
    await h.db.collection('ticketingCredits').doc(`test_${h.prefix}`).update({ expiresAt: Date.now() - 1 });
    assert.equal((await h.service.credits(actor)).available, 14000);
  } finally { await cleanupPlans(h, actor.uid); await h.cleanup(); }
});

test('an unpaid plan checkout releases inventory and held credit when it expires', async () => {
  const h = harness(); stripeExtras(h); const actor = buyer(h);
  try {
    const eid = await planEvent(h);
    const started = await h.service.planCheckout({ eventId: eid, accessKey: h.newKey(), name: 'Plan Buyer', cadence: 'monthly', agreed: true, items: [{ offerId: 'weekend', quantity: 1 }] }, actor);
    await assert.rejects(h.service.planCheckout({ eventId: eid, accessKey: h.newKey(), name: 'Plan Buyer', cadence: 'monthly', agreed: true, items: [{ offerId: 'weekend', quantity: 1 }] }, actor), /unpaid checkout/);
    await h.service.plan(started.planId).update({ expiresAt: Date.now() - 1 });
    await h.service.planMaintenance();
    assert.equal((await h.service.plan(started.planId).get()).data().status, 'expired');
    const p = await pools(h, eid);
    assert.equal(p.friday.held, 0); assert.equal(p.friday.planned, 0);
  } finally { await cleanupPlans(h, actor.uid); await h.cleanup(); }
});

test('plan capacity share and sign-up deadline are enforced', async () => {
  const h = harness(); stripeExtras(h); const actor = buyer(h);
  try {
    const eid = await planEvent(h, { capacityPercent: 2 });
    await assert.rejects(h.service.planCheckout({ eventId: eid, accessKey: h.newKey(), name: 'Plan Buyer', cadence: 'monthly', agreed: true, items: [{ offerId: 'weekend', quantity: 2 }] }, actor), /Payment plan spots/);
    const closed = await planEvent(h, { signupEndsAt: new Date(Date.now() - day).toISOString(), finalDueAt: new Date(Date.now() + 10 * day).toISOString() });
    const quote = await h.service.quote({ eventId: closed, items: [{ offerId: 'weekend', quantity: 1 }] }, actor);
    assert.ok(quote.plans.every(p => !p.available && /closed/.test(p.reason)));
  } finally { await cleanupPlans(h, actor.uid); await h.cleanup(); }
});

test('plans store proof of agreement, pause and resume, and stop charging when the event is cancelled', async () => {
  const h = harness(), stripe = stripeExtras(h), actor = buyer(h);
  try {
    const eid = await planEvent(h);
    const started = await h.service.planCheckout({ eventId: eid, accessKey: h.newKey(), name: 'Plan Buyer', cadence: 'monthly', agreed: true, items: [{ offerId: 'weekend', quantity: 1 }] },
      actor, { ip: '203.0.113.9', forwardedFor: '198.51.100.7, 203.0.113.9', userAgent: 'TestBrowser/1.0' });
    let plan = (await h.service.plan(started.planId).get()).data();
    assert.equal(plan.consent.ip, '203.0.113.9'); assert.equal(plan.consent.forwardedFor, '198.51.100.7, 203.0.113.9'); assert.equal(plan.consent.userAgent, 'TestBrowser/1.0');
    assert.equal(plan.consent.termsVersion, '2026-12-22'); assert.equal(plan.consent.platform, 'web');
    assert.deepEqual(plan.consent.scheduleShown, plan.schedule.map(e => ({ dueAt: e.dueAt, amount: e.amount })), 'the exact schedule shown is kept');
    assert.ok(Math.abs(plan.consent.agreedAt - Date.now()) < 60000);
    await payDeposit(h, started.planId);

    // Pause: nothing is charged and dates move later on resume.
    await makeDue(h, started.planId);
    const paused = await h.service.staffPausePlan(started.planId, 'Buyer asked for a hardship pause', h.staff);
    assert.equal(paused.paused, true);
    plan = (await h.service.plan(started.planId).get()).data();
    assert.equal(plan.nextChargeAt, null); assert.equal(plan.remindAt, null);
    assert.equal(await h.service.chargeDue(started.planId), 'skipped');
    await assert.rejects(h.service.staffPausePlan(started.planId, 'again', h.staff), /already paused/);
    const before = plan.schedule.find(e => e.paid < e.amount).dueAt;
    await h.service.plan(started.planId).update({ pausedAt: Date.now() - 5 * day });
    const resumed = await h.service.staffResumePlan(started.planId, h.staff);
    assert.equal(resumed.paused, false); assert.equal(resumed.status, 'active');
    plan = (await h.service.plan(started.planId).get()).data();
    const after = plan.schedule.find(e => e.paid < e.amount).dueAt;
    assert.ok(after - before >= 5 * day - 60000, 'unpaid dates shift by the length of the pause');
    assert.equal(plan.nextChargeAt, after);
    const audit = (await h.service.event(eid).collection('audit').get()).docs.map(d => d.data().action);
    assert.ok(audit.includes('plan-paused') && audit.includes('plan-resumed'));

    // A cancelled event never charges again; staff can then refund every plan in full.
    await assert.rejects(h.service.refundPlansForCancelledEvent(eid, h.staff), /Mark the event cancelled/);
    await h.service.event(eid).update({ status: 'cancelled' });
    await makeDue(h, started.planId);
    const charges = stripe.created.length;
    await h.service.planMaintenance();
    assert.equal(stripe.created.length, charges, 'no charge after the event is cancelled');
    plan = (await h.service.plan(started.planId).get()).data();
    assert.ok(plan.pausedAt); assert.equal(plan.pausedBy, 'system');
    const result = await h.service.refundPlansForCancelledEvent(eid, h.staff);
    assert.equal(result.refunded, 1);
    plan = (await h.service.plan(started.planId).get()).data();
    assert.equal(plan.status, 'refunded');
  } finally { await cleanupPlans(h, actor.uid); await h.cleanup(); }
});

test('card expiry warnings, credit reminders, dispute evidence, credit admin, plan push alerts and plan revenue', async () => {
  const h = harness(), stripe = stripeExtras(h), actor = buyer(h);
  const { pushForEmailJob } = require('../lib/ticketing/plan-push');
  const { getAuth } = require('firebase-admin/auth');
  const disputes = new Map(), pushed = [];
  h.fake.disputes = {
    retrieve: async id => disputes.get(id),
    update: async (id, params) => { const d = disputes.get(id); if (params.evidence) d.evidence = params.evidence; if (params.submit) d.evidence_details.submission_count = 1; d.submitted = params.submit; return d; },
  };
  const send = async (tokens, message) => { pushed.push({ tokens, message }); return { sent: tokens.length, invalid: [] }; };
  try {
    await getAuth().createUser({ uid: actor.uid, email: actor.email, emailVerified: true, displayName: 'Plan Buyer' }).catch(() => null);
    const eid = await planEvent(h);
    const started = await h.service.planCheckout({ eventId: eid, accessKey: h.newKey(), name: 'Plan Buyer', cadence: 'monthly', agreed: true, items: [{ offerId: 'weekend', quantity: 2 }] }, actor, { ip: '203.0.113.9', userAgent: 'TestBrowser/1.0' });
    // The card expires next month, before the last payment.
    const soon = new Date(Date.now() + 40 * day);
    await payDeposit(h, started.planId, { brand: 'visa', last4: '4242', exp_month: soon.getUTCMonth() + 1, exp_year: soon.getUTCFullYear() });
    let plan = (await h.service.plan(started.planId).get()).data();
    assert.equal(plan.card.expMonth, soon.getUTCMonth() + 1); assert.ok(plan.cardCheckAt > Date.now());
    await h.service.plan(started.planId).update({ cardCheckAt: Date.now() - 1000 });
    await h.service.planMaintenance();
    plan = (await h.service.plan(started.planId).get()).data();
    assert.equal(plan.cardCheckAt, null); assert.equal(plan.cardWarnedFor, 'pm_card');
    const jobs = async type => (await h.db.collection('ticketingEmailJobs').where('planId', '==', started.planId).where('type', '==', type).get()).docs.map(d => d.data());
    const [cardJob] = await jobs('plan-card-expiring');
    assert.ok(cardJob, 'card expiry email queued');

    // Push alerts reach every device on the account, iOS and Android alike.
    await h.db.collection('pushTokens').doc(`${h.prefix}_ios`).set({ uid: actor.uid, token: `${h.prefix}-ios-token`, platform: 'ios' });
    await h.db.collection('pushTokens').doc(`${h.prefix}_android`).set({ uid: actor.uid, token: `${h.prefix}-android-token`, platform: 'android' });
    assert.equal(await pushForEmailJob(h.db, cardJob, send), 2);
    assert.deepEqual(pushed[0].tokens.sort(), [`${h.prefix}-android-token`, `${h.prefix}-ios-token`]);
    assert.equal(pushed[0].message.route, '/tickets');
    assert.equal(await pushForEmailJob(h.db, { type: 'plan-started', planId: started.planId }, send), 0, 'no push for sign-up confirmations');

    // Plan money shows up in the event's performance numbers.
    const performance = await h.service.staffPerformance(eid, h.staff);
    assert.equal(performance.plans.open, 1); assert.equal(performance.plans.collected, 5000); assert.equal(performance.plans.fees, 1000); assert.equal(performance.plans.scheduled, 15000);

    // A dispute gets evidence staged at once and submitted two days before the deadline.
    const dispute = { id: `dp_${h.prefix}`, status: 'needs_response', payment_intent: plan.payments[0].id, evidence_details: { due_by: Math.floor((Date.now() + 10 * day) / 1000), submission_count: 0 } };
    disputes.set(dispute.id, dispute);
    await h.service.planDispute(started.planId, dispute);
    assert.match(dispute.evidence.uncategorized_text, /ticked the box/); assert.equal(dispute.evidence.customer_purchase_ip, '203.0.113.9');
    assert.equal(dispute.submitted, false);
    plan = (await h.service.plan(started.planId).get()).data();
    assert.ok(Math.abs(plan.disputeSubmitAt - (Date.now() + 8 * day)) < 60000);
    await h.service.plan(started.planId).update({ disputeSubmitAt: Date.now() - 1000 });
    await h.service.planMaintenance();
    assert.equal(dispute.submitted, true);
    assert.equal((await h.service.plan(started.planId).get()).data().disputeSubmitAt, null);

    // Admin credit tools, then the 30- and 7-day expiry reminders.
    await assert.rejects(h.service.staffCredits(actor.email, actor.uid), /Administrator/);
    const issued = await h.service.staffIssueCredit({ email: actor.email, amount: 2500, months: 1, note: 'Sorry about the rain', requestKey: h.newKey() }, h.staff);
    assert.equal(issued.available, 2500);
    const creditId = issued.credits[0].id;
    let credit = (await h.db.collection('ticketingCredits').doc(creditId).get()).data();
    assert.equal(credit.issuedBy, h.staff); assert.ok(credit.remindAt < credit.expiresAt);
    const extended = await h.service.staffExtendCredit(creditId, 30, h.staff);
    assert.ok(extended.credits[0].expiresAt - credit.expiresAt >= 30 * day - 1000);
    await h.db.collection('ticketingCredits').doc(creditId).update({ remindAt: Date.now() - 1000, expiresAt: Date.now() + 25 * day });
    await h.service.planMaintenance();
    credit = (await h.db.collection('ticketingCredits').doc(creditId).get()).data();
    assert.ok(Math.abs(credit.remindAt - (credit.expiresAt - 7 * day)) < 1000, 'next reminder 7 days out');
    const creditJobs = (await h.db.collection('ticketingEmailJobs').where('creditId', '==', creditId).get()).docs.map(d => d.data());
    assert.equal(creditJobs.length, 1); assert.equal(creditJobs[0].type, 'credit-expiring');
    assert.equal(await pushForEmailJob(h.db, creditJobs[0], send), 2);
    assert.match(pushed.at(-1).message.body, /\$25\.00/);
    for (const doc of (await h.db.collection('ticketingCreditAudit').where('ownerUid', '==', actor.uid).get()).docs) await doc.ref.delete();
  } finally {
    for (const doc of (await h.db.collection('pushTokens').where('uid', '==', actor.uid).get()).docs) await doc.ref.delete();
    await getAuth().deleteUser(actor.uid).catch(() => null);
    await cleanupPlans(h, actor.uid); await h.cleanup();
  }
});
