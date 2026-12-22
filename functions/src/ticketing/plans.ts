import Stripe from 'stripe';
import { randomUUID } from 'node:crypto';
import { getAuth, type DecodedIdToken } from 'firebase-admin/auth';
import { FieldValue, type Transaction } from 'firebase-admin/firestore';
import { warn as logWarning } from 'firebase-functions/logger';
import { Communications } from './communications';
import { isWalkInEvent } from './admission';
import { apiVersion, assertSigningConfigured, baseUrl, isLive } from './config';
import { cart, fail, hash, id, receipt, secret, text, type EventDraft, type Unit } from './domain';
import { checkoutHoldMs, saleClosed } from './checkout-policy';
import { plutoCheckoutBranding } from './checkout-branding';
import { renderTicketingEmail, type EmailKind } from './email';
import { deploymentConfig } from '../deployment-config';
import type { Order } from './orders';
import { WorkBudget } from './worker-batch';
import {
  allocateCredit, availableCredit, creditLifetimeMs, nextRetryAt, planCadences, planGraceDays, planQuote, planReminderDays, planWindow,
  type CreditRow, type PlanCadence, type PlanQuote,
} from './payment-plan';

const day = 86400000;
/** Bump when the payment plan terms on /terms#payment-plans change. Stored on every plan as proof of what the buyer agreed to. */
export const planTermsVersion = '2026-12-22';
export const planOpenStatuses = ['provisioning', 'open'];
export const planLiveStatuses = ['active', 'past-due'];
const terminal = ['paid', 'cancelled', 'refunded', 'expired'];
const closed = ['paying-off', ...terminal];

export interface PlanPayment { id: string; kind: 'deposit' | 'installment' | 'manual'; amount: number; toward: number; fee: number; at: number; refunded?: number }
/** What a cancellation refunds from one payment: the part paid toward tickets that is not refunded yet. */
export const refundablePart = (p: PlanPayment) => Math.max(0, p.amount - (p.fee || 0) - (p.refunded || 0));
export const cancelRefundAmount = (payments: PlanPayment[]) => payments.reduce((n, p) => n + refundablePart(p), 0);
export interface PlanEntry { dueAt: number; amount: number; paid: number }
export interface Plan {
  eventId: string; eventTitle: string; eventSlug: string; ownerUid: string; email: string; name: string; inputHash: string;
  kind: 'installments' | 'balance'; cadence: PlanCadence | null;
  units: Unit[]; consumption: Record<string, number>; promoCode: string; discount: number; total: number; tax: EventDraft['tax'];
  livemode: boolean; saleGeneration: number; revision: number; transferCutoff: string; startAt: string; timezone: string;
  creditApplied: number; creditAllocations: { creditId: string; amount: number }[]; creditSettled?: boolean;
  feeAmount: number; dueToday: number; schedule: PlanEntry[]; payments: PlanPayment[]; paidAmount: number; feePaid: number;
  status: string; providerState: string; sessionId?: string; clientSecret?: string | null; createdAt: number; expiresAt: number;
  planned: boolean; nativeApp?: boolean;
  customerId?: string; paymentMethodId?: string; card?: { brand: string; last4: string; expMonth?: number | null; expYear?: number | null } | null; cardCheckAt?: number | null; cardWarnedFor?: string; billingAddress?: Order['taxCustomerAddress'];
  nextChargeAt?: number | null; remindAt?: number | null; remindedFor?: number; failedAt?: number | null; graceEndsAt?: number | null; failures?: number;
  lastFailure?: string; chargeLeaseUntil?: number; pendingAttempt?: { key: string; at: number; index: number } | null;
  manualSessions?: { id: string; kind: 'due' | 'balance' | 'card'; until: number }[];
  pausedAt?: number | null; pausedBy?: string; pauseNote?: string; pausedGraceLeft?: number | null;
  consent?: { agreedAt: number; ip: string; forwardedFor: string; userAgent: string; termsVersion: string; termsUrl: string; platform: 'app' | 'web'; scheduleShown: { dueAt: number; amount: number }[]; dueToday: number; feeAmount: number; total: number };
  orderId?: string; creditId?: string; cancelledAt?: number; cancelReason?: string; reviewReason?: string; disputeId?: string; overpaid?: number;
}

/** End of the card's expiry month in UTC (cards work through the last day of that month). */
export const cardExpiresAt = (card: { expMonth?: number | null; expYear?: number | null } | null | undefined) =>
  card?.expMonth && card?.expYear ? Date.UTC(card.expYear, card.expMonth, 1) - 1 : null;
/** When to check whether a newly saved card will expire before the plan ends: 30 days before it expires, never sooner than tomorrow. */
const cardCheckAt = (card: { exp_month?: number | null; exp_year?: number | null } | null | undefined, now: number) => {
  const expires = cardExpiresAt(card ? { expMonth: card.exp_month, expYear: card.exp_year } : null);
  return expires === null ? null : Math.max(now + day, expires - 30 * day);
};
/** Credit expiry reminders go out 30 days and 7 days before it expires. */
export const creditRemindAt = (expiresAt: number, now: number) => {
  for (const lead of [30, 7]) if (expiresAt - lead * day > now) return expiresAt - lead * day;
  return null;
};
const brandName = (brand: string) => ({ amex: 'American Express', diners: 'Diners Club', jcb: 'JCB', unionpay: 'UnionPay', mastercard: 'Mastercard' } as Record<string, string>)[brand] || (brand ? brand[0].toUpperCase() + brand.slice(1) : 'Card');
const money = (cents: number) => new Intl.NumberFormat('en-US', { style: 'currency', currency: 'usd' }).format(cents / 100);
function dateLabel(at: number, timezone: string) {
  try { return new Intl.DateTimeFormat('en-US', { timeZone: timezone, month: 'short', day: 'numeric', year: 'numeric' }).format(new Date(at)); }
  catch { return new Date(at).toISOString().slice(0, 10); }
}
const balanceDue = (plan: Pick<Plan, 'total' | 'creditApplied'>) => plan.total - plan.creditApplied;
export const planOutstanding = (plan: Pick<Plan, 'total' | 'creditApplied' | 'paidAmount'>) => Math.max(0, balanceDue(plan) - plan.paidAmount);
function nextOpenEntry(plan: Pick<Plan, 'schedule'>) { return plan.schedule.findIndex(entry => entry.paid < entry.amount); }
/** The amount past due right now: every unpaid entry whose date has arrived. */
export function amountDueNow(plan: Pick<Plan, 'schedule'>, now = Date.now()) {
  return plan.schedule.filter(entry => entry.dueAt <= now).reduce((n, entry) => n + entry.amount - entry.paid, 0);
}
function allocate(schedule: PlanEntry[], amount: number) {
  let left = amount;
  const next = schedule.map(entry => ({ ...entry }));
  for (const entry of next) { const take = Math.min(left, entry.amount - entry.paid); entry.paid += take; left -= take; if (!left) break; }
  return { schedule: next, overpaid: left };
}

/**
 * Pluto payment plans and ticket credit. A plan holds inventory like a
 * checkout reservation, collects card payments over time, and only issues a
 * ticket order (method "plan") once the balance is paid in full. Until then
 * no ticket or QR credential exists. Cancelled plans become ticket credit.
 */
export class Plans extends Communications {
  plan(planId: string) { return this.db.collection('ticketingPlans').doc(id(planId)); }
  credit(creditId: string) { return this.db.collection('ticketingCredits').doc(id(creditId)); }

  private async ownedPlan(planId: string, actor: DecodedIdToken | null) {
    if (!actor) fail('Sign in to manage your payment plan.', 401);
    const plan = (await this.plan(planId).get()).data() as Plan | undefined;
    if (!plan || plan.ownerUid !== actor.uid) fail('Payment plan not found.', 404);
    return plan;
  }
  private planAccount(actor: DecodedIdToken | null) {
    if (!actor) fail('Sign in to use a payment plan or Pluto ticket credit.', 401, 'plan-sign-in');
    if (!actor.email || !actor.email_verified) fail('Verify your account email to use a payment plan or ticket credit.', 403, 'plan-verify-email');
    return actor;
  }

  // ---------- Credit wallet ----------
  private async creditRows(uid: string, tx?: Transaction) {
    const query = this.db.collection('ticketingCredits').where('ownerUid', '==', uid);
    const docs = (tx ? await tx.get(query) : await query.get()).docs;
    return docs.map(doc => ({ ref: doc.ref, data: doc.data(), row: { id: doc.id, remaining: doc.data().remaining || 0, held: doc.data().held || 0, expiresAt: doc.data().expiresAt || 0 } as CreditRow }))
      .filter(entry => entry.data.livemode === isLive());
  }
  async credits(actor: DecodedIdToken | null) {
    if (!actor) fail('Sign in to view your ticket credit.', 401);
    const rows = await this.creditRows(actor.uid), now = Date.now();
    const active = rows.filter(r => r.row.expiresAt > now && r.row.remaining > 0);
    return { available: availableCredit(rows.map(r => r.row), now),
      credits: active.sort((a, b) => a.row.expiresAt - b.row.expiresAt).map(r => ({ id: r.row.id, amount: r.data.amount, remaining: r.row.remaining, held: r.row.held,
        expiresAt: r.row.expiresAt, source: r.data.sourceLabel || 'Pluto ticket credit' })) };
  }
  protected issueCredit(tx: Transaction, creditId: string, input: { ownerUid: string; email: string; name: string; amount: number; sourceLabel: string; planId?: string; orderId?: string; eventId: string; lifetimeMs?: number; issuedBy?: string; note?: string }) {
    const now = Date.now(), expiresAt = now + (input.lifetimeMs ?? creditLifetimeMs);
    tx.create(this.credit(creditId), { ownerUid: input.ownerUid, email: input.email, name: input.name, amount: input.amount, remaining: input.amount, held: 0,
      expiresAt, remindAt: creditRemindAt(expiresAt, now), createdAt: now, ...(input.issuedBy ? { issuedBy: input.issuedBy, note: input.note || '' } : {}), sourceLabel: input.sourceLabel, planId: input.planId || '', orderId: input.orderId || '', eventId: input.eventId,
      livemode: isLive(), uses: [] });
  }

