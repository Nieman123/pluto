import { randomInt, randomUUID } from 'node:crypto';
import { setTimeout as sleep } from 'node:timers/promises';
import { FieldPath, FieldValue, Timestamp } from 'firebase-admin/firestore';
import { error as logError, warn as logWarning } from 'firebase-functions/logger';
import type Stripe from 'stripe';
import { type Order } from './orders';
import { Plans } from './plans';
import { emailJobId, fail, hash, id, integer, receipt, secret, text, ticketId, TicketingError } from './domain';
import { isLive, signingMaterial, resendKey } from './config';
import { pinLookupHashes } from './pin-keys';
import { scannerAccess } from './scanner-access';
import { deploymentConfig } from '../deployment-config';
import { legacyTicketingEmail, renderTicketingEmail, type EmailKind, type TicketingEmailInput } from './email';
import { refreshHealthSnapshot } from './health';
import { pendingCheckoutStatuses, saleClosed } from './checkout-policy';
import { expiringGrant } from './retention';
import { applyDelivery } from './delivery';
import { processBatch, WorkBudget } from './worker-batch';
import { financialRecovery } from './financial-projection';

export type MaintenanceLane = 'payments' | 'communications' | 'emails';

export class Operations extends Plans {
  async submitOfflineReview(eventId: string, raw: any, uid: string) {
    await this.role(uid, eventId, ['manager']);
    return raw.kind === 'guest' ? this.arriveGuest(eventId, id(raw.guestId), raw.scanId, uid, true, raw, true) : this.scan(eventId, raw.qr, raw.scanId, uid, true, raw, true);
  }
  scannerPinHash(pin: string) {
    return this.scannerPinHashes(pin)[0];
  }
  scannerPinHashes(pin: string) {
    return pinLookupHashes(pin, this.pinKeys(), signingMaterial(this.signing()));
  }
  async scannerPins(eventId: string, uid: string) {
    await this.role(uid, eventId);
    const event = (await this.event(eventId).get()).data(); if (!event) fail('Event not found.', 404);
    const pins = await this.db.collection('ticketingScannerPins').where('eventId', '==', eventId).get();
    const migrationEnabled = !!this.pinKeys();
    return { defaultExpiresAt: Date.parse((event.liveDraft || event.draft).endAt) + 6 * 3600000,
      migrationEnabled, legacyPinsRemaining: migrationEnabled ? pins.docs.filter(d => { const p = d.data(); return !p.revokedAt && p.expiresAt > Date.now() && !p.lookupKeyId; }).length : 0,
      pins: pins.docs.map(d => { const p = d.data(); return { id: d.id, label: p.label, expiresAt: p.expiresAt, createdAt: p.createdAt,
        lookupKeyId: p.lookupKeyId || null, revokedAt: p.revokedAt || null, loginCount: p.loginCount || 0, lastUsedAt: p.lastUsedAt || null }; }).sort((a, b) => b.createdAt - a.createdAt) };
  }
  async createScannerPin(eventId: string, rawLabel: unknown, rawExpiry: unknown, uid: string) {
    await this.role(uid, eventId);
    const event = (await this.event(eventId).get()).data(); if (!event) fail('Event not found.', 404);
    if (['cancelled', 'archived'].includes(event.status)) fail('This event is no longer open for scanner access.', 409);
    const label = text(rawLabel, 'door person or lane name', 100, true), end = Date.parse((event.liveDraft || event.draft).endAt);
    const expiresAt = rawExpiry == null ? end + 6 * 3600000 : Number(rawExpiry);
    if (!Number.isSafeInteger(expiresAt) || expiresAt <= Date.now() || expiresAt > end + 24 * 3600000 || expiresAt > Date.now() + 366 * 86400000) fail('Choose a future expiry within 24 hours of the event ending and within the next year.');
    const pinId = randomUUID(), ref = this.db.collection('ticketingScannerPins').doc(pinId);
    const lookupKeyId = this.pinKeys()?.activeKeyId || null;
    for (let attempt = 0; attempt < 5; attempt++) {
      const pin = String(randomInt(100000000)).padStart(8, '0'), lookups = this.scannerPinHashes(pin).map(key => this.db.collection('ticketingScannerPinLookup').doc(key)), lookup = lookups[0];
      const created = await this.db.runTransaction(async tx => {
        if ((await tx.getAll(...lookups)).some(doc => doc.exists)) return false;
        tx.create(lookup, { pinId });
        tx.create(ref, { eventId, label, expiresAt, lookupKeyId, createdAt: Date.now(), createdBy: uid, loginCount: 0 });
        tx.create(this.event(eventId).collection('audit').doc(), { action: 'scanner-pin-created', pinId, label, expiresAt, uid, at: Date.now() });
        return true;
      });
      if (created) return { id: pinId, pin, label, expiresAt, eventId };
    }
    return fail('A scanner PIN could not be generated. Please retry.', 503);
  }
  async revokeScannerPin(eventId: string, pinId: string, uid: string) {
    await this.role(uid, eventId);
    const ref = this.db.collection('ticketingScannerPins').doc(id(pinId));
    await this.db.runTransaction(async tx => {
      const pin = (await tx.get(ref)).data(); if (!pin || pin.eventId !== eventId) fail('Scanner PIN not found.', 404);
      if (pin.revokedAt) return;
      tx.update(ref, { revokedAt: Date.now(), revokedBy: uid });
      tx.create(this.event(eventId).collection('audit').doc(), { action: 'scanner-pin-revoked', pinId, uid, at: Date.now() });
    });
    return { revoked: true };
  }
  async scannerLogin(rawPin: unknown, ip: string) {
    await this.rateLimit(ip, 'scanner-login-ip', 40, 60000);
    const pin = typeof rawPin === 'string' ? rawPin.replace(/[\s-]/g, '') : '';
    if (!/^\d{8}$/.test(pin)) fail('Enter a valid 8-digit scanner PIN.', 401);
    const lookupHashes = this.scannerPinHashes(pin), lookupHash = lookupHashes[0];
    const lookupKeyId = this.pinKeys()?.activeKeyId || null;
    await this.rateLimit(lookupHash, 'scanner-login-pin', 20);
    const token = secret(), sessionRef = this.db.collection('ticketingScannerSessions').doc(hash(token));
    const result = await this.db.runTransaction(async tx => {
      const lookupRefs = lookupHashes.map(key => this.db.collection('ticketingScannerPinLookup').doc(key));
      const lookups = await tx.getAll(...lookupRefs), matching = lookups.filter(doc => doc.exists);
      // Never resolve an ambiguous short code to a different door person's access.
      if (new Set(matching.map(doc => doc.data()!.pinId)).size > 1) fail('This scanner PIN is ambiguous. Ask your event organizer for a new PIN.', 401);
      const lookup = matching[0]?.data();
      const pinRef = this.db.collection('ticketingScannerPins').doc(lookup?.pinId || 'missing'), p = (await tx.get(pinRef)).data();
      if (!p || p.revokedAt || p.expiresAt <= Date.now()) fail('This scanner PIN is invalid, expired or revoked. Ask your event organizer for a new PIN.', 401);
      const event = (await tx.get(this.event(p.eventId))).data();
      if (!event || ['cancelled', 'archived'].includes(event.status)) fail('This scanner PIN is invalid, expired or revoked. Ask your event organizer for a new PIN.', 401);
      // Migrate a legacy PIN on successful use; never store the plaintext PIN.
      if (!lookups[0].exists) tx.create(lookupRefs[0], { pinId: pinRef.id });
      const expiresAt = Math.min(p.expiresAt, Date.now() + 24 * 3600000);
      tx.create(sessionRef, { pinId: pinRef.id, eventId: p.eventId, ...expiringGrant(expiresAt), createdAt: Date.now() });
      tx.update(pinRef, { loginCount: (p.loginCount || 0) + 1, lastUsedAt: Date.now(), ...(lookupKeyId ? { lookupKeyId, lookupMigratedAt: Date.now() } : {}) });
      tx.create(this.event(p.eventId).collection('audit').doc(), { action: 'scanner-pin-login', pinId: pinRef.id, sessionId: sessionRef.id, label: p.label, at: Date.now() });
      return { uid: `scanner_${pinRef.id}`, eventId: p.eventId, eventTitle: (event.liveDraft || event.draft).title, label: p.label, expiresAt };
    });
    return { ...result, token };
  }
  async scannerSession(token: string) {
    const access = await scannerAccess(this.db, { scannerToken: token });
    const event = (await this.event(access.eventId).get()).data();
    if (!event || ['cancelled', 'archived'].includes(event.status)) fail('This event is no longer open for scanner access.', 403);
    return { uid: access.uid, eventId: access.eventId, eventTitle: (event.liveDraft || event.draft).title, label: access.scannerLabel, expiresAt: access.expiresAt };
  }
  async scannerLogout(token: string) {
    if (/^[a-f0-9]{64}$/.test(token || '')) {
      const ref = this.db.collection('ticketingScannerSessions').doc(hash(token));
      await this.db.runTransaction(async tx => { if ((await tx.get(ref)).exists) tx.update(ref, { revokedAt: Date.now() }); });
    }
    return { signedOut: true };
  }
  async refund(orderId: string, ticketIds: unknown, attempt: unknown, uid: string) {
    const order = (await this.order(orderId).get()).data() as Order | undefined;
    if (!order) fail('Order not found.', 404);
    await this.role(uid, order.eventId, ['refund']);
    if (order.method === 'rsvp') fail('RSVPs have no payment to refund. Withdraw the RSVP instead.', 409);
    if (order.method === 'stripe') await this.reconcileRefunds(orderId);
    if (!Array.isArray(ticketIds) || !ticketIds.length || ticketIds.length > 20 || new Set(ticketIds).size !== ticketIds.length) fail('Select the tickets to refund.');
    const ids = ticketIds.map(id), refundId = hash(receipt(attempt)), ref = this.db.collection('ticketingRefunds').doc(refundId), inputHash = hash(JSON.stringify({ orderId, ids: [...ids].sort() }));
    await this.db.runTransaction(async tx => {
      const existing = (await tx.get(ref)).data();
      if (existing) { if (existing.inputHash !== inputHash) fail('Refund attempt mismatch.', 409); return; }
      const latest = (await tx.get(this.order(orderId))).data() as Order;
      if (latest.status !== 'paid') fail('This order is not paid.', 409);
      if ((latest as any).externalRefundAmount > 0) fail('Map the existing Stripe Dashboard refund to tickets before approving another refund.', 409);
      const tickets = await Promise.all(ids.map(key => tx.get(this.tickets().doc(key))));
      for (const ticket of tickets) if (!ticket.exists || ticket.data()!.orderId !== orderId || ticket.data()!.status !== 'valid') fail('A selected ticket is not eligible for this refund.', 409);
      const amount = tickets.reduce((n, t) => n + t.data()!.amount, 0);
      const taxAmount = tickets.reduce((n, t) => n + (t.data()!.taxAmount || 0), 0);
      const pending = await tx.get(this.db.collection('ticketingRefunds').where('orderId', '==', orderId));
      const allocated = pending.docs.filter(d => ['pending', 'processing', 'succeeded'].includes(d.data().status)).reduce((n, d) => n + d.data().amount, 0);
      if (allocated + amount > latest.total) fail('This refund would exceed the original payment.', 409);
      tx.create(ref, { orderId, eventId: latest.eventId, ticketIds: ids, inputHash, amount, taxAmount, status: 'pending', approvedBy: uid, createdAt: Date.now(), method: latest.method,
        taxReviewRequired: latest.method === 'stripe' && latest.tax.mode === 'automatic' && amount < latest.total && (latest.taxAmount || 0) > 0 });
      tickets.forEach(t => tx.update(t.ref, { status: 'refund-pending', refundId }));
      tx.create(this.event(latest.eventId).collection('audit').doc(), { action: 'refund-approved', uid, refundId, orderId, amount, at: Date.now() });
    });
    await this.processRefund(refundId);
    return { refundId, ...(await ref.get()).data() };
  }
  async processRefund(refundId: string) {
    const ref = this.db.collection('ticketingRefunds').doc(id(refundId)), refund = (await ref.get()).data();
    if (!refund || ['succeeded', 'failed'].includes(refund.status)) return;
    const order = (await this.order(refund.orderId).get()).data() as Order;
    if (order.method !== 'stripe' || refund.amount === 0) {
      if (['cash', 'plan'].includes(order.method) && order.taxTransactionId && refund.amount > 0 && !refund.stripeTaxReversalId) {
        if (Date.now() - refund.createdAt > 23 * 3600000) fail('Cash tax reversal needs staff review after the safe retry window.', 409);
        const tickets = await Promise.all(refund.ticketIds.map((key: string) => this.tickets().doc(key).get()));
        if (tickets.some(t => !t.data()?.stripeTaxLineItemId)) fail('The original cash tax allocations are missing.', 409);
        const reversal = await this.stripe().tax.transactions.createReversal({ mode: 'partial', original_transaction: order.taxTransactionId, reference: `pluto-refund-tax-${refundId}`,
          line_items: tickets.map(t => ({ original_line_item: t.data()!.stripeTaxLineItemId, amount: -t.data()!.amount, amount_tax: -(t.data()!.taxAmount || 0), reference: t.id, quantity: 1 })) }, { idempotencyKey: `pluto-refund-tax-${refundId}` });
        if (reversal.livemode !== order.livemode || reversal.currency !== 'usd') fail('Tax reversal environment mismatch.', 409);
        await ref.update({ stripeTaxReversalId: reversal.id });
      }
      if (order.method === 'plan' && refund.amount > 0) await this.refundPlanOrder(refundId, refund, order);
      await this.finishRefund(refundId, 'succeeded'); return;
    }
    if (!order.paymentIntentId) fail('Payment reference is missing; staff review is required.', 409);
    if (!refund.stripeRefundId && Date.now() - refund.createdAt > 23 * 3600000) {
      const prior = await this.stripe().refunds.list({ payment_intent: order.paymentIntentId, limit: 100 });
      const recovered = prior.data.find(r => r.metadata?.pluto_refund_id === refundId);
      if (!recovered || prior.has_more) { await this.order(refund.orderId).update({ reviewReason: 'Refund creation outcome needs review before any further refund attempt.' }); return fail('The unresolved refund requires staff review.', 409); }
      await ref.update({ stripeRefundId: recovered.id }); refund.stripeRefundId = recovered.id;
    }
    const result = refund.stripeRefundId ? await this.stripe().refunds.retrieve(refund.stripeRefundId) : await this.stripe().refunds.create({ payment_intent: order.paymentIntentId, amount: refund.amount,
      metadata: { pluto_refund_id: refundId, pluto_order_id: refund.orderId } }, { idempotencyKey: `pluto-refund-${refundId}` });
    if (result.amount !== refund.amount || result.payment_intent !== order.paymentIntentId) fail('Refund does not match the approved request.', 409);
    // Provider idempotency does not serialize our workers. Never overwrite a
    // terminal local state after a slower copy of the same request returns.
    const unsettled = await this.db.runTransaction(async tx => {
      const current = (await tx.get(ref)).data();
      if (!current || ['succeeded', 'failed'].includes(current.status)) return false;
      if (current.stripeRefundId && current.stripeRefundId !== result.id) fail('Refund provider reference changed; staff review is required.', 409);
      tx.update(ref, { stripeRefundId: result.id, status: 'processing' });
      return true;
    });
    if (!unsettled) return;
    if (result.status === 'succeeded') await this.finishRefund(refundId, 'succeeded');
    else if (result.status === 'failed' || result.status === 'canceled') await this.finishRefund(refundId, 'failed');
  }
  async finishRefund(refundId: string, result: string) {
    await this.db.runTransaction(async tx => {
      const ref = this.db.collection('ticketingRefunds').doc(refundId), refund = (await tx.get(ref)).data();
      if (!refund || ['succeeded', 'failed'].includes(refund.status)) return;
      const orderRef = this.order(refund.orderId), order = (await tx.get(orderRef)).data() as Order;
      const event = (await tx.get(this.event(order.eventId))).data()!;
      const tickets = await Promise.all(refund.ticketIds.map((key: string) => tx.get(this.tickets().doc(key))));
      if (tickets.some(t => !t.exists || t.data()!.orderId !== refund.orderId || t.data()!.refundId !== refundId || t.data()!.status !== 'refund-pending')) fail('Refund ticket allocations need staff review.', 409);
      if (result === 'succeeded' && (order.refundedAmount || 0) + refund.amount > order.total) fail('Refund ledger exceeds the original order; staff review is required.', 409);
      const consumption: Record<string, number> = {};
      for (const ticket of tickets) {
        const t = ticket.data()!;
        const offer = (event.liveDraft || event.draft).offers.find((o: any) => o.id === t.offerId);
        if (!t.admission && event.status === 'published' && offer?.active && Date.now() < Date.parse(offer.salesEnd)) for (const [key, count] of Object.entries(t.pools)) consumption[key] = (consumption[key] || 0) + (count as number);
      }
      const pools = await Promise.all(Object.keys(consumption).map(key => tx.get(this.event(order.eventId).collection('pools').doc(key))));
      if (result === 'succeeded') {
        pools.forEach(pool => tx.update(pool.ref, { sold: Math.max(0, pool.data()!.sold - consumption[pool.id]) }));
        tickets.forEach(t => tx.update(t.ref, { status: 'refunded', refunded: true, version: t.data()!.version + 1 }));
        tx.update(orderRef, { refundedAmount: (order.refundedAmount || 0) + refund.amount, refundedTaxAmount: (order.refundedTaxAmount || 0) + (refund.taxAmount || 0),
          ...(refund.external && JSON.stringify([...(order as any).externalStripeRefundIds || []].sort()) === JSON.stringify([...refund.externalStripeRefundIds || []].sort()) ? { externalRefundAmount: 0, externalStripeRefundIds: [] } : {}),
          ...(refund.taxReviewRequired ? { reviewReason: 'Confirm Stripe Tax partial-refund reporting against the refunded ticket tax allocations.' } : {}) });
        tx.set(this.db.collection('ticketingEmailJobs').doc(`refund_${refundId}`), { type: 'refund', orderId: refund.orderId, to: order.email, amount: refund.amount, status: 'pending', attempts: 0, createdAt: Date.now() });
      } else tickets.forEach(t => { if (t.data()!.refundId === refundId) tx.update(t.ref, { status: 'valid', refundId: null }); });
      tx.update(ref, { status: result, completedAt: Date.now() });
    });
  }
  async reconcileRefunds(orderId: string, checkId?: string) {
    const order = (await this.order(orderId).get()).data() as Order;
    if (!order.paymentIntentId || order.method !== 'stripe') return;
    const refunds = await this.stripe().refunds.list({ payment_intent: order.paymentIntentId, limit: 100 });
    if (refunds.has_more) { await this.order(orderId).update({ reviewReason: 'Stripe refund history exceeds the automatic review limit.' }); return; }
    for (const refund of refunds.data) {
      const rid = refund.metadata?.pluto_refund_id;
      if (rid) {
        const local = (await this.db.collection('ticketingRefunds').doc(rid).get()).data();
        if (local?.orderId === orderId) await this.processRefund(rid);
      }
    }
    const records = await this.db.collection('ticketingRefunds').where('orderId', '==', orderId).get();
    const mapped = new Set(records.docs.flatMap(d => [...d.data().externalStripeRefundIds || [], ...(d.data().stripeRefundId ? [d.data().stripeRefundId] : [])]));
    let unmatched = 0;
    const unmatchedIds: string[] = [];
    for (const refund of refunds.data) {
      if (refund.status === 'succeeded' && !mapped.has(refund.id)) { unmatched += refund.amount; unmatchedIds.push(refund.id); }
    }
    if (order.issuanceWithheld) {
      // No tickets exist to map. Retain the provider-confirmed refund against the payment ledger.
      await this.db.runTransaction(async tx => {
        const ref = this.order(orderId), current = (await tx.get(ref)).data();
        if (!current?.issuanceWithheld || checkId && current.financialCheckId !== checkId) return;
        tx.update(ref, { externalRefundAmount: unmatched, externalStripeRefundIds: unmatchedIds });
      });
      return;
    }
    if (unmatched) {
      await this.db.runTransaction(async tx => {
        const ref = this.order(orderId), current = (await tx.get(ref)).data()!;
        if (checkId && current.financialCheckId !== checkId) return;
        tx.update(ref, { financialBlocked: true, financialCheckId: checkId || randomUUID() });
      });
      const tickets = await this.tickets().where('orderId', '==', orderId).get();
      const already = records.docs.filter(d => d.data().status === 'succeeded').reduce((n, d) => n + d.data().amount, 0);
      if (unmatched + already === order.total) {
        const valid = tickets.docs.filter(t => t.data().status === 'valid');
        if (valid.length) {
          const ref = this.db.collection('ticketingRefunds').doc(`external_${hash(unmatchedIds.sort().join(','))}`);
          await this.db.runTransaction(async tx => {
            if ((await tx.get(ref)).exists) return;
            const currentOrder = (await tx.get(this.order(orderId))).data()!;
            const currentRefunds = await tx.get(this.db.collection('ticketingRefunds').where('orderId', '==', orderId));
            const snapshots = await Promise.all(valid.map(t => tx.get(t.ref)));
            const selected = snapshots.filter(t => t.data()?.status === 'valid');
            const settled = currentRefunds.docs.filter(d => d.data().status === 'succeeded').reduce((n, d) => n + d.data().amount, 0);
            if (selected.reduce((n, t) => n + t.data()!.amount, 0) !== unmatched || settled + unmatched !== currentOrder.total || currentRefunds.docs.some(d => ['pending', 'processing'].includes(d.data().status))) {
              tx.update(this.order(orderId), { externalRefundAmount: unmatched, externalStripeRefundIds: unmatchedIds, reviewReason: currentOrder.disputeId ? 'Payment dispute requires staff review; a Dashboard refund also needs ticket mapping.' : 'A Dashboard refund needs ticket mapping.' });
              return;
            }
            tx.create(ref, { orderId, eventId: order.eventId, ticketIds: selected.map(t => t.id), amount: unmatched, taxAmount: selected.reduce((n, t) => n + (t.data()!.taxAmount || 0), 0), status: 'pending', external: true, externalStripeRefundIds: unmatchedIds, createdAt: Date.now() });
            snapshots.filter(t => t.data()?.status === 'valid').forEach(t => tx.update(t.ref, { status: 'refund-pending', refundId: ref.id }));
          });
          if ((await ref.get()).exists) await this.finishRefund(ref.id, 'succeeded');
        }
      } else await this.order(orderId).update({ reviewReason: (order as any).disputeId ? 'Payment dispute requires staff review; a Dashboard partial refund also needs ticket mapping.' : 'A Dashboard partial refund needs ticket mapping.', externalRefundAmount: unmatched, externalStripeRefundIds: unmatchedIds });
    }
  }
  protected override async paymentVerified(orderId: string, checkId: string) { await this.reconcileRefunds(orderId, checkId); }
  async mapExternalRefund(orderId: string, ticketIds: unknown, uid: string) {
    const order = (await this.order(orderId).get()).data() as Order | undefined;
    if (!order) fail('Order not found.', 404);
    await this.role(uid, order.eventId, ['refund']); await this.reconcileRefunds(orderId);
    if (!Array.isArray(ticketIds) || !ticketIds.length || ticketIds.length > 20 || new Set(ticketIds).size !== ticketIds.length) fail('Select tickets covered by the existing refund.');
    const ids = ticketIds.map(id);
    const refundId = await this.db.runTransaction(async tx => {
      const latest = (await tx.get(this.order(orderId))).data()!;
      if (!latest.externalRefundAmount || !latest.externalStripeRefundIds?.length) fail('No unmapped Dashboard refund remains.', 409);
      const tickets = await Promise.all(ids.map(key => tx.get(this.tickets().doc(key))));
      if (tickets.some(t => !t.exists || t.data()!.orderId !== orderId || t.data()!.status !== 'valid')) fail('Selected tickets are not eligible for refund mapping.', 409);
      if (tickets.reduce((n, t) => n + t.data()!.amount, 0) !== latest.externalRefundAmount) fail('Selected ticket amounts must exactly match the existing Dashboard refund. Amounts that do not cover whole tickets require manual support.', 409);
      const ref = this.db.collection('ticketingRefunds').doc(`external_${hash([...latest.externalStripeRefundIds].sort().join(','))}`);
      if ((await tx.get(ref)).exists) return ref.id;
      tx.create(ref, { orderId, eventId: order.eventId, ticketIds: ids, amount: latest.externalRefundAmount, taxAmount: tickets.reduce((n, t) => n + (t.data()!.taxAmount || 0), 0), status: 'pending', external: true, externalStripeRefundIds: latest.externalStripeRefundIds, approvedBy: uid, createdAt: Date.now(), taxReviewRequired: order.tax.mode === 'automatic' && (order.taxAmount || 0) > 0 });
      tickets.forEach(t => tx.update(t.ref, { status: 'refund-pending', refundId: ref.id }));
      tx.update(this.order(orderId), { externalRefundAmount: 0, externalStripeRefundIds: [], reviewReason: latest.disputeId ? 'Payment dispute requires staff review.' : '' });
      tx.create(this.event(order.eventId).collection('audit').doc(), { action: 'dashboard-refund-mapped', uid, orderId, refundId: ref.id, at: Date.now() });
      return ref.id;
    });
    await this.finishRefund(refundId, 'succeeded'); await this.verifySession(orderId); return { mapped: true };
  }
  private async financialOrder(intent: Stripe.PaymentIntent, charge?: Stripe.Charge) {
    const metadataId = intent.metadata?.pluto_order_id || charge?.metadata?.pluto_order_id;
    const linked = (await this.db.collection('ticketingOrders').where('paymentIntentId', '==', intent.id).limit(1).get()).docs[0]?.id;
    const orderId = metadataId || linked;
    if (!orderId) return ''; // An unrelated payment in the same Stripe account.
    await this.db.runTransaction(async tx => {
      const ref = this.order(orderId), order = (await tx.get(ref)).data() as Order | undefined;
      if (!order) fail('Relevant payment has no order yet; retry reconciliation.', 409);
      if (order.method !== 'stripe' || intent.livemode !== order.livemode || intent.currency !== order.currency || intent.amount !== order.total ||
        (linked && linked !== orderId) || (order.paymentIntentId && order.paymentIntentId !== intent.id) ||
        (intent.metadata?.pluto_event_id && intent.metadata.pluto_event_id !== order.eventId) ||
        (charge && (charge.livemode !== order.livemode || charge.currency !== order.currency || charge.amount !== order.total)) ||
        (charge?.metadata?.pluto_order_id && charge.metadata.pluto_order_id !== orderId)) fail('Provider ownership does not match the reserved order.', 409);
      tx.update(ref, { paymentIntentId: intent.id, financialBlocked: true, financialCheckId: randomUUID(), nextFinancialCheckAt: Date.now() });
    });
    return orderId;
  }
  async processWebhook(inboxId: string) {
    const ref = this.db.collection('ticketingWebhookInbox').doc(id(inboxId)), entry = (await ref.get()).data();
    if (!entry || ['done', 'ignored'].includes(entry.status)) return;
    try {
      if (entry.livemode !== isLive()) fail('Webhook environment mismatch.', 409);
      let orderId = '';
      if (entry.type.startsWith('checkout.session.')) {
        const session = await this.stripe().checkout.sessions.retrieve(entry.objectId); orderId = session.metadata?.pluto_order_id || '';
        if (orderId) await this.verifySession(orderId, entry.objectId);
      } else if (entry.type.startsWith('payment_intent.')) {
        const intent = await this.stripe().paymentIntents.retrieve(entry.objectId);
        orderId = await this.financialOrder(intent);
        if (orderId && !await this.verifySession(orderId)) fail('Payment checkout linkage is not available yet.', 409);
      } else if (entry.type.startsWith('refund.') || entry.type === 'charge.refunded' || entry.type.startsWith('charge.dispute.')) {
        const object = entry.type.startsWith('refund.') ? await this.stripe().refunds.retrieve(entry.objectId) : entry.type.startsWith('charge.dispute.') ? await this.stripe().disputes.retrieve(entry.objectId) : await this.stripe().charges.retrieve(entry.objectId);
        const chargeId = entry.type === 'charge.refunded' ? object.id : 'charge' in object ? typeof object.charge === 'string' ? object.charge : object.charge?.id : '';
        const charge = chargeId ? await this.stripe().charges.retrieve(chargeId) : undefined;
        const payment = object.payment_intent || charge?.payment_intent;
        const pi = typeof payment === 'string' ? payment : payment?.id;
        if (!pi) {
          if (object.metadata?.pluto_order_id || charge?.metadata?.pluto_order_id) fail('Relevant financial event has no verifiable payment reference.', 409);
        } else {
          orderId = await this.financialOrder(await this.stripe().paymentIntents.retrieve(pi), charge);
          if (orderId && !await this.verifySession(orderId)) fail('Payment checkout linkage is not available yet.', 409);
        }
      }
      const planId = orderId ? '' : await this.planWebhook(entry.type, entry.objectId);
      await ref.update({ status: orderId || planId ? 'done' : 'ignored', ...(orderId || planId ? {} : { ignoredReason: 'No authoritative Pluto payment ownership.' }), completedAt: Date.now(), orderId, planId, deleteAfter: Timestamp.fromMillis(Date.now() + 90 * 86400000) });
    } catch (error: any) {
      await this.db.runTransaction(async tx => {
        const current = (await tx.get(ref)).data();
        if (!current || ['done', 'ignored'].includes(current.status)) return;
        tx.update(ref, { status: 'pending', deleteAfter: FieldValue.delete(), attempts: (current.attempts || 0) + 1,
          lastError: error instanceof Error ? error.name : 'unavailable', retryAt: Date.now() + Math.min(3600000, 1000 * 2 ** Math.min(current.attempts || 0, 12)) });
      });
      throw error;
    }
  }
  async emailJob(jobId: string) {
    jobId = emailJobId(jobId);
    const ref = this.db.collection('ticketingEmailJobs').doc(jobId);
    const job = await this.db.runTransaction(async tx => {
      const d = (await tx.get(ref)).data();
      if (!d || ['sent', 'review', 'cancelled'].includes(d.status) || (d.leaseUntil || 0) > Date.now() || (d.retryAt || 0) > Date.now()) return null;
      if (d.firstDeliveryAt && Date.now() - d.firstDeliveryAt > 23 * 3600000) { tx.update(ref, { status: 'review', lastError: 'Email delivery outcome needs review after the provider idempotency window.' }); return null; }
      tx.update(ref, { leaseUntil: Date.now() + 120000, attempts: (d.attempts || 0) + 1 }); return d;
    });
    if (!job) return;
    const stopExpired = async () => {
      if (!await this.campaignDeadlinePassed(job)) return false;
      await ref.update({ status: job.firstDeliveryAt ? 'review' : 'cancelled', leaseUntil: 0,
        ...(job.firstDeliveryAt ? {} : { emailPayload: null }),
        lastError: job.firstDeliveryAt ? 'Notice expired after an uncertain provider attempt. Check its original provider outcome; do not resend.' : 'Notice expired before delivery.' });
      return true;
    };
    let providerRetryAt = 0;
    try {
      if (await stopExpired()) return;
      const currentOrder = job.orderId ? (await this.order(job.orderId).get()).data() : null;
      if (job.accountDeletedAt || !job.to || currentOrder?.accountDeletedAt && job.type !== 'transfer') {
        await ref.update({ status: 'cancelled', to: '', leaseUntil: 0, token: null, code: null, emailPayload: null }); return;
      }
      if (currentOrder && job.type !== 'transfer' && job.to !== currentOrder.email) {
        await ref.update({ status: 'cancelled', leaseUntil: 0, token: null, emailPayload: null, lastError: 'Recipient was corrected. Send a new access link to the current contact.' }); return;
      }
      let payload: { from: string; to: string[]; subject: string; text: string; html?: string } | undefined = job.emailPayload;
      if (['campaign', 'waitlist-offer', 'checkout-expired'].includes(job.type)) {
        const eligible = await this.engagementEmail(job);
        if (!eligible) { await ref.update({ status: 'cancelled', leaseUntil: 0, token: null, emailPayload: null }); return; }
        if (!payload || !job.firstDeliveryAt) { payload = eligible; await ref.update({ emailPayload: payload }); }
      }
      if (['rsvp-verification', 'waitlist-verification'].includes(job.type)) {
        const proof = (await this.db.collection('ticketingRsvpVerification').doc(job.verificationId).get()).data();
        if (!proof || proof.used || proof.expiresAt <= Date.now()) { await ref.update({ status: 'cancelled', leaseUntil: 0, code: null, emailPayload: null }); return; }
        if (!payload) {
          const event = (await this.event(job.eventId).get()).data(), draft = event?.liveDraft || event?.draft;
          payload = { from: process.env.TICKETING_EMAIL_FROM || 'Pluto Events <tickets@pluto.events>', to: [job.to], ...renderTicketingEmail({ kind: job.type,
            order: { eventTitle: job.eventTitle, total: 0, currency: 'usd', units: [] }, orderId: '', note: job.code, baseUrl: deploymentConfig().baseUrl,
            actionUrl: `${deploymentConfig().baseUrl}/events/${draft.slug}`, staging: deploymentConfig().environment === 'staging' }) };
          await ref.update({ emailPayload: payload });
        }
      }
      if (!payload) {
        const order = (await this.order(job.orderId).get()).data() as Order;
        if (!order) fail('Email order is not available.', 503);
        const config = deploymentConfig(), ticketsUrl = `${config.baseUrl}/app/tickets`;
        let kind: EmailKind = 'receipt', actionUrl = ticketsUrl;
        if (job.type === 'recovery' || job.type === 'transfer') {
          kind = job.type;
          actionUrl += `#${kind}=${job.token}`;
        } else if (job.type === 'refund') kind = 'refund';
        else {
          // Email grants financial order access only to the original payer; transferred QR credentials are filtered in view().
          const token = job.token || secret(), recoveryRef = this.db.collection('ticketingRecovery').doc(hash(token));
          if (!job.token) await ref.update({ token });
          await this.db.runTransaction(async tx => { if (!(await tx.get(recoveryRef)).exists) tx.create(recoveryRef, { orderId: job.orderId, accessRevision: (order as any).accessRevision || 0, ...expiringGrant(Date.now() + 30 * 86400000), used: false }); });
          actionUrl += `#recovery=${token}`;
          if (order.method === 'rsvp') kind = job.type === 'rsvp-pending' ? 'rsvp-pending' : job.type === 'rsvp-declined' ? 'rsvp-declined' : 'rsvp-confirmed';
        }
        const input: TicketingEmailInput = { kind, order, orderId: job.orderId, actionUrl, baseUrl: config.baseUrl, amount: job.amount, note: job.note, staging: config.environment === 'staging' };
        if (!job.firstDeliveryAt) input.event = (await this.db.collection('publishedEvents').doc(order.eventId).get()).data() as TicketingEmailInput['event'];
        payload = { from: process.env.TICKETING_EMAIL_FROM || 'Pluto Events <tickets@pluto.events>', to: [job.to],
          ...(job.firstDeliveryAt ? legacyTicketingEmail(input) : renderTicketingEmail(input)) };
        // Snapshot before the first provider attempt: event edits / refunds must
        // never change a retry's payload under the same Resend idempotency key.
        await ref.update({ emailPayload: payload });
      }
      const key = resendKey.value(); if (!key) fail('Email delivery is not configured yet.', 503);
      // Coordinate triggers, scheduled recovery and manual retries. A modest
      // two-per-second ceiling also leaves room for other Resend account use.
      const slotRef = this.db.collection('ticketingWorkerCursors').doc('email-provider');
      const slot = await this.db.runTransaction(async tx => {
        const nextAt = Math.max(Date.now(), (await tx.get(slotRef)).data()?.nextAt || 0);
        if (nextAt > Date.now() + 5000) return null;
        tx.set(slotRef, { nextAt: nextAt + 500 }); return nextAt;
      });
      if (slot === null) { await ref.update({ leaseUntil: 0, retryAt: Date.now() + 10000 }); return; }
      if (slot > Date.now()) await sleep(slot - Date.now());
      if (await stopExpired()) return;
      if (!job.firstDeliveryAt) await ref.update({ firstDeliveryAt: Date.now() });
      const result = await fetch('https://api.resend.com/emails', { method: 'POST', headers: { Authorization: `Bearer ${key}`, 'Content-Type': 'application/json', 'Idempotency-Key': `pluto-${jobId}` }, body: JSON.stringify({ from: payload.from, to: payload.to, subject: payload.subject, text: payload.text, ...(payload.html ? { html: payload.html } : {}) }), signal: AbortSignal.timeout(20000) });
      if (!result.ok) {
        const retryAfter = Number(result.headers?.get('retry-after'));
        if (Number.isFinite(retryAfter) && retryAfter > 0) providerRetryAt = Date.now() + Math.min(86400, retryAfter) * 1000;
        fail('Email provider could not confirm delivery.', 503);
      }
      const delivered = await result.json() as { id?: string };
      if (!delivered.id) fail('Email provider returned no message reference.', 503);
      await this.db.runTransaction(async tx => {
        const latest = (await tx.get(ref)).data()!;
        tx.update(ref, { status: 'sent', sentAt: Date.now(), providerMessageId: delivered.id, deliveryStatus: latest.deliveryStatus || 'sent', leaseUntil: 0, token: null, code: null, emailPayload: null });
      });
      await applyDelivery(this.db, jobId, delivered.id);
    } catch (error: any) {
      await this.db.runTransaction(async tx => {
        const latest = (await tx.get(ref)).data();
        if (!latest || ['sent', 'cancelled', 'review'].includes(latest.status)) return;
        tx.update(ref, { leaseUntil: 0, status: 'pending', retryAt: Math.max(providerRetryAt, Date.now() + Math.min(3600000, 1000 * 2 ** Math.min(job.attempts || 0, 12))), lastError: error instanceof TicketingError ? error.message : error.name || 'unavailable' });
      });
    }
  }
  async requestMaintenance() {
    const batch = this.db.batch(), requestId = randomUUID();
    for (const lane of ['payments', 'communications', 'emails'])
      batch.create(this.db.collection('ticketingRecoveryRequests').doc(`${requestId}_${lane}`), { lane, status: 'pending', requestedAt: Date.now() });
    await batch.commit();
    return { queued: true };
  }
  async processRecoveryRequest(requestId: string) {
    const ref = this.db.collection('ticketingRecoveryRequests').doc(id(requestId)), request = (await ref.get()).data();
    if (!request || request.status === 'done') return;
    if (request.lane === 'checkout-closure') {
      await this.processCheckoutClosure(ref);
      return;
    }
    if (!['payments', 'communications', 'emails'].includes(request.lane)) throw new Error('Invalid recovery lane.');
    const result = await this.maintenance(request.lane);
    // Eventarc retries a busy lane instead of silently consuming the request.
    if (result.busy || result.errors) throw new Error('Requested recovery has not completed; retry.');
    await ref.update({ status: 'done', completedAt: Date.now(), deleteAfter: Timestamp.fromMillis(Date.now() + 7 * 86400000) });
  }
  private async processCheckoutClosure(ref: FirebaseFirestore.DocumentReference) {
    const budget = this.workBudget();
    while (budget.available) {
      const request = (await ref.get()).data();
      if (!request || request.status === 'done') return;
      let query = this.db.collection('ticketingOrders').where('eventId', '==', id(request.eventId))
        .where('method', '==', 'stripe').where('status', 'in', pendingCheckoutStatuses).orderBy(FieldPath.documentId()).limit(12);
      if (request.after) query = query.startAfter(request.after);
      const page = await query.get();
      await Promise.all(page.docs.filter(doc => doc.data().total > 0 && (doc.data().saleGeneration || 0) < request.saleGeneration)
        .map(doc => this.closeWithRetry(doc.id)));
      const done = page.size < 12;
      const advanced = await this.db.runTransaction(async tx => {
        const latest = (await tx.get(ref)).data();
        if (!latest || latest.status === 'done') return true;
        if (latest.after !== request.after) return false;
        tx.update(ref, done ? { status: 'done', completedAt: Date.now(), deleteAfter: Timestamp.fromMillis(Date.now() + 7 * 86400000) }
          : { after: page.docs[page.size - 1].id });
        return true;
      });
      if (done && advanced) return;
    }
    throw new Error('Checkout closure will resume on the next delivery.');
  }
  private async closeWithRetry(orderId: string) {
    let status: string | undefined;
    try { status = await this.closeCheckout(orderId); }
    catch (error) { await this.workerFailure(this.order(orderId), 'checkout-closure', error); }
    if (status && !pendingCheckoutStatuses.includes(status)) return;
    await this.db.runTransaction(async tx => {
      const ref = this.order(orderId), order = (await tx.get(ref)).data();
      if (order && pendingCheckoutStatuses.includes(order.status)) tx.update(ref, { nextCheckoutCloseAt: Date.now() + 60_000 });
    });
  }
  async expireDueCheckouts() {
    const budget = this.workBudget();
    const due = this.db.collection('ticketingOrders').where('status', 'in', pendingCheckoutStatuses)
      .where('nextCheckoutCloseAt', '<=', Date.now()).orderBy('nextCheckoutCloseAt').limit(20);
    for (let page = 0; page < 5 && budget.available; page++) {
      const batch = await due.get();
      await Promise.all(batch.docs.map(doc => this.closeWithRetry(doc.id)));
      if (batch.size < 20) return;
    }
  }
  async maintenance(lane?: MaintenanceLane) {
    if (!lane) {
      // Manual recovery retains one entry point, but no slow dependency holds
      // another lane hostage. Each lane has its own lease and health record.
      const results = await Promise.allSettled((['payments', 'communications', 'emails'] as const).map(value => this.maintenance(value)));
      const summary: Record<string, number> = { errors: 0 };
      for (const result of results) if (result.status === 'fulfilled') for (const [key, value] of Object.entries(result.value)) summary[key] = (summary[key] || 0) + value;
      else summary.errors++;
      await this.refreshHealth();
      return summary;
    }
    const heartbeat = this.db.collection('ticketingHealth').doc(lane === 'payments' ? 'maintenance' : `maintenance-${lane}`), leaseId = randomUUID();
    const claimed = await this.db.runTransaction(async tx => {
      const state = (await tx.get(heartbeat)).data();
      if (state?.leaseUntil > Date.now()) return false;
      tx.set(heartbeat, { startedAt: Date.now(), leaseId, leaseUntil: Date.now() + 600000, splitWorkers: true }, { merge: true }); return true;
    });
    if (!claimed) return { errors: 0, busy: 1 };
    try {
      const summary = await this.maintenancePass(lane);
      await this.db.runTransaction(async tx => { if ((await tx.get(heartbeat)).data()?.leaseId === leaseId) tx.set(heartbeat, { completedAt: Date.now(), summary, failedAt: null, leaseUntil: 0 }, { merge: true }); });
      if (summary.errors) await this.refreshHealth();
      return summary;
    } catch (error) {
      await this.db.runTransaction(async tx => { if ((await tx.get(heartbeat)).data()?.leaseId === leaseId) tx.set(heartbeat, { failedAt: Date.now(), leaseUntil: 0 }, { merge: true }); });
      logError('Ticketing maintenance failed', { event: 'ticketing-maintenance-failed', lane }); throw error;
    }
  }
  workBudget() { return new WorkBudget(); }
  private async maintenancePass(lane: MaintenanceLane) {
    const summary: Record<string, number> = { orders: 0, refunds: 0, webhooks: 0, emails: 0, errors: 0, deferred: 0 };
    const batch = async (collection: string, statuses: string[], size: number, kind: string, key: string, action: (doc: FirebaseFirestore.QueryDocumentSnapshot) => Promise<void>) => {
      const result = await processBatch(this.db, collection, statuses, size, async doc => {
        try { await action(doc); summary[key]++; }
        catch (error) { summary.errors++; await this.workerFailure(doc.ref, kind, error); }
      }, this.workBudget());
      if (result.deferred) summary.deferred++;
    };
    const phases: (() => Promise<unknown>)[] = lane === 'payments' ? [
      () => batch('ticketingOrders', ['provisioning', 'open', 'processing'], 200, 'order', 'orders', async doc => {
        const order = doc.data() as Order;
        if (order.method !== 'stripe' || order.total === 0) { await this.fulfillNonCard(doc.id, order); }
        else {
          const event = (await this.event(order.eventId).get()).data();
          if (order.expiresAt <= Date.now() || saleClosed(order, event)) { await this.closeCheckout(doc.id); return; }
          if (!order.sessionId) await this.provision(doc.id, order);
          await this.verifySession(doc.id);
        }
      }),
      async () => {
        await this.seedFinancialSchedule();
        const result = await this.reconcileDueOrders();
        summary.orders += result.processed; summary.errors += result.errors;
        if (result.deferred) summary.deferred++;
      },
      async () => { const result = await this.planMaintenance(this.workBudget()); summary.plans = result.plans; summary.errors += result.planErrors; },
      () => batch('ticketingRefunds', ['pending', 'processing'], 100, 'refund', 'refunds', async doc => { if (doc.data().external) await this.finishRefund(doc.id, 'succeeded'); else await this.processRefund(doc.id); }),
      () => batch('ticketingWebhookInbox', ['pending'], 100, 'webhook', 'webhooks', async doc => { if ((doc.data().retryAt || 0) <= Date.now()) await this.processWebhook(doc.id); }),
    ] : lane === 'emails' ? [
      () => batch('ticketingEmailJobs', ['pending'], 100, 'email', 'emails', doc => this.emailJob(doc.id)),
    ] : [
      // Firestore TTL removes expired native handoffs. Access still checks the
      // deadline synchronously; asynchronous cleanup never grants access.
      async () => { const result = await financialRecovery(this.db, this.workBudget()); summary.financialRecoveries = result.processed; },
      async () => { summary.waitlists = await this.waitlistMaintenance(this.workBudget()); },
      async () => { summary.campaigns = await this.communicationMaintenance(this.workBudget()); },
      async () => { const result = await this.campaignRecovery(this.workBudget()); summary.campaignRecoveries = result.processed; if (result.deferred) summary.deferred++; },
      async () => { summary.checkoutFollowups = await this.checkoutFollowupMaintenance(this.workBudget()); },
    ];
    // Budgets are independent and concurrent, not cumulative. Leave ample room
    // in the 540-second function for an in-flight SDK call to finish safely.
    const results = await Promise.allSettled(phases.map(phase => phase()));
    for (const result of results) if (result.status === 'rejected') { summary.errors++; logWarning('Ticketing recovery phase failed', { event: 'ticketing-worker-failed', lane, error: result.reason instanceof Error ? result.reason.name : 'Unavailable' }); }
    return summary;
  }
  private async workerFailure(ref: FirebaseFirestore.DocumentReference, kind: string, error: unknown) {
    await ref.update({ lastWorkerError: error instanceof TicketingError ? error.message : error instanceof Error ? error.name : 'Unavailable', lastWorkerErrorAt: Date.now() });
    logWarning('Ticketing worker failed', { event: 'ticketing-worker-failed', kind, recordId: ref.id });
  }
  async seedFinancialSchedule() {
    // One bounded migration for already-paid orders, not a recurring scan of
    // purchase history. Persist the cursor only after the whole page succeeds.
    const ref = this.db.collection('ticketingWorkerCursors').doc('financial-schedule-v1'), state = (await ref.get()).data();
    if (state?.done) return;
    if (state?.initialComplete && state.verifyAfter > Date.now()) return;
    let query = this.db.collection('ticketingOrders').where('status', '==', 'paid').orderBy(FieldPath.documentId()).limit(100);
    if (state?.after) query = query.startAfter(state.after);
    const page = await query.get();
    for (const doc of page.docs) {
      if (doc.data().method !== 'stripe' || !(doc.data().total > 0) || Number.isFinite(doc.data().nextFinancialCheckAt)) continue;
      await this.db.runTransaction(async tx => {
        const order = (await tx.get(doc.ref)).data();
        if (order?.status === 'paid' && order.method === 'stripe' && order.total > 0 && !Number.isFinite(order.nextFinancialCheckAt))
          tx.update(doc.ref, { nextFinancialCheckAt: Date.now() });
      });
    }
    // One final pass after old 540-second runtimes have drained catches payments
    // completed by the previous revision during the coordinated rollout.
    const end = page.size < 100;
    await ref.set({ after: end ? '' : page.docs.at(-1)!.id, done: end && !!state?.initialComplete,
      initialComplete: !!state?.initialComplete || end,
      verifyAfter: state?.verifyAfter || (end ? Date.now() + 20 * 60000 : 0), updatedAt: Date.now() });
  }
  async reconcileDueOrders(budget = this.workBudget()) {
    const now = Date.now(), page = await this.db.collection('ticketingOrders').where('status', '==', 'paid')
      .where('nextFinancialCheckAt', '<=', now).orderBy('nextFinancialCheckAt').limit(100).get();
    let processed = 0, errors = 0;
    for (const doc of page.docs) {
      if (!budget.available) break;
      try {
        if (doc.data().method === 'stripe' && doc.data().total > 0) {
          if (!await this.verifySession(doc.id)) throw new Error('Paid order has no checkout session.');
        } else await doc.ref.update({ nextFinancialCheckAt: now + 7 * 86400000 });
      } catch (error) {
        errors++; await this.workerFailure(doc.ref, 'order', error);
        // Do not postpone a concurrent successful verifier or newer webhook.
        await this.db.runTransaction(async tx => {
          if ((await tx.get(doc.ref)).data()?.nextFinancialCheckAt === doc.data().nextFinancialCheckAt)
            tx.update(doc.ref, { nextFinancialCheckAt: Date.now() + 5 * 60000 });
        });
      }
      processed++;
    }
    return { processed, errors, deferred: processed < page.size || page.size === 100 };
  }
  async refreshHealth() {
    return await refreshHealthSnapshot(this.db, true) || fail('Health audit is already in progress. Try again shortly.', 503);
  }
  async health(uid: string, refresh = false) {
    await this.admin(uid);
    const cached = (await this.db.collection('ticketingHealth').doc('latest').get()).data();
    return refresh || !cached || Date.now() - cached.checkedAt > 10 * 60000 || Date.now() - (cached.maintenance?.completedAt || 0) > 15 * 60000 ? this.refreshHealth() : cached;
  }
  async retryHealth(raw: any, uid: string) {
    await this.admin(uid);
    const kind = text(raw.kind, 'job type', 30), key = kind === 'email' ? emailJobId(raw.jobId) : id(raw.jobId);
    if (kind === 'webhook') await this.processWebhook(key);
    else if (kind === 'refund') {
      const refund = (await this.db.collection('ticketingRefunds').doc(key).get()).data();
      if (refund?.external) await this.finishRefund(key, 'succeeded'); else await this.processRefund(key);
    }
    else if (kind === 'email') {
      const ref = this.db.collection('ticketingEmailJobs').doc(key);
      await this.db.runTransaction(async tx => {
        const job = (await tx.get(ref)).data();
        if (!job || job.status !== 'pending' || job.firstDeliveryAt && Date.now() - job.firstDeliveryAt > 23 * 3600000) fail('Do not retry an uncertain email. Review the provider outcome and send a new access link if needed.', 409);
        if ((job.leaseUntil || 0) > Date.now()) fail('This email is already being processed.', 409);
        tx.update(ref, { retryAt: 0 });
      });
      await this.emailJob(key);
    } else fail('Use the order detail view to resolve this alert.');
    await this.db.collection('ticketingHealthAudit').add({ action: 'health-retry', kind, jobId: key, uid, at: Date.now() });
    return this.refreshHealth();
  }
  async pendingBatch(collection: string, statuses: string[], size: number) {
    const cursor = this.db.collection('ticketingWorkerCursors').doc(`${collection}_${[...statuses].sort().join('_')}`), state = (await cursor.get()).data();
    const query = this.db.collection(collection).where('status', statuses.length === 1 ? '==' : 'in', statuses.length === 1 ? statuses[0] : statuses).orderBy(FieldPath.documentId()).limit(size);
    let batch = await (state?.after ? query.startAfter(state.after) : query).get();
    if (batch.empty && state?.after) batch = await query.get();
    await cursor.set({ after: batch.size === size ? batch.docs[batch.docs.length - 1].id : '', updatedAt: Date.now() });
    return batch;
  }
}