  // ---------- Quote and sign-up ----------
  private priced(draft: EventDraft, raw: any) {
    const priced = cart(draft, raw.items, raw.promoCode);
    if (priced.units.some(unit => unit.kind === 'upgrade')) fail('VIP upgrades are paid in full at checkout.', 409);
    if (priced.total <= 0) fail('Choose paid tickets to use a payment plan or ticket credit.', 409);
    return priced;
  }
  private cadence(raw: unknown): PlanCadence | null {
    if (raw === null || raw === undefined || raw === '' || raw === 'full') return null;
    if (!planCadences.includes(raw as PlanCadence)) fail('Choose a payment schedule.');
    return raw as PlanCadence;
  }
  async quote(raw: any, actor: DecodedIdToken | null) {
    const eventId = id(raw.eventId), event = (await this.event(eventId).get()).data();
    if (!event || event.status !== 'published') fail('Ticket sales are not open for this event.', 409);
    const draft = (event.liveDraft || event.draft) as EventDraft;
    if (draft.registrationMode !== 'tickets') fail('Payment plans are only available for ticketed events.', 409);
    const priced = this.priced(draft, raw);
    const credit = actor ? availableCredit((await this.creditRows(actor.uid)).map(r => r.row)) : 0;
    const useCredit = raw.useCredit !== false;
    const options = (draft.paymentPlan?.enabled ? draft.paymentPlan.cadences : []).map(cadence => {
      try { return { available: true, ...this.publicQuote(planQuote({ settings: draft.paymentPlan, startAt: draft.startAt, total: priced.total, ticketCount: priced.units.length, credit: useCredit ? credit : 0, cadence }), draft.timezone) }; }
      catch (error: any) { return { cadence, available: false, reason: error?.message || 'Unavailable' }; }
    });
    return { total: priced.total, discount: priced.discount, credit, signedIn: !!actor,
      full: this.publicQuote(planQuote({ startAt: draft.startAt, total: priced.total, ticketCount: priced.units.length, credit: useCredit ? credit : 0, cadence: null }), draft.timezone),
      plans: options, terms: this.planTerms(draft) };
  }
  private publicQuote(quote: PlanQuote, timezone: string) {
    return { ...quote, installments: quote.installments.map(entry => ({ ...entry, label: dateLabel(entry.dueAt, timezone) })) };
  }
  private planTerms(draft: EventDraft) {
    const settings = draft.paymentPlan;
    if (!settings?.enabled) return null;
    const window = planWindow(settings, draft.startAt);
    return { depositAmount: settings.depositAmount, feeAmount: settings.feeAmount, maxTickets: settings.maxTickets, graceDays: planGraceDays,
      signupEndsAt: window.signupEndsAt, finalDueAt: window.finalDueAt, signupEndsLabel: dateLabel(window.signupEndsAt, draft.timezone), finalDueLabel: dateLabel(window.finalDueAt, draft.timezone) };
  }

  /** Starts a credit purchase or a payment plan. Mirrors checkout(): idempotent on the client's access key. */
  async planCheckout(raw: any, rawActor: DecodedIdToken | null, context: { ip?: string; forwardedFor?: string; userAgent?: string } = {}) {
    const actor = this.planAccount(rawActor);
    const eventId = id(raw.eventId), planId = hash(receipt(raw.accessKey)), ref = this.plan(planId), cadence = this.cadence(raw.cadence);
    if (cadence && raw.agreed !== true) fail('Review and accept the payment plan terms to continue.', 400, 'plan-terms');
    const name = text(raw.name, 'name', 150, true), useCredit = raw.useCredit !== false;
    const requestHash = hash(JSON.stringify({ eventId, items: raw.items, promoCode: raw.promoCode || '', cadence, useCredit, uid: actor.uid, name }));
    assertSigningConfigured(this.signing()); this.stripe();
    await this.db.runTransaction(async tx => {
      await this.activeAccount(tx, actor);
      const existing = (await tx.get(ref)).data() as Plan | undefined;
      if (existing) { if (existing.inputHash !== requestHash) fail('This checkout attempt has different details. Start a new attempt.', 409); return; }
      const event = (await tx.get(this.event(eventId))).data();
      if (!event || event.status !== 'published') fail('Ticket sales are not open for this event.', 409);
      const draft = (event.liveDraft || event.draft) as EventDraft;
      if (draft.registrationMode !== 'tickets' || isWalkInEvent(draft.registrationMode)) fail('Payment plans and ticket credit are only available for ticketed events.', 409);
      if (Date.now() >= Date.parse(draft.endAt)) fail('This event has ended.', 409);
      if (isLive() && (!draft.tax.confirmed || draft.tax.mode === 'sandbox')) fail('Live sales need confirmed event taxes.', 503);
      const priced = this.priced(draft, raw);
      const open = await tx.get(this.db.collection('ticketingPlans').where('ownerUid', '==', actor.uid).where('status', 'in', planOpenStatuses).limit(1));
      if (!open.empty) fail('You already have an unpaid checkout. Finish or cancel it before starting another.', 409, 'checkout-already-open');
      const credits = useCredit ? await this.creditRows(actor.uid, tx) : [];
      const quote = planQuote({ settings: draft.paymentPlan, startAt: draft.startAt, total: priced.total, ticketCount: priced.units.length, credit: availableCredit(credits.map(c => c.row)), cadence });
      if (cadence && !draft.paymentPlan) fail('Payment plans are not offered for this event.', 409);
      if (!cadence && !quote.creditApplied) fail('You have no Pluto ticket credit to apply. Use regular checkout instead.', 409);
      const allocations = allocateCredit(credits.map(c => c.row), quote.creditApplied);
      const poolSnapshots = await Promise.all(Object.keys(priced.consumption).map(key => tx.get(this.event(eventId).collection('pools').doc(key))));
      const pools = Object.fromEntries(poolSnapshots.map(s => [s.id, s.data()]));
      for (const [key, count] of Object.entries(priced.consumption)) {
        const pool = pools[key];
        if (!pool || pool.sold + pool.held + count > pool.capacity) fail('There are not enough tickets remaining for this selection.', 409);
        if (cadence && (pool.planned || 0) + count > Math.floor(pool.capacity * (draft.paymentPlan?.capacityPercent ?? 0) / 100)) fail('Payment plan spots for these tickets are full. You can still pay in full.', 409, 'plan-capacity');
      }
      const promoRef = priced.promoCode ? this.event(eventId).collection('promos').doc(priced.promoCode) : null;
      const promotion = promoRef ? (await tx.get(promoRef)).data() : null;
      if (promoRef && (!promotion || promotion.held + promotion.used >= promotion.limit)) fail('This promotion has reached its redemption limit.', 409);
      for (const [key, count] of Object.entries(priced.consumption)) tx.update(this.event(eventId).collection('pools').doc(key), { held: pools[key]!.held + count, ...(cadence ? { planned: (pools[key]!.planned || 0) + count } : {}) });
      if (promoRef) tx.update(promoRef, { held: promotion!.held + 1 });
      for (const allocation of allocations) {
        const credit = credits.find(c => c.row.id === allocation.creditId)!;
        tx.update(credit.ref, { held: credit.row.held + allocation.amount });
      }
      const now = Date.now();
      tx.create(ref, { eventId, eventTitle: draft.title, eventSlug: draft.slug, ownerUid: actor.uid, email: actor.email!.toLowerCase(), name, inputHash: requestHash,
        kind: cadence ? 'installments' : 'balance', cadence, units: priced.units, consumption: priced.consumption, promoCode: priced.promoCode, discount: priced.discount, total: priced.total,
        tax: draft.tax, livemode: isLive(), saleGeneration: event.saleGeneration || 0, revision: event.publishedRevision, transferCutoff: draft.admissionStartsAt,
        startAt: draft.startAt, timezone: draft.timezone, creditApplied: quote.creditApplied, creditAllocations: allocations, feeAmount: quote.fee, dueToday: quote.dueToday,
        schedule: quote.installments.map(entry => ({ ...entry, paid: 0 })), payments: [], paidAmount: 0, feePaid: 0, planned: !!cadence,
        status: 'provisioning', providerState: quote.dueToday > 0 ? 'not-sent' : 'not-required', createdAt: now, expiresAt: now + checkoutHoldMs, apiVersion,
        ...(cadence ? { consent: { agreedAt: now, ip: String(context.ip || '').slice(0, 64), forwardedFor: String(context.forwardedFor || '').slice(0, 200), userAgent: String(context.userAgent || '').slice(0, 300), termsVersion: planTermsVersion,
          termsUrl: '/terms#payment-plans', platform: raw.nativeApp === true ? 'app' as const : 'web' as const, scheduleShown: quote.installments.map(entry => ({ dueAt: entry.dueAt, amount: entry.amount })),
          dueToday: quote.dueToday, feeAmount: quote.fee, total: priced.total } } : {}),
        ...(raw.nativeApp === true ? { nativeApp: true } : {}), manualSessions: [] } satisfies Partial<Plan> & Record<string, unknown>);
    });
    let plan = (await ref.get()).data() as Plan;
    if (plan.status === 'provisioning') {
      if (plan.dueToday === 0) await this.activate(planId, null);
      else await this.provisionPlan(planId, plan);
    }
    plan = (await ref.get()).data() as Plan;
    return { planId, status: plan.status, dueToday: plan.dueToday, creditApplied: plan.creditApplied, expiresAt: plan.expiresAt, orderId: plan.orderId || '',
      clientSecret: plan.status === 'open' ? plan.clientSecret : undefined, publishableKey: process.env.STRIPE_PUBLISHABLE_KEY || '', livemode: plan.livemode };
  }

  private returnUrl(planId: string, nativeApp = false) {
    return nativeApp ? `${baseUrl()}/tickets/checkout-return?plan=${planId}` : `${baseUrl()}/app/tickets?plan=${planId}`;
  }
  private async customer(planId: string, plan: Plan) {
    if (plan.customerId) return plan.customerId;
    const customer = await this.stripe().customers.create({ email: plan.email, name: plan.name, metadata: { pluto_plan_id: planId, pluto_uid: plan.ownerUid } }, { idempotencyKey: `pluto-plan-customer-${planId}` });
    await this.plan(planId).update({ customerId: customer.id });
    return customer.id;
  }
  async provisionPlan(planId: string, plan: Plan) {
    if (Date.now() - plan.createdAt > 23 * 3600000) { await this.releasePlan(planId, 'Payment setup could not be confirmed.'); return; }
    const customer = await this.customer(planId, plan);
    const label = plan.kind === 'installments' ? 'payment plan deposit' : 'balance after ticket credit';
    const deposit = plan.kind === 'installments' ? plan.dueToday - plan.feeAmount : plan.dueToday;
    const lineItems: Stripe.Checkout.SessionCreateParams.LineItem[] = [{ quantity: 1, price_data: { currency: 'usd', unit_amount: deposit, product_data: { name: `${plan.eventTitle} — ${label}` } } }];
    if (plan.kind === 'installments' && plan.feeAmount > 0) lineItems.push({ quantity: 1, price_data: { currency: 'usd', unit_amount: plan.feeAmount, product_data: { name: 'Payment plan fee (non-refundable)' } } });
    let session: Stripe.Checkout.Session;
    try {
      session = await this.stripe().checkout.sessions.create({
        mode: 'payment', ui_mode: 'embedded_page', customer, client_reference_id: planId, return_url: this.returnUrl(planId, plan.nativeApp),
        branding_settings: { ...plutoCheckoutBranding }, billing_address_collection: 'required', allowed_payment_method_types: ['card'],
        expires_at: Math.floor((plan.createdAt + 35 * 60000) / 1000), line_items: lineItems,
        metadata: { pluto_plan_id: planId, pluto_event_id: plan.eventId, pluto_plan_payment: 'deposit' },
        payment_intent_data: { metadata: { pluto_plan_id: planId, pluto_event_id: plan.eventId, pluto_plan_payment: 'deposit' },
          ...(plan.kind === 'installments' ? { setup_future_usage: 'off_session' as const } : {}), description: `${plan.eventTitle} ${label}` },
      }, { idempotencyKey: `pluto-plan-checkout-${planId}` });
    } catch (error: any) {
      if (['StripeInvalidRequestError', 'StripeAuthenticationError', 'StripePermissionError'].includes(error.type)) {
        await this.releasePlan(planId, 'Stripe rejected payment setup.');
        fail('Payments are unavailable right now. Your tickets were released; try again shortly.', 503);
      }
      throw error;
    }
    if (session.metadata?.pluto_plan_id !== planId || session.amount_total !== plan.dueToday || session.livemode !== plan.livemode) fail('Payment setup does not match this checkout.', 503);
    await this.db.runTransaction(async tx => {
      const latest = (await tx.get(this.plan(planId))).data() as Plan;
      if (latest.status === 'provisioning') tx.update(this.plan(planId), { status: 'open', providerState: 'created', sessionId: session.id, clientSecret: session.client_secret });
    });
  }

  /** Releases an unpaid sign-up: inventory, promotion and credit holds. */
  async releasePlan(planId: string, reason: string) {
    await this.db.runTransaction(async tx => {
      const ref = this.plan(planId), plan = (await tx.get(ref)).data() as Plan | undefined;
      if (!plan || !planOpenStatuses.includes(plan.status)) return;
      const reads = await this.inventoryReads(tx, plan);
      const credits = await Promise.all(plan.creditAllocations.map(a => tx.get(this.credit(a.creditId))));
      this.releasePlanInventory(tx, plan, reads);
      credits.forEach((snap, index) => { if (snap.exists) tx.update(snap.ref, { held: Math.max(0, (snap.data()!.held || 0) - plan.creditAllocations[index].amount) }); });
      tx.update(ref, { status: 'expired', clientSecret: null, expiredAt: Date.now(), reviewReason: reason });
    });
  }
  private async inventoryReads(tx: Transaction, plan: Plan) {
    const pools = await Promise.all(Object.keys(plan.consumption).map(key => tx.get(this.event(plan.eventId).collection('pools').doc(key))));
    const promoRef = plan.promoCode ? this.event(plan.eventId).collection('promos').doc(plan.promoCode) : null;
    return { pools, promoRef, promo: promoRef ? (await tx.get(promoRef)).data() : null };
  }
  private releasePlanInventory(tx: Transaction, plan: Plan, reads: Awaited<ReturnType<Plans['inventoryReads']>>) {
    for (const pool of reads.pools) {
      const data = pool.data() || { held: 0 }, count = plan.consumption[pool.id];
      tx.update(pool.ref, { held: Math.max(0, data.held - count), ...(plan.planned ? { planned: Math.max(0, (data.planned || 0) - count) } : {}) });
    }
    if (reads.promoRef && reads.promo) tx.update(reads.promoRef, { held: Math.max(0, reads.promo.held - 1) });
  }

  /** Confirms the first (embedded) payment or a buyer's hosted payment/card session. */
  async verifyPlanSession(planId: string, sessionId?: string) {
    const plan = (await this.plan(planId).get()).data() as Plan | undefined;
    if (!plan) fail('Payment plan not found.', 404);
    const sid = sessionId || plan.sessionId; if (!sid) return null;
    const session = await this.stripe().checkout.sessions.retrieve(sid, { expand: ['payment_intent.latest_charge', 'payment_intent.payment_method', 'setup_intent.payment_method'] });
    if (session.metadata?.pluto_plan_id !== planId || session.client_reference_id !== planId || session.livemode !== plan.livemode) fail('Payment does not match this plan.', 409);
    const purpose = session.metadata?.pluto_plan_payment || 'deposit';
    if (purpose === 'deposit') {
      if (session.payment_status === 'paid') {
        const intent = session.payment_intent as Stripe.PaymentIntent;
        if (session.amount_total !== plan.dueToday || !intent || typeof intent !== 'object') fail('Deposit does not match this plan.', 409);
        await this.activate(planId, intent);
      } else if (session.status === 'expired') await this.releasePlan(planId, 'Checkout expired.');
      return session;
    }
    if (session.mode === 'setup') {
      if (session.status === 'complete' && session.setup_intent && typeof session.setup_intent === 'object' && session.setup_intent.status === 'succeeded') {
        const method = session.setup_intent.payment_method as Stripe.PaymentMethod | null;
        if (method && typeof method === 'object') await this.saveCard(planId, method, true);
      }
      if (session.status !== 'open') await this.plan(planId).update({ manualSessions: FieldValue.arrayRemove(...(plan.manualSessions || []).filter(s => s.id === sid)) });
      return session;
    }
    if (session.payment_status === 'paid' && session.payment_intent && typeof session.payment_intent === 'object') {
      const method = session.payment_intent.payment_method as Stripe.PaymentMethod | null;
      await this.applyPayment(planId, session.payment_intent, 'manual');
      if (method && typeof method === 'object') await this.saveCard(planId, method, false);
    }
    if (session.status !== 'open') await this.plan(planId).update({ manualSessions: FieldValue.arrayRemove(...(plan.manualSessions || []).filter(s => s.id === sid)) });
    return session;
  }
  private async saveCard(planId: string, method: Stripe.PaymentMethod, retryNow: boolean) {
    await this.db.runTransaction(async tx => {
      const ref = this.plan(planId), plan = (await tx.get(ref)).data() as Plan;
      if (!plan || terminal.includes(plan.status)) return;
      tx.update(ref, { paymentMethodId: method.id, card: method.card ? { brand: method.card.brand, last4: method.card.last4, expMonth: method.card.exp_month ?? null, expYear: method.card.exp_year ?? null } : null, cardCheckAt: cardCheckAt(method.card, Date.now()),
        ...(retryNow && plan.status === 'past-due' ? { nextChargeAt: Date.now() } : {}) });
    });
  }

  /** Records the first payment: consumes held credit and starts the schedule, or pays off a credit purchase. */
  async activate(planId: string, intent: Stripe.PaymentIntent | null) {
    let payoff = false;
    await this.db.runTransaction(async tx => {
      const ref = this.plan(planId), plan = (await tx.get(ref)).data() as Plan;
      if (!plan) return;
      const credits = await Promise.all(plan.creditAllocations.map(a => tx.get(this.credit(a.creditId))));
      if (plan.status === 'expired' && intent) {
        // The payment won a race with expiry; the inventory is gone. Keep the money as credit.
        if (plan.payments.some(p => p.id === intent.id)) return;
        const creditId = `late_${planId}`;
        if (!(await tx.get(this.credit(creditId))).exists) this.issueCredit(tx, creditId, { ownerUid: plan.ownerUid, email: plan.email, name: plan.name, amount: intent.amount_received, sourceLabel: `${plan.eventTitle} checkout`, planId, eventId: plan.eventId });
        tx.update(ref, { payments: [...plan.payments, { id: intent.id, kind: 'deposit', amount: intent.amount_received, toward: 0, fee: 0, at: Date.now() }], creditId, reviewReason: 'Payment arrived after the reservation expired. Issued as ticket credit.' });
        return;
      }
      if (!planOpenStatuses.includes(plan.status)) return;
      if (intent && (intent.amount_received !== plan.dueToday || intent.currency !== 'usd' || intent.status !== 'succeeded')) fail('Deposit does not match this plan.', 409);
      credits.forEach((snap, index) => {
        const amount = plan.creditAllocations[index].amount, data = snap.data();
        if (!data || data.remaining < amount) fail('Ticket credit changed during checkout; staff review is required.', 409);
        tx.update(snap.ref, { remaining: data.remaining - amount, held: Math.max(0, data.held - amount), uses: [...(data.uses || []), { planId, amount, at: Date.now() }] });
      });
      const charge = intent && typeof intent.latest_charge === 'object' ? intent.latest_charge : null;
      const method = intent && typeof intent.payment_method === 'object' ? intent.payment_method : null;
      const fee = plan.kind === 'installments' ? plan.feeAmount : 0, toward = (intent?.amount_received || 0) - fee;
      const address = charge?.billing_details?.address;
      const done = plan.kind === 'balance';
      const nextDue = plan.schedule[0]?.dueAt ?? null;
      tx.update(ref, { status: done ? 'paying-off' : 'active', clientSecret: null, creditSettled: true, activatedAt: Date.now(),
        payments: intent ? [{ id: intent.id, kind: 'deposit', amount: intent.amount_received, toward, fee, at: Date.now() }] : [], paidAmount: toward, feePaid: fee,
        ...(method ? { paymentMethodId: method.id, card: method.card ? { brand: method.card.brand, last4: method.card.last4, expMonth: method.card.exp_month ?? null, expYear: method.card.exp_year ?? null } : null, cardCheckAt: cardCheckAt(method.card, Date.now()) } : {}),
        ...(address ? { billingAddress: { country: address.country || '', state: address.state || '', postal_code: address.postal_code || '', line1: address.line1 || '', city: address.city || '' } } : {}),
        nextChargeAt: done ? null : nextDue, remindAt: done || nextDue === null ? null : nextDue - planReminderDays * day });
      if (!done) this.queuePlanEmail(tx, planId, 'plan-started', plan, { note: this.scheduleNote({ ...plan, paidAmount: toward }) });
      payoff = done;
    });
    if (payoff) await this.payoff(planId);
  }

  private scheduleNote(plan: Pick<Plan, 'schedule' | 'timezone' | 'total' | 'creditApplied' | 'paidAmount'>) {
    // One item per line: the email renders "Label: value" lines as rows.
    const remaining = plan.schedule.filter(e => e.paid < e.amount).map(e => `${dateLabel(e.dueAt, plan.timezone)}: ${money(e.amount - e.paid)}`);
    return [`Remaining balance: ${money(planOutstanding(plan))}`, ...(remaining.length ? ['Upcoming payments', ...remaining] : [])].join('\n');
  }

  // ---------- Payments ----------
  /** Applies a succeeded card payment to the schedule. Safe to call repeatedly for the same PaymentIntent. */
  async applyPayment(planId: string, intent: Stripe.PaymentIntent, kind: PlanPayment['kind']) {
    if (intent.status !== 'succeeded' || intent.currency !== 'usd' || intent.metadata?.pluto_plan_id !== planId) return;
    let payoff = false;
    await this.db.runTransaction(async tx => {
      const ref = this.plan(planId), plan = (await tx.get(ref)).data() as Plan;
      if (!plan || plan.payments.some(p => p.id === intent.id)) return;
      const amount = intent.amount_received, now = Date.now();
      const payment: PlanPayment = { id: intent.id, kind, amount, toward: amount, fee: 0, at: now };
      if (planOpenStatuses.includes(plan.status)) fail('The first payment is still being confirmed.', 409);
      if (closed.includes(plan.status)) {
        // Money that arrives after the plan closed is never lost: it becomes credit.
        const creditId = `late_${intent.id}`.slice(0, 80).replace(/[^a-zA-Z0-9_-]/g, '_');
        if (!(await tx.get(this.credit(creditId))).exists) this.issueCredit(tx, creditId, { ownerUid: plan.ownerUid, email: plan.email, name: plan.name, amount, sourceLabel: `${plan.eventTitle} payment plan`, planId, eventId: plan.eventId });
        tx.update(ref, { payments: [...plan.payments, payment], reviewReason: 'A payment arrived after the plan closed and was issued as ticket credit.' });
        return;
      }
      const { schedule, overpaid } = allocate(plan.schedule, amount);
      const paidAmount = plan.paidAmount + amount, finished = paidAmount >= balanceDue(plan);
      const next = nextOpenEntry({ schedule }), nextDue = next >= 0 ? schedule[next].dueAt : null;
      const stillLate = !finished && amountDueNow({ schedule }, now) > 0;
      tx.update(ref, { payments: [...plan.payments, payment], schedule, paidAmount, overpaid: (plan.overpaid || 0) + overpaid,
        status: finished ? 'paying-off' : stillLate ? 'past-due' : 'active',
        ...(stillLate ? {} : { failedAt: null, graceEndsAt: null, failures: 0, lastFailure: '' }),
        nextChargeAt: finished || plan.pausedAt ? null : stillLate ? plan.nextChargeAt ?? now : nextDue,
        remindAt: finished || plan.pausedAt || nextDue === null || stillLate ? null : Math.max(now, nextDue - planReminderDays * day), pendingAttempt: null, chargeLeaseUntil: 0,
        ...(plan.pausedAt && !stillLate ? { pausedGraceLeft: null } : {}) });
      if (!finished) this.queuePlanEmail(tx, planId, 'plan-payment', plan, { amount, note: this.scheduleNote({ ...plan, schedule, paidAmount }) }, intent.id);
      payoff = finished;
    });
    if (payoff) await this.payoff(planId);
  }

  /** Charges the next due installment off-session. Called by the payments maintenance lane. */
  async chargeDue(planId: string) {
    const ref = this.plan(planId), leaseId = randomUUID();
    const claim = await this.db.runTransaction(async tx => {
      const plan = (await tx.get(ref)).data() as Plan | undefined, now = Date.now();
      if (!plan || !planLiveStatuses.includes(plan.status) || !plan.nextChargeAt || plan.nextChargeAt > now || (plan.chargeLeaseUntil || 0) > now) return null;
      if ((plan.manualSessions || []).some(s => s.until > now)) { tx.update(ref, { nextChargeAt: Math.max(...plan.manualSessions!.map(s => s.until)) + 60000 }); return null; }
      const amount = amountDueNow(plan, now), index = nextOpenEntry(plan);
      if (amount <= 0 || index < 0) { tx.update(ref, { nextChargeAt: index >= 0 ? plan.schedule[index].dueAt : null }); return null; }
      const pending = plan.pendingAttempt && plan.pendingAttempt.index === index ? plan.pendingAttempt : { key: `${index}-${plan.payments.length}-${plan.failures || 0}`, at: now, index };
      tx.update(ref, { chargeLeaseUntil: now + 5 * 60000, chargeLeaseId: leaseId, pendingAttempt: pending });
      return { plan, amount, pending };
    });
    if (!claim) return 'skipped';
    const { plan, amount, pending } = claim;
    if (!plan.customerId || !plan.paymentMethodId) { await this.recordFailure(planId, leaseId, 'No card is saved for this plan.'); return 'failed'; }
    const position = pending.index + 1, count = plan.schedule.length;
    let intent: Stripe.PaymentIntent;
    try {
      if (Date.now() - pending.at > 23 * 3600000) {
        // Past Stripe's idempotency window: find an earlier attempt before charging again.
        const found = await this.stripe().paymentIntents.search({ query: `metadata['pluto_plan_attempt']:'${planId}:${pending.key}'` });
        if (found.data.length > 1) { await ref.update({ reviewReason: 'Multiple charges match one installment; staff review is required.', chargeLeaseUntil: Date.now() + day }); return 'review'; }
        if (found.data[0]) intent = found.data[0];
        else intent = await this.createInstallment(planId, plan, amount, pending.key, position, count);
      } else intent = await this.createInstallment(planId, plan, amount, pending.key, position, count);
    } catch (error: any) {
      if (error?.type === 'StripeCardError' || error?.code === 'authentication_required') {
        await this.recordFailure(planId, leaseId, error.message || 'The card was declined.', error.payment_intent?.id);
        return 'failed';
      }
      await ref.update({ chargeLeaseUntil: Date.now() + 15 * 60000 });
      throw error;
    }
    if (intent.status === 'succeeded') { await this.applyPayment(planId, intent, 'installment'); return 'paid'; }
    if (intent.status === 'processing') { await ref.update({ chargeLeaseUntil: Date.now() + 30 * 60000, processingIntentId: intent.id }); return 'processing'; }
    await this.recordFailure(planId, leaseId, intent.last_payment_error?.message || 'The card needs your approval.', intent.id);
    return 'failed';
  }
  private createInstallment(planId: string, plan: Plan, amount: number, key: string, position: number, count: number) {
    return this.stripe().paymentIntents.create({
      amount, currency: 'usd', customer: plan.customerId, payment_method: plan.paymentMethodId, off_session: true, confirm: true,
      description: `${plan.eventTitle} payment plan ${position}/${count}`, statement_descriptor_suffix: `PLAN ${position}/${count}`.slice(0, 22),
      metadata: { pluto_plan_id: planId, pluto_event_id: plan.eventId, pluto_plan_payment: 'installment', pluto_plan_attempt: `${planId}:${key}` },
    }, { idempotencyKey: `pluto-plan-${planId}-${key}` });
  }
  private async recordFailure(planId: string, leaseId: string, reason: string, intentId?: string) {
    await this.db.runTransaction(async tx => {
      const ref = this.plan(planId), plan = (await tx.get(ref)).data() as Plan, now = Date.now();
      if (!plan || !planLiveStatuses.includes(plan.status) || ((plan as any).chargeLeaseId && (plan as any).chargeLeaseId !== leaseId)) return;
      const failedAt = plan.failedAt || now, failures = (plan.failures || 0) + 1;
      // Never pull the deadline earlier than staff set it (Give more time, or resuming a paused late plan).
      const graceEndsAt = Math.max(plan.graceEndsAt || 0, failedAt + planGraceDays * day);
      // A retry date that already passed (after a resume or extension) waits a day instead of charging again right away.
      const planned = nextRetryAt(failedAt, failures - 1), retry = planned !== null && planned <= now ? now + day : planned;
      // A charge already in flight when staff paused the plan: record it, but keep the clock stopped.
      const paused = !!plan.pausedAt;
      tx.update(ref, { status: 'past-due', failedAt, graceEndsAt: paused ? null : graceEndsAt, failures, lastFailure: text(reason.slice(0, 300), 'reason', 300), lastFailedIntentId: intentId || '',
        pendingAttempt: null, chargeLeaseUntil: 0, remindAt: null, ...(paused ? { pausedGraceLeft: Math.max(graceEndsAt - now, day) } : {}),
        // After the last retry the plan is cancelled when grace ends (see planMaintenance).
        nextChargeAt: paused ? null : retry !== null && retry <= graceEndsAt ? retry : null });
      const due = amountDueNow(plan, now);
      const kind: EmailKind | null = failures <= 2 ? 'plan-failed' : failures === 3 ? 'plan-final-notice' : null;
      if (kind) this.queuePlanEmail(tx, planId, kind, plan, { amount: due, note: [`Amount due: ${money(due)}`, `Pay by: ${dateLabel(graceEndsAt, plan.timezone)}`, `Paid toward tickets so far: ${money(plan.paidAmount + plan.creditApplied)}`, `If it's still unpaid after that date, your order is cancelled, the tickets go back on sale, and what you've paid toward tickets is refunded to your card (the plan fee is non-refundable).`].join('\n') }, `${failedAt}-${failures}`);
    });
  }

  // ---------- Buyer actions ----------
  async planView(planId: string, actor: DecodedIdToken | null, refresh = false) {
    let plan = await this.ownedPlan(planId, actor);
    if (refresh) {
      if (planOpenStatuses.includes(plan.status) && plan.sessionId) await this.verifyPlanSession(planId).catch(() => null);
      for (const session of plan.manualSessions || []) await this.verifyPlanSession(planId, session.id).catch(() => null);
      plan = (await this.plan(planId).get()).data() as Plan;
    }
    return this.publicPlan(planId, plan);
  }
  publicPlan(planId: string, plan: Plan) {
    const now = Date.now(), next = nextOpenEntry(plan);
    return { planId, eventId: plan.eventId, eventTitle: plan.eventTitle, eventSlug: plan.eventSlug, status: plan.status, cadence: plan.cadence, kind: plan.kind,
      total: plan.total, creditApplied: plan.creditApplied, paid: plan.paidAmount, feeAmount: plan.feeAmount, outstanding: planOutstanding(plan), dueNow: amountDueNow(plan, now),
      tickets: plan.units.map(unit => unit.name), card: plan.card || null, startAt: plan.startAt,
      nextPayment: next >= 0 ? { dueAt: plan.schedule[next].dueAt, amount: plan.schedule[next].amount - plan.schedule[next].paid, label: dateLabel(plan.schedule[next].dueAt, plan.timezone) } : null,
      schedule: plan.schedule.map(entry => ({ dueAt: entry.dueAt, amount: entry.amount, paid: entry.paid, label: dateLabel(entry.dueAt, plan.timezone) })),
      graceEndsAt: plan.graceEndsAt || null, graceEndsLabel: plan.graceEndsAt ? dateLabel(plan.graceEndsAt, plan.timezone) : '', lastFailure: plan.status === 'past-due' ? plan.lastFailure || '' : '',
      orderId: plan.orderId || '', creditId: plan.creditId || '', createdAt: plan.createdAt, cancelledAt: plan.cancelledAt || null, paused: !!plan.pausedAt, refundOnCancel: cancelRefundAmount(plan.payments || []), refundDue: (plan as any).refundDue || 0, refundPending: !!(plan as any).refundPending };
  }
  async myPlans(actor: DecodedIdToken) {
    const docs = (await this.db.collection('ticketingPlans').where('ownerUid', '==', actor.uid).get()).docs;
    return docs.filter(doc => ['active', 'past-due', 'paying-off'].includes(doc.data().status) || (['paid', 'cancelled', 'refunded'].includes(doc.data().status) && doc.data().kind === 'installments' && (doc.data().cancelledAt || doc.data().paidOffAt || 0) > Date.now() - 30 * day))
      .map(doc => this.publicPlan(doc.id, doc.data() as Plan)).sort((a, b) => b.createdAt - a.createdAt);
  }
  /** Opens a Stripe-hosted page to pay what is due, pay the whole balance, or change the saved card. */
  async planAction(planId: string, rawAction: unknown, actor: DecodedIdToken | null, nativeApp = false) {
    const plan = await this.ownedPlan(planId, actor), action = rawAction === 'card' ? 'card' : rawAction === 'balance' ? 'balance' : 'due';
    if (!planLiveStatuses.includes(plan.status)) fail('This payment plan is not active.', 409);
    if ((plan.chargeLeaseUntil || 0) > Date.now()) fail('A payment is being processed right now. Try again in a few minutes.', 409);
    const amount = action === 'balance' ? planOutstanding(plan) : action === 'due' ? amountDueNow(plan) || (plan.schedule[nextOpenEntry(plan)]?.amount ?? 0) - (plan.schedule[nextOpenEntry(plan)]?.paid ?? 0) : 0;
    if (action !== 'card' && amount <= 0) fail('Nothing is due on this plan.', 409);
    const customer = await this.customer(planId, plan), until = Date.now() + 31 * 60000;
    const common = { customer, client_reference_id: planId, ui_mode: 'hosted_page' as const, success_url: this.returnUrl(planId, nativeApp), cancel_url: this.returnUrl(planId, nativeApp),
      expires_at: Math.floor(until / 1000), branding_settings: { ...plutoCheckoutBranding }, allowed_payment_method_types: ['card'],
      metadata: { pluto_plan_id: planId, pluto_event_id: plan.eventId, pluto_plan_payment: action } };
    const session = action === 'card'
      ? await this.stripe().checkout.sessions.create({ ...common, mode: 'setup', currency: 'usd' })
      : await this.stripe().checkout.sessions.create({ ...common, mode: 'payment', billing_address_collection: 'auto',
        line_items: [{ quantity: 1, price_data: { currency: 'usd', unit_amount: amount, product_data: { name: `${plan.eventTitle} — payment plan ${action === 'balance' ? 'balance' : 'payment'}` } } }],
        payment_intent_data: { setup_future_usage: 'off_session', description: `${plan.eventTitle} payment plan`, metadata: { pluto_plan_id: planId, pluto_event_id: plan.eventId, pluto_plan_payment: 'manual' } } });
    // Pause automatic charges while the buyer is paying by hand so the same installment is not paid twice.
    await this.plan(planId).update({ manualSessions: FieldValue.arrayUnion({ id: session.id, kind: action, until }) });
    return { url: session.url };
  }
  /**
   * checkoutOnly is what the event page sends when its reservation closes (timer or Close button).
   * It only ever closes an unpaid checkout: a plan whose deposit went through is never cancelled by it.
   */
  async cancelByBuyer(planId: string, actor: DecodedIdToken | null, checkoutOnly = false) {
    const plan = await this.ownedPlan(planId, actor);
    if (planOpenStatuses.includes(plan.status)) { await this.closePlanCheckout(planId); return { status: (await this.plan(planId).get()).data()!.status }; }
    if (checkoutOnly) return { status: plan.status };
    return this.cancelAndRefund(planId, 'Cancelled by the buyer.');
  }
  async closePlanCheckout(planId: string) {
    const plan = (await this.plan(planId).get()).data() as Plan | undefined;
    if (!plan || !planOpenStatuses.includes(plan.status)) return;
    if (plan.sessionId) {
      try { await this.stripe().checkout.sessions.expire(plan.sessionId); } catch { /* The retrieve below is authoritative. */ }
      await this.verifyPlanSession(planId, plan.sessionId);
      const latest = (await this.plan(planId).get()).data() as Plan;
      if (planOpenStatuses.includes(latest.status)) {
        const session = await this.stripe().checkout.sessions.retrieve(plan.sessionId);
        if (session.status === 'expired') await this.releasePlan(planId, 'Checkout closed.');
      }
    } else if (plan.providerState !== 'sending') await this.releasePlan(planId, 'Checkout closed.');
  }

  /**
   * Ends a live plan: tickets go back on sale, card payments toward tickets are
   * refunded to the card (the plan fee is kept), and any ticket credit the buyer
   * applied is restored as credit.
   */
  async cancelAndRefund(planId: string, reason: string) {
    const plan = (await this.plan(planId).get()).data() as Plan | undefined;
    if (!plan) fail('Payment plan not found.', 404);
    for (const session of plan.manualSessions || []) {
      try { await this.stripe().checkout.sessions.expire(session.id); } catch { /* Already complete or expired. */ }
      await this.verifyPlanSession(planId, session.id).catch(() => null);
    }
    const creditId = `restore_${planId}`.slice(0, 80);
    const result = await this.db.runTransaction(async tx => {
      const ref = this.plan(planId), current = (await tx.get(ref)).data() as Plan;
      if (!planLiveStatuses.includes(current.status)) return { status: current.status, refund: 0, credit: 0 };
      if ((current.chargeLeaseUntil || 0) > Date.now()) fail('A payment is being processed right now. Try again in a few minutes.', 409);
      const reads = await this.inventoryReads(tx, current), existing = await tx.get(this.credit(creditId));
      const refund = cancelRefundAmount(current.payments), credit = current.creditApplied;
      this.releasePlanInventory(tx, current, reads);
      if (credit > 0 && !existing.exists) this.issueCredit(tx, creditId, { ownerUid: current.ownerUid, email: current.email, name: current.name, amount: credit, sourceLabel: `${current.eventTitle} credit returned`, planId, eventId: current.eventId });
      tx.update(ref, { status: 'cancelled', cancelledAt: Date.now(), cancelReason: reason, creditId: credit > 0 ? creditId : '', refundDue: refund, refundPending: refund > 0, nextChargeAt: null, remindAt: null, manualSessions: [] });
      const note = [...(refund > 0 ? [`Refund to your card: ${money(refund)}`] : []), ...(credit > 0 ? [`Ticket credit returned: ${money(credit)}`] : []), ...(current.feePaid ? [`Plan fee kept: ${money(current.feePaid)}`] : [])];
      this.queuePlanEmail(tx, planId, 'plan-cancelled', current, { amount: refund, note: note.length ? note.join('\n') : 'No payments toward tickets had been made, so there is nothing to refund.' });
      return { status: 'cancelled', refund, credit };
    });
    if (result.refund > 0) await this.refundCancelledPlan(planId).catch(() => undefined); // The plan worker retries.
    return result;
  }
  /** Refunds a cancelled plan's card payments toward tickets, newest first. Safe to repeat. */
  async refundCancelledPlan(planId: string) {
    const plan = (await this.plan(planId).get()).data() as Plan & { refundPending?: boolean };
    if (!plan || plan.status !== 'cancelled' || !plan.refundPending) return;
    try {
      for (const payment of [...plan.payments].sort((a, b) => b.at - a.at)) {
        const amount = refundablePart(payment);
        if (amount <= 0) continue;
        const refund = await this.stripe().refunds.create({ payment_intent: payment.id, amount, metadata: { pluto_plan_id: planId, pluto_plan_cancel: '1' } }, { idempotencyKey: `pluto-plan-cancel-refund-${planId}-${payment.id}` });
        if (refund.amount !== amount) fail('Plan refund does not match the payment.', 409);
        await this.db.runTransaction(async tx => {
          const ref = this.plan(planId), current = (await tx.get(ref)).data() as Plan;
          tx.update(ref, { payments: current.payments.map(p => p.id === payment.id ? { ...p, refunded: (p.refunded || 0) + amount } : p) });
        });
      }
      await this.plan(planId).update({ refundPending: false, refundedAt: Date.now(), refundError: FieldValue.delete() });
    } catch (error: any) {
      await this.plan(planId).update({ refundError: String(error?.message || error).slice(0, 300), refundAttemptAt: Date.now(), reviewReason: 'The cancellation refund has not gone through yet. It retries automatically; check Stripe if this stays.' });
      throw error;
    }
  }

  /** Staff: cancel a plan and refund every card payment (including the plan fee), e.g. for a cancelled event. */
  async refundPlan(planId: string, rawNote: unknown, uid: string) {
    const plan = (await this.plan(planId).get()).data() as Plan | undefined;
    if (!plan) fail('Payment plan not found.', 404);
    await this.role(uid, plan.eventId, ['refund']);
    const note = text(rawNote, 'refund note', 500, true);
    if (planLiveStatuses.includes(plan.status)) {
      await this.db.runTransaction(async tx => {
        const ref = this.plan(planId), current = (await tx.get(ref)).data() as Plan;
        if (!planLiveStatuses.includes(current.status)) return;
        if ((current.chargeLeaseUntil || 0) > Date.now()) fail('A payment is being processed right now. Try again in a few minutes.', 409);
        const reads = await this.inventoryReads(tx, current);
        const restore = current.creditApplied > 0 ? `restore_${planId}`.slice(0, 80) : '';
        const existing = restore ? await tx.get(this.credit(restore)) : null;
        this.releasePlanInventory(tx, current, reads);
        if (restore && !existing!.exists) this.issueCredit(tx, restore, { ownerUid: current.ownerUid, email: current.email, name: current.name, amount: current.creditApplied, sourceLabel: `${current.eventTitle} credit returned`, planId, eventId: current.eventId });
        tx.update(ref, { status: 'refunded', cancelledAt: Date.now(), cancelReason: note, nextChargeAt: null, remindAt: null, refundRequestedBy: uid });
        tx.create(this.event(current.eventId).collection('audit').doc(), { action: 'plan-refunded', planId, uid, note, at: Date.now() });
      });
    } else if (plan.status !== 'refunded') fail('Only active plans can be refunded here. Refund paid-off plan orders from the order.', 409);
    await this.refundPlanPayments(planId);
    return this.publicPlan(planId, (await this.plan(planId).get()).data() as Plan);
  }
  async refundPlanPayments(planId: string) {
    const plan = (await this.plan(planId).get()).data() as Plan;
    if (plan.status !== 'refunded') return;
    let total = 0;
    for (const payment of plan.payments) {
      const amount = payment.amount - (payment.refunded || 0);
      if (amount <= 0) continue;
      const refund = await this.stripe().refunds.create({ payment_intent: payment.id, amount, metadata: { pluto_plan_id: planId } }, { idempotencyKey: `pluto-plan-refund-${planId}-${payment.id}` });
      if (refund.amount !== amount) fail('Plan refund does not match the payment.', 409);
      total += amount;
      await this.db.runTransaction(async tx => {
        const ref = this.plan(planId), current = (await tx.get(ref)).data() as Plan;
        tx.update(ref, { payments: current.payments.map(p => p.id === payment.id ? { ...p, refunded: p.amount } : p) });
      });
    }
    if (total) await this.db.runTransaction(async tx => { this.queuePlanEmail(tx, planId, 'refund-plan', plan, { amount: total }); });
  }

  /**
   * Refunds money for tickets on a paid-off plan order: newest card payments
   * first; any part originally paid with credit goes back as credit.
   */
  async refundPlanOrder(refundId: string, refund: any, order: Order & { planId?: string }) {
    const planId = order.planId; if (!planId) fail('Plan order is missing its plan.', 409);
    const refundRef = this.db.collection('ticketingRefunds').doc(id(refundId));
    // Fix the split across payments once so retries reuse identical provider requests.
    const allocations: { paymentIntentId: string; amount: number; credit?: boolean }[] = await this.db.runTransaction(async tx => {
      const current = (await tx.get(refundRef)).data()!;
      if (Array.isArray(current.planAllocations)) return current.planAllocations;
      const plan = (await tx.get(this.plan(planId))).data() as Plan;
      let left = refund.amount;
      // Only the ticket part of each payment is refundable here: the plan fee is kept, and any
      // overpayment (newest payments first) was already returned as credit at payoff.
      let overpaid = plan.overpaid || 0;
      const rows: { paymentIntentId: string; amount: number; credit?: boolean }[] = [];
      for (const payment of [...plan.payments].reverse()) {
        let refundable = Math.max(0, payment.toward - (payment.refunded || 0));
        const skip = Math.min(overpaid, refundable); refundable -= skip; overpaid -= skip;
        const take = Math.min(refundable, left);
        if (take > 0) { rows.push({ paymentIntentId: payment.id, amount: take }); left -= take; }
        if (left <= 0) break;
      }
      if (left > 0) rows.push({ paymentIntentId: '', amount: left, credit: true });
      tx.update(refundRef, { planAllocations: rows });
      tx.update(this.plan(planId), { payments: plan.payments.map(p => { const row = rows.find(r => r.paymentIntentId === p.id); return row ? { ...p, refunded: (p.refunded || 0) + row.amount } : p; }) });
      return rows;
    });
    for (const row of allocations) {
      if (row.credit) {
        await this.db.runTransaction(async tx => {
          const creditId = `refund_${refundId}`.slice(0, 80);
          if (!(await tx.get(this.credit(creditId))).exists) this.issueCredit(tx, creditId, { ownerUid: order.ownerUid, email: order.email, name: order.name, amount: row.amount, sourceLabel: `${order.eventTitle} refund`, orderId: refund.orderId, eventId: order.eventId });
        });
        continue;
      }
      const result = await this.stripe().refunds.create({ payment_intent: row.paymentIntentId, amount: row.amount, metadata: { pluto_refund_id: refundId, pluto_plan_id: planId } }, { idempotencyKey: `pluto-refund-${refundId}-${row.paymentIntentId}` });
      if (result.amount !== row.amount || result.status === 'failed' || result.status === 'canceled') fail('A plan refund needs staff review.', 409);
    }
  }

  // ---------- Payoff ----------
  /** Turns a fully paid plan into a normal paid ticket order. Idempotent; retried by maintenance. */
  async payoff(planId: string) {
    const orderId = hash(`plan:${planId}`);
    await this.db.runTransaction(async tx => {
      const ref = this.plan(planId), plan = (await tx.get(ref)).data() as Plan;
      if (!plan || plan.status !== 'paying-off') return;
      const orderRef = this.order(orderId);
      if ((await tx.get(orderRef)).exists) return;
      const event = (await tx.get(this.event(plan.eventId))).data(), draft = (event?.liveDraft || event?.draft) as EventDraft | undefined;
      const pools = plan.planned ? await Promise.all(Object.keys(plan.consumption).map(key => tx.get(this.event(plan.eventId).collection('pools').doc(key)))) : [];
      const creditId = plan.overpaid ? `over_${planId}`.slice(0, 80) : '';
      const overCredit = creditId ? await tx.get(this.credit(creditId)) : null;
      // The plan's hold becomes the order's hold; fulfill() moves it to sold.
      pools.forEach(pool => tx.update(pool.ref, { planned: Math.max(0, (pool.data()?.planned || 0) - plan.consumption[pool.id]) }));
      if (creditId && !overCredit!.exists) this.issueCredit(tx, creditId, { ownerUid: plan.ownerUid, email: plan.email, name: plan.name, amount: plan.overpaid!, sourceLabel: `${plan.eventTitle} overpayment`, planId, eventId: plan.eventId });
      const billing = plan.billingAddress && plan.billingAddress.country === 'US' && /^[A-Z]{2}$/.test(plan.billingAddress.state) ? plan.billingAddress : null;
      const venue = draft && /^[A-Z]{2}$/.test(draft.region) && draft.postalCode ? { country: 'US', state: draft.region, postal_code: draft.postalCode, line1: draft.address || draft.venueName, city: draft.city } : null;
      tx.create(orderRef, { eventId: plan.eventId, eventTitle: plan.eventTitle, eventSlug: plan.eventSlug, email: plan.email, name: plan.name, ownerUid: plan.ownerUid,
        accessHash: hash(secret()), inputHash: hash(`plan:${planId}`), units: plan.units, consumption: plan.consumption, promoCode: plan.promoCode, total: plan.total, discount: plan.discount,
        tax: plan.tax, taxCustomerAddress: plan.tax.mode === 'automatic' ? billing || venue : null, currency: 'usd', livemode: plan.livemode, status: 'provisioning', method: 'plan',
        createdAt: Date.now(), expiresAt: Date.now(), saleGeneration: plan.saleGeneration, promoterId: '', staffUid: '', transferCutoff: plan.transferCutoff, cashReceived: 0, compReason: '',
        refundedAmount: 0, revision: plan.revision, apiVersion, providerState: 'not-required', planId, planFee: plan.feePaid, creditApplied: plan.creditApplied,
        planPaymentIntentIds: plan.payments.map(p => p.id) });
      tx.update(ref, { orderId, nextChargeAt: null, remindAt: null, ...(creditId ? { overpaidCreditId: creditId } : {}) });
    });
    const order = (await this.order(orderId).get()).data() as Order | undefined;
    if (!order) return;
    if (order.status === 'provisioning') await this.fulfillNonCard(orderId, order);
    await this.db.runTransaction(async tx => {
      const ref = this.plan(planId), plan = (await tx.get(ref)).data() as Plan;
      const latest = (await tx.get(this.order(orderId))).data();
      if (plan.status === 'paying-off' && latest?.status === 'paid') tx.update(ref, { status: 'paid', paidOffAt: Date.now() });
    });
  }

  // ---------- Webhooks ----------
  /** Returns true when the Stripe object belongs to a plan (and was handled). */
  async planWebhook(type: string, objectId: string) {
    if (type.startsWith('checkout.session.')) {
      const session = await this.stripe().checkout.sessions.retrieve(objectId);
      const planId = session.metadata?.pluto_plan_id; if (!planId) return '';
      await this.verifyPlanSession(planId, objectId); return planId;
    }
    let intent: Stripe.PaymentIntent | null = null, dispute: Stripe.Dispute | null = null;
    if (type.startsWith('payment_intent.')) intent = await this.stripe().paymentIntents.retrieve(objectId);
    else {
      const object: any = type.startsWith('refund.') ? await this.stripe().refunds.retrieve(objectId) : type.startsWith('charge.dispute.') ? await this.stripe().disputes.retrieve(objectId) : await this.stripe().charges.retrieve(objectId);
      if (type.startsWith('charge.dispute.')) dispute = object;
      const pi = typeof object.payment_intent === 'string' ? object.payment_intent : object.payment_intent?.id;
      if (pi) intent = await this.stripe().paymentIntents.retrieve(pi);
    }
    const planId = intent?.metadata?.pluto_plan_id; if (!planId || !intent) return '';
    if (type === 'payment_intent.succeeded' && intent.metadata.pluto_plan_payment !== 'deposit') await this.applyPayment(planId, intent, intent.metadata.pluto_plan_payment === 'installment' ? 'installment' : intent.metadata.pluto_plan_payment === 'deposit' ? 'deposit' : 'manual');
    if (dispute) await this.planDispute(planId, dispute);
    return planId;
  }
  private async planDispute(planId: string, dispute: Stripe.Dispute) {
    const open = !['won', 'warning_closed'].includes(dispute.status);
    const plan = (await this.plan(planId).get()).data() as Plan;
    await this.plan(planId).update({ disputeId: open ? dispute.id : '', reviewReason: open ? 'A plan payment is disputed. Review before issuing or using tickets.' : '' });
    if (open) await this.stageDisputeEvidence(planId, dispute).catch(error => logWarning('Dispute evidence could not be staged', { event: 'ticketing-plan-dispute-evidence', recordId: planId, message: error instanceof Error ? error.message : '' }));
    if (plan.orderId) await this.order(plan.orderId).update({ financialBlocked: open, financialReviewReason: open ? 'A payment plan payment is disputed.' : '', disputeId: open ? dispute.id : '', disputeStatus: dispute.status });
  }

  // ---------- Maintenance ----------
  async planMaintenance(budget: WorkBudget = new WorkBudget()) {
    const summary = { plans: 0, planErrors: 0 };
    const now = Date.now(), plans = this.db.collection('ticketingPlans');
    const run = async (docs: FirebaseFirestore.QueryDocumentSnapshot[], action: (doc: FirebaseFirestore.QueryDocumentSnapshot) => Promise<unknown>) => {
      for (const doc of docs) {
        if (!budget.available) return;
        try { await action(doc); summary.plans++; }
        catch (error) {
          summary.planErrors++;
          await doc.ref.update({ lastWorkerError: error instanceof Error ? error.message.slice(0, 300) : 'Unavailable', lastWorkerErrorAt: Date.now() }).catch(() => null);
          logWarning('Payment plan worker failed', { event: 'ticketing-plan-worker-failed', recordId: doc.id });
        }
      }
    };
    const [open, due, grace, payoffs, reminders] = await Promise.all([
      plans.where('status', 'in', planOpenStatuses).limit(100).get(),
      plans.where('status', 'in', planLiveStatuses).where('nextChargeAt', '<=', now).orderBy('nextChargeAt').limit(50).get(),
      plans.where('status', '==', 'past-due').where('graceEndsAt', '<=', now).orderBy('graceEndsAt').limit(50).get(),
      plans.where('status', '==', 'paying-off').limit(50).get(),
      plans.where('status', '==', 'active').where('remindAt', '<=', now).orderBy('remindAt').limit(100).get(),
    ]);
    await run(open.docs, async doc => {
      const plan = doc.data() as Plan, event = (await this.event(plan.eventId).get()).data();
      if (plan.expiresAt <= Date.now() || saleClosed(plan, event)) await this.closePlanCheckout(doc.id);
      else if (plan.status === 'provisioning' && plan.dueToday > 0) await this.provisionPlan(doc.id, plan);
      else if (plan.sessionId) await this.verifyPlanSession(doc.id);
    });
    const cancelledEvents = new Map<string, boolean>();
    const eventCancelled = async (eventId: string) => {
      if (!cancelledEvents.has(eventId)) cancelledEvents.set(eventId, (await this.event(eventId).get()).data()?.status === 'cancelled');
      return cancelledEvents.get(eventId)!;
    };
    // A cancelled event never charges plan holders again. Staff then refund the plans from the dashboard.
    const stopIfCancelled = async (doc: FirebaseFirestore.QueryDocumentSnapshot) => {
      const plan = doc.data() as Plan;
      if (!(await eventCancelled(plan.eventId))) return false;
      await this.pausePlan(doc.id, 'Event cancelled. Charges stopped automatically.', 'system', true);
      return true;
    };
    await run(due.docs, async doc => {
      const plan = doc.data() as Plan;
      if (await stopIfCancelled(doc)) return;
      for (const session of plan.manualSessions || []) await this.verifyPlanSession(doc.id, session.id);
      const processing = (plan as any).processingIntentId;
      if (processing) {
        const intent = await this.stripe().paymentIntents.retrieve(processing);
        if (intent.status === 'processing') { await doc.ref.update({ chargeLeaseUntil: Date.now() + 30 * 60000 }); return; }
        await doc.ref.update({ processingIntentId: FieldValue.delete(), chargeLeaseUntil: 0 });
        if (intent.status === 'succeeded') { await this.applyPayment(doc.id, intent, 'installment'); return; }
      }
      await this.chargeDue(doc.id);
    });
    await run(grace.docs, async doc => {
      const plan = doc.data() as Plan;
      if (await stopIfCancelled(doc)) return;
      if (plan.graceEndsAt && plan.graceEndsAt <= Date.now() && !plan.nextChargeAt) await this.cancelAndRefund(doc.id, `Payment not received within ${planGraceDays} days.`);
    });
    await run(payoffs.docs, doc => this.payoff(doc.id));
    await run(reminders.docs, async doc => {
      if (await stopIfCancelled(doc)) return;
      await this.db.runTransaction(async tx => {
        const plan = (await tx.get(doc.ref)).data() as Plan, next = nextOpenEntry(plan);
        if (plan.status !== 'active' || !plan.remindAt || plan.remindAt > Date.now() || next < 0) return;
        const entry = plan.schedule[next];
        tx.update(doc.ref, { remindAt: null, remindedFor: entry.dueAt });
        if (plan.remindedFor !== entry.dueAt) this.queuePlanEmail(tx, doc.id, 'plan-reminder', plan, { amount: entry.amount - entry.paid, note: [`Next charge: ${money(entry.amount - entry.paid)} on ${dateLabel(entry.dueAt, plan.timezone)}`, `Card: ${plan.card ? `${brandName(plan.card.brand)} ending ${plan.card.last4}` : 'Saved card'}`, this.scheduleNote(plan)].join('\n') }, String(entry.dueAt));
      });
    });
    // Cancellation refunds that did not go through the first time.
    const stuckRefunds = await plans.where('refundPending', '==', true).limit(20).get();
    await run(stuckRefunds.docs, doc => this.refundCancelledPlan(doc.id));
    const [cardChecks, disputeSubmits, creditReminders] = await Promise.all([
      plans.where('cardCheckAt', '<=', now).orderBy('cardCheckAt').limit(50).get(),
      plans.where('disputeSubmitAt', '<=', now).orderBy('disputeSubmitAt').limit(20).get(),
      this.db.collection('ticketingCredits').where('remindAt', '<=', now).orderBy('remindAt').limit(100).get(),
    ]);
    // Warn once per card when it expires before the last unpaid payment.
    await run(cardChecks.docs, async doc => {
      await this.db.runTransaction(async tx => {
        const plan = (await tx.get(doc.ref)).data() as Plan;
        if (!plan.cardCheckAt || plan.cardCheckAt > Date.now()) return;
        const expires = cardExpiresAt(plan.card), unpaid = plan.schedule.filter(entry => entry.paid < entry.amount);
        const lastDue = unpaid.length ? Math.max(...unpaid.map(entry => entry.dueAt)) : 0;
        const warn = planLiveStatuses.includes(plan.status) && !plan.pausedAt && expires !== null && lastDue > expires && plan.cardWarnedFor !== plan.paymentMethodId;
        tx.update(doc.ref, { cardCheckAt: null, ...(warn ? { cardWarnedFor: plan.paymentMethodId || '' } : {}) });
        if (warn) this.queuePlanEmail(tx, doc.id, 'plan-card-expiring', plan, { note: [`Card on file: ${brandName(plan.card!.brand)} ending ${plan.card!.last4}`, `Card expires: ${String(plan.card!.expMonth).padStart(2, '0')}/${plan.card!.expYear}`, `Last payment due: ${dateLabel(lastDue, plan.timezone)}`].join('\n') }, plan.paymentMethodId || 'card');
      });
    });
    await run(disputeSubmits.docs, doc => this.submitDisputeEvidence(doc.id));
    await run(creditReminders.docs, async doc => {
      await this.db.runTransaction(async tx => {
        const credit = (await tx.get(doc.ref)).data(), now = Date.now();
        if (!credit?.remindAt || credit.remindAt > now) return;
        const left = (credit.remaining || 0) - (credit.held || 0), next = creditRemindAt(credit.expiresAt, now);
        tx.update(doc.ref, { remindAt: next, lastRemindedAt: now });
        if (left > 0 && credit.expiresAt > now && credit.livemode === isLive() && credit.email) this.queueCreditEmail(tx, doc.id, { ...credit as any, remaining: left }, String(Math.round((credit.expiresAt - now) / day) > 10 ? 30 : 7));
      });
    });
    return summary;
  }

  /** Sales totals plus money on payment plans, which only counts as a sale at payoff. */
  async staffPerformance(eventId: string, uid: string) {
    const base = await super.staffPerformance(eventId, uid);
    const docs = (await this.db.collection('ticketingPlans').where('eventId', '==', eventId).get()).docs.map(doc => doc.data() as Plan)
      .filter(plan => plan.kind === 'installments' && [...planLiveStatuses, 'paying-off'].includes(plan.status));
    const fees = docs.reduce((n, plan) => n + (plan.feePaid || 0), 0);
    return { ...base, plans: { open: docs.length, collected: docs.reduce((n, plan) => n + plan.paidAmount, 0), fees,
      scheduled: docs.reduce((n, plan) => n + planOutstanding(plan), 0), tickets: docs.reduce((n, plan) => n + plan.units.length, 0) } };
  }
  /** Staff list of plans for one event. */
  async staffPlans(eventId: string, uid: string) {
    await this.role(uid, eventId, ['manager', 'refund', 'support']);
    const docs = (await this.db.collection('ticketingPlans').where('eventId', '==', eventId).get()).docs
      .filter(doc => doc.data().kind === 'installments' && !['provisioning', 'open', 'expired'].includes(doc.data().status));
    const raw = new Map(docs.map(doc => [doc.id, doc.data() as Plan & { refundPending?: boolean }]));
    const plans = docs.map(doc => { const plan = doc.data() as Plan; return { ...this.publicPlan(doc.id, plan), name: plan.name, email: plan.email, failures: plan.failures || 0, reviewReason: plan.reviewReason || '',
      pausedAt: plan.pausedAt || null, pauseNote: plan.pauseNote || '', agreedAt: plan.consent?.agreedAt || null, termsVersion: plan.consent?.termsVersion || '', cancelReason: plan.cancelReason || '' }; })
      .sort((a, b) => b.createdAt - a.createdAt);
    const live = plans.filter(p => planLiveStatuses.includes(p.status));
    const event = (await this.event(eventId).get()).data();
    return { plans, eventCancelled: event?.status === 'cancelled', summary: { active: live.length, pastDue: live.filter(p => p.status === 'past-due').length, paused: live.filter(p => p.paused).length,
      collected: plans.reduce((n, p) => n + p.paid, 0), scheduled: live.reduce((n, p) => n + p.outstanding, 0), tickets: live.reduce((n, p) => n + p.tickets.length, 0),
      // Card money on open plans that goes back if every one of them cancelled today, plus cancellation refunds still going through.
      refundable: live.reduce((n, p) => n + cancelRefundAmount(raw.get(p.planId)!.payments || []), 0),
      refundsPending: [...raw.values()].filter(p => p.status === 'cancelled' && p.refundPending).reduce((n, p) => n + cancelRefundAmount(p.payments || []), 0),
      feesKept: [...raw.values()].filter(p => ['active', 'past-due', 'paying-off', 'paid', 'cancelled'].includes(p.status)).reduce((n, p) => n + (p.feePaid || 0), 0) } };
  }
  async staffCancelPlan(planId: string, rawNote: unknown, uid: string) {
    const plan = (await this.plan(planId).get()).data() as Plan | undefined;
    if (!plan) fail('Payment plan not found.', 404);
    await this.role(uid, plan.eventId, ['refund', 'manager']);
    const note = text(rawNote, 'cancellation note', 500, true);
    const result = await this.cancelAndRefund(planId, `Cancelled by staff: ${note}`);
    await this.event(plan.eventId).collection('audit').add({ action: 'plan-cancelled', planId, uid, note, at: Date.now() });
    return result;
  }
  async staffExtendPlan(planId: string, rawDays: unknown, uid: string) {
    const plan = (await this.plan(planId).get()).data() as Plan | undefined;
    if (!plan) fail('Payment plan not found.', 404);
    await this.role(uid, plan.eventId, ['refund', 'manager']);
    const days = Number(rawDays); if (!Number.isSafeInteger(days) || days < 1 || days > 30) fail('Choose 1 to 30 extra days.');
    await this.db.runTransaction(async tx => {
      const ref = this.plan(planId), current = (await tx.get(ref)).data() as Plan;
      if (current.status !== 'past-due') fail('Only past-due plans can be given more time.', 409);
      if (current.pausedAt) fail('Resume this plan before giving it more time.', 409);
      const graceEndsAt = Math.max(current.graceEndsAt || Date.now(), Date.now()) + days * day;
      tx.update(ref, { graceEndsAt, nextChargeAt: graceEndsAt - day });
      tx.create(this.event(current.eventId).collection('audit').doc(), { action: 'plan-grace-extended', planId, uid, days, at: Date.now() });
    });
    return this.publicPlan(planId, (await this.plan(planId).get()).data() as Plan);
  }

  /** Stops every automatic step (charges, reminders, the grace countdown) until staff resume the plan. */
  async staffPausePlan(planId: string, rawNote: unknown, uid: string) {
    const plan = (await this.plan(planId).get()).data() as Plan | undefined;
    if (!plan) fail('Payment plan not found.', 404);
    await this.role(uid, plan.eventId, ['refund', 'manager']);
    await this.pausePlan(planId, text(rawNote, 'pause note', 500, true), uid);
    return this.publicPlan(planId, (await this.plan(planId).get()).data() as Plan);
  }
  private async pausePlan(planId: string, note: string, uid: string, quiet = false) {
    await this.db.runTransaction(async tx => {
      const ref = this.plan(planId), current = (await tx.get(ref)).data() as Plan, now = Date.now();
      if (quiet && (!planLiveStatuses.includes(current.status) || current.pausedAt)) return;
      if (!planLiveStatuses.includes(current.status)) fail('Only active or past-due plans can be paused.', 409);
      if (current.pausedAt) fail('This plan is already paused.', 409);
      if ((current.chargeLeaseUntil || 0) > now) fail('A payment is being processed right now. Try again in a few minutes.', 409);
      tx.update(ref, { pausedAt: now, pausedBy: uid, pauseNote: note, pausedGraceLeft: current.graceEndsAt ? Math.max(current.graceEndsAt - now, day) : null,
        nextChargeAt: null, remindAt: null, graceEndsAt: null });
      tx.create(this.event(current.eventId).collection('audit').doc(), { action: 'plan-paused', planId, uid, note, at: now });
    });
  }
  /** Restarts a paused plan. Unpaid dates move later by the length of the pause, never past the final due date. */
  async staffResumePlan(planId: string, uid: string) {
    const plan = (await this.plan(planId).get()).data() as Plan | undefined;
    if (!plan) fail('Payment plan not found.', 404);
    await this.role(uid, plan.eventId, ['refund', 'manager']);
    await this.db.runTransaction(async tx => {
      const ref = this.plan(planId), current = (await tx.get(ref)).data() as Plan, now = Date.now();
      if (!current.pausedAt) fail('This plan is not paused.', 409);
      const event = (await tx.get(this.event(current.eventId))).data(), draft = (event?.liveDraft || event?.draft) as EventDraft | undefined;
      const finalDue = draft?.paymentPlan ? planWindow(draft.paymentPlan, draft.startAt).finalDueAt : Date.parse(current.startAt) - 30 * day;
      const shift = now - current.pausedAt;
      const schedule = current.schedule.map(entry => entry.paid >= entry.amount ? entry : { ...entry, dueAt: Math.max(Math.min(entry.dueAt + shift, finalDue), entry.dueAt) });
      const next = nextOpenEntry({ schedule }), nextDue = next >= 0 ? schedule[next].dueAt : null;
      const late = current.status === 'past-due' && amountDueNow({ schedule }, now) > 0;
      const update: Record<string, unknown> = { pausedAt: null, pausedBy: FieldValue.delete(), pauseNote: FieldValue.delete(), pausedGraceLeft: null, schedule };
      if (late) Object.assign(update, { graceEndsAt: now + (current.pausedGraceLeft || planGraceDays * day), nextChargeAt: now });
      else Object.assign(update, { status: 'active', failedAt: null, graceEndsAt: null, failures: 0, lastFailure: '', nextChargeAt: nextDue,
        remindAt: nextDue === null ? null : Math.max(now, nextDue - planReminderDays * day) });
      tx.update(ref, update);
      tx.create(this.event(current.eventId).collection('audit').doc(), { action: 'plan-resumed', planId, uid, pausedFor: shift, at: now });
    });
    return this.publicPlan(planId, (await this.plan(planId).get()).data() as Plan);
  }

  /** An event cancelled by staff stops every plan and refunds everything paid, including the plan fee. */
  async refundPlansForCancelledEvent(eventId: string, uid: string) {
    await this.role(uid, eventId, ['refund']);
    if ((await this.event(eventId).get()).data()?.status !== 'cancelled') fail('Mark the event cancelled before refunding every plan.', 409);
    const docs = (await this.db.collection('ticketingPlans').where('eventId', '==', eventId).get()).docs;
    let refunded = 0;
    for (const doc of docs) {
      const plan = doc.data() as Plan;
      if (planOpenStatuses.includes(plan.status)) { await this.closePlanCheckout(doc.id).catch(() => null); continue; }
      if (!planLiveStatuses.includes(plan.status)) continue;
      await this.refundPlan(doc.id, 'Event cancelled', uid);
      refunded++;
    }
    return { refunded };
  }

  // ---------- Ticket credit (admin) ----------
  private async creditOwner(rawEmail: unknown) {
    const email = text(rawEmail, 'email', 254).trim().toLowerCase();
    if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(email)) fail('Enter the buyer’s account email.');
    try { const user = await getAuth().getUserByEmail(email); return { uid: user.uid, email, name: user.displayName || '' }; }
    catch { return fail('No Pluto account uses that email. Credit can only go to a signed-up account.', 404); }
  }
  async staffCredits(rawEmail: unknown, uid: string) {
    await this.admin(uid);
    const owner = await this.creditOwner(rawEmail), rows = await this.creditRows(owner.uid), now = Date.now();
    return { email: owner.email, name: owner.name, available: availableCredit(rows.map(r => r.row), now),
      credits: rows.sort((a, b) => b.data.createdAt - a.data.createdAt).map(r => ({ id: r.row.id, amount: r.data.amount, remaining: r.row.remaining, held: r.row.held, expiresAt: r.row.expiresAt,
        expired: r.row.expiresAt <= now, source: r.data.sourceLabel || 'Pluto ticket credit', createdAt: r.data.createdAt, note: r.data.note || '', uses: (r.data.uses || []).length })) };
  }
  async staffIssueCredit(raw: any, uid: string) {
    await this.admin(uid);
    const owner = await this.creditOwner(raw.email), amount = Math.round(Number(raw.amount));
    if (!Number.isSafeInteger(amount) || amount < 100 || amount > 500000) fail('Enter a credit amount between $1 and $5,000.');
    const months = Number(raw.months ?? 12); if (!Number.isSafeInteger(months) || months < 1 || months > 24) fail('Choose 1 to 24 months.');
    const note = text(raw.note, 'reason', 500, true), creditId = `staff_${hash(`${owner.uid}:${receipt(raw.requestKey)}`).slice(0, 40)}`;
    await this.db.runTransaction(async tx => {
      if ((await tx.get(this.credit(creditId))).exists) return;
      this.issueCredit(tx, creditId, { ownerUid: owner.uid, email: owner.email, name: owner.name, amount, sourceLabel: 'Pluto goodwill credit', eventId: '', lifetimeMs: months * 30.4375 * day, issuedBy: uid, note });
      tx.create(this.db.collection('ticketingCreditAudit').doc(), { action: 'credit-issued', creditId, ownerUid: owner.uid, amount, months, note, uid, at: Date.now() });
    });
    return this.staffCredits(owner.email, uid);
  }
  async staffExtendCredit(rawCreditId: unknown, rawDays: unknown, uid: string) {
    await this.admin(uid);
    const creditId = text(rawCreditId, 'credit', 120), days = Number(rawDays);
    if (!Number.isSafeInteger(days) || days < 1 || days > 365) fail('Choose 1 to 365 extra days.');
    const email = await this.db.runTransaction(async tx => {
      const ref = this.credit(creditId), credit = (await tx.get(ref)).data();
      if (!credit) fail('Credit not found.', 404);
      if ((credit.remaining || 0) <= 0) fail('This credit has been used up.', 409);
      const now = Date.now(), expiresAt = Math.max(credit.expiresAt, now) + days * day;
      tx.update(ref, { expiresAt, remindAt: creditRemindAt(expiresAt, now) });
      tx.create(this.db.collection('ticketingCreditAudit').doc(), { action: 'credit-extended', creditId, ownerUid: credit.ownerUid, days, from: credit.expiresAt, to: expiresAt, uid, at: now });
      return credit.email as string;
    });
    return this.staffCredits(email, uid);
  }
  protected queueCreditEmail(tx: Transaction, creditId: string, credit: { email: string; remaining: number; expiresAt: number; eventId?: string }, suffix: string) {
    const config = deploymentConfig(), expires = new Date(credit.expiresAt).toLocaleDateString('en-US', { month: 'long', day: 'numeric', year: 'numeric', timeZone: 'America/New_York' });
    const payload = { from: process.env.TICKETING_EMAIL_FROM || 'Pluto Events <tickets@pluto.events>', to: [credit.email],
      ...renderTicketingEmail({ kind: 'credit-expiring', order: { eventTitle: 'Pluto', total: credit.remaining, currency: 'usd', units: [] }, orderId: '', actionUrl: `${config.baseUrl}/events`,
        baseUrl: config.baseUrl, amount: credit.remaining, note: `Expires: ${expires}`, staging: config.environment === 'staging' }) };
    const jobId = `credit-expiring_${hash(`${creditId}:${suffix}`).slice(0, 40)}`;
    tx.set(this.db.collection('ticketingEmailJobs').doc(jobId), { type: 'credit-expiring', creditId, to: credit.email, eventId: credit.eventId || '', status: 'pending', createdAt: Date.now(), attempts: 0, emailPayload: payload });
  }

  // ---------- Disputes ----------
  /** Text evidence for a disputed plan payment, built from what the buyer agreed to and what they were sent. */
  private disputeEvidence(planId: string, plan: Plan): Stripe.DisputeUpdateParams.Evidence {
    const consent = plan.consent, date = (ms: number) => new Date(ms).toLocaleDateString('en-US', { month: 'short', day: 'numeric', year: 'numeric', timeZone: plan.timezone || 'America/New_York' });
    const address = plan.billingAddress ? [plan.billingAddress.line1, plan.billingAddress.city, plan.billingAddress.state, plan.billingAddress.postal_code, plan.billingAddress.country].filter(Boolean).join(', ') : '';
    const clientIp = (consent?.forwardedFor || '').split(',')[0].trim() || consent?.ip || '';
    // Terms before 2026-12-22 turned cancelled plans into credit; quote what this buyer agreed to.
    const refundTerms = (consent?.termsVersion || '') >= '2026-12-22';
    const terms = `Pluto payment plan terms (version ${consent?.termsVersion || 'n/a'}), shown at checkout and at ${baseUrl()}/terms#payment-plans: the buyer pays a deposit and a non-refundable plan fee, then the saved card is charged automatically on the dates shown. A reminder email is sent before each charge. The buyer can pay early, change the card or cancel at any time in the Pluto app. If a payment is not made within 10 days of a failed charge, the plan is cancelled and ${refundTerms ? 'the amount paid toward tickets is refunded to the card (the plan fee is kept)' : 'the amount paid toward tickets becomes Pluto ticket credit valid for 12 months'}. Tickets are issued once the plan is paid in full.`;
    const lines = [
      `Layaway payment plan ${planId} for ${plan.eventTitle} (${plan.units.length} ticket${plan.units.length === 1 ? '' : 's'}, ${money(plan.total)} total, plan fee ${money(plan.feeAmount)}).`,
      consent ? `On ${new Date(consent.agreedAt).toISOString()} the buyer, signed in to their Pluto account (${plan.email}), ticked the box "${(consent.termsVersion || '') >= '2026-12-21' ? 'I agree to the payment plan terms and authorize Pluto to charge my saved card automatically on the dates above until the plan is paid off or I cancel' : 'I agree to the payment plan terms: my saved card is charged automatically on the dates above'}" on the ${consent.platform === 'app' ? 'Pluto app' : 'pluto.events'} checkout. IP address: ${clientIp || 'not recorded'}. Device: ${consent.userAgent || 'not recorded'}.` : '',
      consent ? `Schedule shown before agreeing: ${money(consent.dueToday)} today, then ${consent.scheduleShown.map(entry => `${money(entry.amount)} on ${date(entry.dueAt)}`).join(', ')}.` : '',
      `Payments received: ${plan.payments.map(payment => `${money(payment.amount)} on ${date(payment.at)} (${payment.kind})`).join(', ') || 'none'}.`,
      `The buyer received a confirmation email at sign-up, a reminder email before each automatic charge, and a receipt after each payment. Plan holders also get access to the festival section of the Pluto app while the plan is active.`,
    ].filter(Boolean);
    return { customer_name: plan.name, customer_email_address: plan.email, ...(clientIp ? { customer_purchase_ip: clientIp } : {}), ...(address ? { billing_address: address } : {}),
      product_description: `Admission tickets to ${plan.eventTitle} (${date(Date.parse(plan.startAt))}), purchased on a Pluto layaway payment plan.`, service_date: date(Date.parse(plan.startAt)),
      cancellation_policy_disclosure: terms, refund_policy_disclosure: terms, uncategorized_text: lines.join('\n\n') };
  }
  /** Stage evidence on a new dispute, then submit it automatically two days before Stripe's deadline unless staff already did. */
  private async stageDisputeEvidence(planId: string, dispute: Stripe.Dispute) {
    if (!['needs_response', 'warning_needs_response'].includes(dispute.status)) return;
    const plan = (await this.plan(planId).get()).data() as Plan;
    if ((plan as any).disputeEvidenceFor === dispute.id) return;
    await this.stripe().disputes.update(dispute.id, { evidence: this.disputeEvidence(planId, plan), submit: false, metadata: { pluto_plan_id: planId } });
    const dueBy = (dispute.evidence_details?.due_by || 0) * 1000;
    await this.plan(planId).update({ disputeEvidenceFor: dispute.id, disputeEvidenceStagedAt: Date.now(), disputeSubmitAt: dueBy ? Math.max(Date.now() + 60000, dueBy - 2 * day) : Date.now() + 5 * day });
  }
  private async submitDisputeEvidence(planId: string) {
    const plan = (await this.plan(planId).get()).data() as Plan & { disputeEvidenceFor?: string };
    if (!plan.disputeEvidenceFor) { await this.plan(planId).update({ disputeSubmitAt: null }); return; }
    const dispute = await this.stripe().disputes.retrieve(plan.disputeEvidenceFor);
    if (['needs_response', 'warning_needs_response'].includes(dispute.status) && !(dispute.evidence_details?.submission_count)) {
      await this.stripe().disputes.update(dispute.id, { submit: true });
      await this.event(plan.eventId).collection('audit').add({ action: 'plan-dispute-evidence-submitted', planId, disputeId: dispute.id, uid: 'system', at: Date.now() });
    }
    await this.plan(planId).update({ disputeSubmitAt: null, disputeEvidenceSubmittedAt: Date.now() });
  }

  // ---------- Email ----------
  protected queuePlanEmail(tx: Transaction, planId: string, kind: EmailKind, plan: Pick<Plan, 'eventTitle' | 'total' | 'units' | 'email' | 'eventId'>, extra: { amount?: number; note?: string }, suffix = '') {
    const config = deploymentConfig();
    const payload = { from: process.env.TICKETING_EMAIL_FROM || 'Pluto Events <tickets@pluto.events>', to: [plan.email],
      ...renderTicketingEmail({ kind, order: { eventTitle: plan.eventTitle, total: plan.total, currency: 'usd', units: plan.units }, orderId: '', actionUrl: `${config.baseUrl}/app/tickets?plan=${planId}`,
        baseUrl: config.baseUrl, amount: extra.amount, note: extra.note, staging: config.environment === 'staging' }) };
    const jobId = `${kind}_${hash(`${planId}:${suffix}`).slice(0, 40)}`;
    tx.set(this.db.collection('ticketingEmailJobs').doc(jobId), { type: kind, planId, to: plan.email, eventId: plan.eventId, status: 'pending', createdAt: Date.now(), attempts: 0, emailPayload: payload });
  }
}
