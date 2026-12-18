import { isWalkInEvent } from './admission';
import { getFirestore, Timestamp, type Firestore, type Transaction } from 'firebase-admin/firestore';
import { getAuth, type DecodedIdToken } from 'firebase-admin/auth';
import { getStorage } from 'firebase-admin/storage';
import sharp from 'sharp';
import { randomUUID } from 'node:crypto';
import { allMedia, fail, hash, id, integer, publicEvent, text, validateDraft, type EventDraft } from './domain';
import { baseUrl, isLive } from './config';
import { storageBucket } from '../deployment-config';
import { financialSummary } from './financial-projection';
import { publicationNotice } from './event-notice';

export class Catalog {
  constructor(public db: Firestore = getFirestore()) {}
  event(eventId: string) { return this.db.collection('ticketingEvents').doc(id(eventId)); }
  async actor(token: string, optional = false): Promise<DecodedIdToken | null> {
    if (!token && optional) return null;
    let actor: DecodedIdToken;
    try { actor = await getAuth().verifyIdToken(token, true); } catch { return fail('Sign in to continue.', 401); }
    if ((await this.db.collection('accountDeletionRequests').doc(actor.uid).get()).exists) fail('Account deletion is in progress.', 401, 'account-deleting');
    return actor;
  }
  protected async activeAccount(tx: Transaction, actor: { uid: string } | null | undefined) {
    if (actor && (await tx.get(this.db.collection('accountDeletionRequests').doc(actor.uid))).exists)
      fail('Account deletion is in progress.', 403, 'account-deleting');
  }
  async role(uid: string, eventId: string, roles = ['manager']) {
    if ((await this.db.collection('adminUsers').doc(uid).get()).exists) return;
    const scope = (await this.db.collection('ticketingStaff').doc(`${id(eventId)}_${uid}`).get()).data();
    if (!scope || !roles.some(role => scope.roles?.includes(role))) fail('This account does not have access to this event.', 403);
  }
  async admin(uid: string) { if (!(await this.db.collection('adminUsers').doc(uid).get()).exists) fail('Administrator access is required.', 403); }
  async rateLimit(identity: string, lane: string, limit = 120, windowMs = 3600000, shards = 1) {
    const bucket = Math.floor(Date.now() / windowMs), shard = shards === 1 ? 0 : parseInt(hash(randomUUID()).slice(0, 8), 16) % shards;
    const ref = this.db.collection('ticketingRateLimits').doc(hash(`${windowMs}:${bucket}:${lane}:${identity}:${shard}`));
    await this.db.runTransaction(async tx => {
      const count = (await tx.get(ref)).data()?.count || 0;
      if (count >= Math.ceil(limit / shards)) fail('Too many requests. Please try again later.', 429, 'rate-limited');
      tx.set(ref, { count: count + 1, expiresAt: Timestamp.fromMillis((bucket + 2) * windowMs) });
    });
  }
  async list(uid: string, includeRevenue = false) {
    const admin = (await this.db.collection('adminUsers').doc(uid).get()).exists;
    const scopes = admin ? [] : (await this.db.collection('ticketingStaff').where('uid', '==', uid).get()).docs.map(d => d.data());
    const snapshot = admin ? await this.db.collection('ticketingEvents').get() : null;
    const events = snapshot ? snapshot.docs : (await Promise.all(scopes.map(s => this.event(s.eventId).get()))).filter(d => d.exists);
    return { admin, events: await Promise.all(events.map(async d => { const e = d.data()!, roles = admin ? ['manager', 'cash', 'refund', 'admission'] : scopes.find(s => s.eventId === d.id)?.roles || [];
      const financial = includeRevenue && roles.some((r: string) => ['manager', 'cash', 'refund'].includes(r));
      const summary = financial ? await financialSummary(this.db, d.id, e.draft.timezone, 14) : null;
      return { id: d.id, title: e.draft.title, slug: e.draft.slug, publishedSlug: e.status !== 'draft' ? e.publishedSlug || '' : '', startAt: e.draft.startAt, endAt: (e.status === 'published' ? e.liveDraft || e.draft : e.draft).endAt, city: e.draft.city, region: e.draft.region, timezone: e.draft.timezone, flyer: !!e.draft.flyer?.assetId,
        ...(financial ? { revenue: { ...summary!.revenue, ready: summary!.ready, updatedAt: summary!.updatedAt } } : {}), registrationMode: (e.liveDraft || e.draft).registrationMode || 'tickets', status: e.status, revision: e.revision, roles }; })) };
  }
  async cardFlyer(eventId: string, uid: string) {
    await this.role(uid, eventId, ['manager', 'cash', 'refund', 'admission', 'promoter']);
    const event = (await this.event(eventId).get()).data(), assetId = event?.draft.flyer?.assetId;
    if (!assetId) fail('Event flyer not found.', 404);
    const media = (await this.event(eventId).collection('media').doc(id(assetId)).get()).data();
    if (!media) fail('Event flyer not found.', 404);
    return (await getStorage().bucket(storageBucket('ticketing')).file(media.path).download())[0];
  }
  async get(eventId: string, uid: string) { await this.role(uid, eventId); const s = await this.event(eventId).get(); if (!s.exists) fail('Event not found.', 404); return { id: s.id, ...s.data() }; }
  async preparePublication(_eventId: string, draft: EventDraft): Promise<EventDraft> { return draft; }
  async save(eventId: string, raw: any, expectedRevision: unknown, uid: string, ticketingOnly = false) {
    const ref = this.event(eventId), revision = integer(expectedRevision, 'revision'), before = (await ref.get()).data();
    if (!before) await this.admin(uid); else await this.role(uid, eventId);
    if ((before?.revision || 0) !== revision) fail('Another editor saved this event. Reload before saving.', 409);
    if (ticketingOnly && !before) fail('Create the event in Event Studio first.', 404);
    if (!raw || typeof raw !== 'object') fail('Missing event settings.');
    const fields = ['registrationMode', 'doorPrice', 'admissionNotes', 'offers', 'pools', 'promos', 'tax', 'remindersEnabled', 'waitlistEnabled', 'waitlistOfferMinutes', 'paymentPlan'];
    const settings = Object.fromEntries(fields.filter(key => Object.prototype.hasOwnProperty.call(raw, key)).map(key => [key, raw[key]]));
    const mergeSettings = (source: EventDraft) => validateDraft({ ...source, ...settings,
      ...(isWalkInEvent(settings.registrationMode) ? { venueVisibility: 'public', venueRevealScheduled: false, venueRevealAt: null } : {}) });
    let draft = ticketingOnly ? mergeSettings(before!.draft) : validateDraft(raw);
    const liveDraft = ticketingOnly && before?.status === 'published' ? await this.preparePublication(eventId, mergeSettings(before.liveDraft || before.draft)) : null;
    if (liveDraft) draft = validateDraft({ ...draft, tax: liveDraft.tax, offers: liveDraft.offers });
    if (liveDraft) await this.validatePublication(eventId, liveDraft, revision + 1);
    const published = liveDraft || before?.liveDraft;
    const hasUnpublishedChanges = !published || JSON.stringify(draft) !== JSON.stringify(validateDraft(published));
    await this.db.runTransaction(async tx => {
      const old = (await tx.get(ref)).data();
      if ((old?.revision || 0) !== revision) fail('Another editor saved this event. Reload before saving.', 409);
      if (ticketingOnly && (old?.status !== before?.status || JSON.stringify(old?.liveDraft) !== JSON.stringify(before?.liveDraft))) fail('Publication changed. Reload before saving ticket settings.', 409);
      const poolSnapshots = await Promise.all(draft.pools.map(p => tx.get(ref.collection('pools').doc(p.id))));
      const promoSnapshots = await Promise.all(draft.promos.map(p => tx.get(ref.collection('promos').doc(p.code))));
      draft.pools.forEach((p, i) => { const counts = poolSnapshots[i].data() || { held: 0, sold: 0 }; if (p.capacity < counts.held + counts.sold) fail('Capacity cannot be below sold and reserved inventory.', 409); });
      draft.promos.forEach((p, i) => { const counts = promoSnapshots[i].data() || { held: 0, used: 0 }; if (p.limit < counts.held + counts.used) fail('Promotion limit cannot be below used and reserved redemptions.', 409); });
      // Old pool/promo counters remain for pending orders even when removed from the draft.
      draft.pools.forEach((p, i) => { if (!poolSnapshots[i].exists) tx.create(ref.collection('pools').doc(p.id), { ...p, held: 0, sold: 0 }); });
      draft.promos.forEach((p, i) => { if (!promoSnapshots[i].exists) tx.create(ref.collection('promos').doc(p.code), { ...p, held: 0, used: 0 }); });
      tx.set(ref.collection('revisions').doc(String(revision + 1)), { draft, savedAt: Date.now(), savedBy: uid });
      tx.set(ref, { draft, revision: revision + 1, hasUnpublishedChanges, status: old?.status || 'draft', updatedAt: Date.now(), updatedBy: uid, createdAt: old?.createdAt || Date.now(),
        ...(liveDraft ? { liveDraft, publishedRevision: revision + 1 } : {}) }, { merge: true });
      if (liveDraft) {
        // Apply only the dashboard settings; Studio content remains a draft.
        draft.pools.forEach((p, i) => tx.set(ref.collection('pools').doc(p.id), { ...p, held: poolSnapshots[i].data()?.held || 0, sold: poolSnapshots[i].data()?.sold || 0 }));
        draft.promos.forEach((p, i) => tx.set(ref.collection('promos').doc(p.code), { ...p, held: promoSnapshots[i].data()?.held || 0, used: promoSnapshots[i].data()?.used || 0 }));
        tx.set(this.db.collection('publishedEvents').doc(eventId), { ...publicEvent(eventId, liveDraft, 'published', revision + 1), calendarSequence: old!.calendarSequence || old!.publishedRevision || 0 });
        tx.set(this.db.collection('currentEvents').doc(`native-${eventId}`), { title: liveDraft.title, details: `${liveDraft.subtitle}\n${liveDraft.city}, ${liveDraft.region}`, ticketUrl: `${baseUrl()}/events/${liveDraft.slug}`, registrationMode: liveDraft.registrationMode, doorPrice: liveDraft.doorPrice || 0, admissionNotes: liveDraft.admissionNotes || '',
          flyerImageUrl: liveDraft.flyer || liveDraft.hero ? `${baseUrl()}/events/${liveDraft.slug}/media/${(liveDraft.flyer || liveDraft.hero)!.assetId}` : '', isActive: true, isManaFest: false, sortOrder: 0, updatedAt: new Date() });
      }
    });
    return { id: eventId, revision: revision + 1, draft, hasUnpublishedChanges, appliedToPublicPage: !!liveDraft, publishedRevision: liveDraft ? revision + 1 : before?.publishedRevision };
  }
  async revisions(eventId: string, uid: string) { await this.role(uid, eventId); return (await this.event(eventId).collection('revisions').get()).docs.map(d => ({ revision: Number(d.id), savedAt: d.data().savedAt, savedBy: d.data().savedBy })).sort((a, b) => b.revision - a.revision); }
  async restore(eventId: string, revision: number, expected: number, uid: string) {
    await this.role(uid, eventId);
    const prior = (await this.event(eventId).collection('revisions').doc(String(integer(revision, 'revision', 1))).get()).data();
    const current = (await this.event(eventId).get()).data();
    if (!prior || !current) fail('Revision not found.', 404);
    return this.save(eventId, { ...prior.draft, registrationMode: current.draft.registrationMode || 'tickets', doorPrice: current.draft.doorPrice || 0, admissionNotes: current.draft.admissionNotes || '', offers: current.draft.offers, pools: current.draft.pools, promos: current.draft.promos, tax: current.draft.tax }, expected, uid);
  }
  async duplicate(eventId: string, uid: string) {
    await this.role(uid, eventId); await this.admin(uid);
    const source = (await this.event(eventId).get()).data(); if (!source) fail('Event not found.', 404);
    const newId = randomUUID(), startAt = Date.now() + 7 * 86400000, shift = startAt - Date.parse(source.draft.startAt);
    const shifted = (value: string) => new Date(Date.parse(value) + shift).toISOString();
    const draft = { ...source.draft, title: `${source.draft.title} (copy)`, slug: `${source.draft.slug}-${newId.slice(0, 8)}`,
      startAt: shifted(source.draft.startAt), endAt: shifted(source.draft.endAt), admissionStartsAt: shifted(source.draft.admissionStartsAt),
      venueRevealAt: source.draft.venueRevealScheduled && source.draft.venueRevealAt ? shifted(source.draft.venueRevealAt) : null,
      offers: source.draft.offers.map((o: any) => ({ ...o, active: false, salesStart: new Date().toISOString(), salesEnd: shifted(o.salesEnd), validFrom: shifted(o.validFrom), validUntil: shifted(o.validUntil), stripeProductId: '', stripeTaxRateIds: [] })),
      promos: source.draft.promos.map((p: any) => ({ ...p, startsAt: new Date().toISOString(), endsAt: shifted(p.endsAt) })), tax: { mode: 'sandbox', confirmed: false, performanceLocationId: '' } };
    const result = await this.save(newId, draft, 0, uid);
    const bucket = getStorage().bucket(storageBucket('ticketing'));
    for (const m of allMedia(source.draft)) {
      const media = (await this.event(eventId).collection('media').doc(m.assetId).get()).data(); if (!media) continue;
      const path = `private/ticketing/${newId}/${m.assetId}.webp`; await bucket.file(media.path).copy(bucket.file(path));
      await this.event(newId).collection('media').doc(m.assetId).set({ ...media, path, uploadedBy: uid, at: Date.now() });
    }
    return result;
  }
  async validatePublication(eventId: string, draft: EventDraft, revision: number) {
    const ref = this.event(eventId);
    if (!draft.city || !draft.region || !draft.descriptionHtml) fail('Add location and description before publishing.');
    if (!isWalkInEvent(draft.registrationMode) && !draft.offers.length) fail('Add tickets or an RSVP pass before publishing.');
    if (['rsvp', 'rsvp-approval'].includes(draft.registrationMode) && !draft.offers.some(o => o.active && o.kind === 'admission' && o.unitAmount === 0)) fail('RSVP events need an active free admission pass. Add paid VIP options alongside it.');
    const earlyTicket = isWalkInEvent(draft.registrationMode) ? undefined : draft.offers.find(o => Date.parse(o.validFrom) < Date.parse(draft.admissionStartsAt));
    if (earlyTicket) {
      const format = (value: string) => new Intl.DateTimeFormat('en-US', { timeZone: draft.timezone, dateStyle: 'medium', timeStyle: 'short' }).format(new Date(value));
      fail(`"${earlyTicket.name}" admits guests from ${format(earlyTicket.validFrom)}, before First admission (${format(draft.admissionStartsAt)}; ${draft.timezone}). In Event dashboard → Ticket types & passes, update this ticket's Admission valid from, or move First admission earlier.`);
    }
    if (draft.registrationMode === 'tickets' || draft.offers.some(o => o.active && o.unitAmount > 0)) {
      if (isLive() && (!draft.tax.confirmed || draft.tax.mode === 'sandbox')) fail('Confirm the event tax configuration before live sales.');
      const taxedOffers = draft.offers.filter(o => o.active && o.unitAmount > 0);
      if (draft.tax.mode === 'automatic' && (!draft.tax.confirmed || !draft.tax.performanceLocationId || taxedOffers.some(o => !o.taxCode || !o.stripeProductId))) fail('Automatic tax needs confirmed venue, registration and product configuration.');
      if (draft.tax.mode === 'manual' && (!draft.tax.confirmed || taxedOffers.some(o => !o.stripeTaxRateIds.length))) fail('Manual tax needs confirmed inclusive rates for every paid offer.');
    }
    for (const m of allMedia(draft)) if (!(await ref.collection('media').doc(m.assetId).get()).exists) fail('An image is missing. Upload it again.');
    if (draft.venueVisibility === 'holders') {
      const visible = JSON.stringify(publicEvent(eventId, draft, 'published', revision));
      if ([draft.address, draft.venueName].some(v => v.length > 5 && visible.toLowerCase().includes(v.toLowerCase()))) fail('Private venue details appear in public content. Remove them before publishing.');
    }
  }
  async publish(eventId: string, action: string, expected: number, uid: string, expectedPublication?: number) {
    await this.role(uid, eventId);
    if (!['publish', 'unpublish', 'archive', 'cancel'].includes(action)) fail('Invalid publication action.');
    const ref = this.event(eventId), before = (await ref.get()).data(); if (!before) fail('Event not found.', 404);
    const publication = expectedPublication ?? (before.calendarSequence || 0);
    if ((before.calendarSequence || 0) !== publication || before.revision !== expected) fail('Event changed. Reload before publishing.', 409);
    const draft = action === 'publish' ? await this.preparePublication(eventId, validateDraft(before.draft)) : validateDraft(before.draft);
    if (action === 'publish') await this.validatePublication(eventId, draft, expected);
    await this.db.runTransaction(async tx => {
      const current = (await tx.get(ref)).data();
      if (current?.revision !== expected || (current.calendarSequence || 0) !== publication) fail('Event changed. Reload before publishing.', 409);
      const releasedDraft = action === 'publish' ? draft : (current?.liveDraft || draft) as EventDraft;
      const slugRef = this.db.collection('eventSlugs').doc(releasedDraft.slug), slug = (await tx.get(slugRef)).data();
      if (slug && slug.eventId !== eventId) fail('This event URL is already in use.', 409);
      const poolSnapshots = await Promise.all(draft.pools.map(p => tx.get(ref.collection('pools').doc(p.id))));
      const promoSnapshots = await Promise.all(draft.promos.map(p => tx.get(ref.collection('promos').doc(p.code))));
      if (action === 'publish') {
        draft.pools.forEach((p, i) => { const counters = poolSnapshots[i].data() || { held: 0, sold: 0 }; if (p.capacity < counters.held + counters.sold) fail('Capacity cannot be below sold and reserved inventory.', 409); });
        draft.promos.forEach((p, i) => { const counters = promoSnapshots[i].data() || { held: 0, used: 0 }; if (p.limit < counters.held + counters.used) fail('Promotion limit cannot be below held/used redemptions.', 409); });
      }
      const status = action === 'publish' ? 'published' : action === 'unpublish' ? 'draft' : action === 'cancel' ? 'cancelled' : 'archived';
      const published = publicEvent(eventId, releasedDraft, status, action === 'publish' ? expected : current!.publishedRevision || expected);
      const calendarSequence = (current!.calendarSequence || current!.publishedRevision || 0) + 1;
      const closesSales = current.status === 'published' && status !== 'published';
      const saleGeneration = (current.saleGeneration || 0) + Number(closesSales);
      const updatedAt = Date.now();
      tx.update(ref, { status, calendarSequence, saleGeneration, publishedSlug: releasedDraft.slug, ...(action === 'publish' ? { draft, publishedRevision: expected, liveDraft: draft, hasUnpublishedChanges: false } : {}), updatedAt });
      if (closesSales) tx.create(this.db.collection('ticketingRecoveryRequests').doc(`checkout_${hash(`${eventId}:${saleGeneration}`)}`),
        { lane: 'checkout-closure', eventId, saleGeneration, status: 'pending', requestedAt: updatedAt });
      if (action === 'publish') {
        draft.pools.forEach((p, i) => tx.set(ref.collection('pools').doc(p.id), { ...p, held: poolSnapshots[i].data()?.held || 0, sold: poolSnapshots[i].data()?.sold || 0 }));
        draft.promos.forEach((p, i) => tx.set(ref.collection('promos').doc(p.code), { ...p, held: promoSnapshots[i].data()?.held || 0, used: promoSnapshots[i].data()?.used || 0 }));
      }
      tx.set(slugRef, { eventId, slug: releasedDraft.slug });
      if (current?.publishedSlug && current.publishedSlug !== releasedDraft.slug) tx.set(this.db.collection('eventSlugs').doc(current.publishedSlug), { eventId, redirect: releasedDraft.slug });
      if (status === 'draft') tx.delete(this.db.collection('publishedEvents').doc(eventId));
      else tx.set(this.db.collection('publishedEvents').doc(eventId), { ...published, calendarSequence });
      const card = this.db.collection('currentEvents').doc(`native-${eventId}`);
      if (status === 'published') tx.set(card, { title: draft.title, details: `${draft.subtitle}\n${draft.city}, ${draft.region}`, ticketUrl: `${baseUrl()}/events/${draft.slug}`, registrationMode: draft.registrationMode, doorPrice: draft.doorPrice || 0, admissionNotes: draft.admissionNotes || '',
        flyerImageUrl: draft.flyer || draft.hero ? `${baseUrl()}/events/${draft.slug}/media/${(draft.flyer || draft.hero)!.assetId}` : '', isActive: true, isManaFest: false, sortOrder: 0, updatedAt: new Date() });
      else tx.delete(card);
      const notice = publicationNotice(eventId, current, releasedDraft, status, expected, uid);
      if (notice) tx.set(this.db.collection('ticketingCampaigns').doc(notice.key), notice);
      tx.create(ref.collection('audit').doc(), { action, uid, at: Date.now(), revision: expected });
    });
    return { status: action === 'publish' ? 'published' : action === 'unpublish' ? 'draft' : action === 'cancel' ? 'cancelled' : 'archived' };
  }
  async upload(eventId: string, value: unknown, uid: string) {
    await this.role(uid, eventId);
    const input = text(value, 'image', 7100000, true), bytes = Buffer.from(input, 'base64');
    if (!bytes.length || bytes.length > 5 * 1024 * 1024) fail('Images must be smaller than 5 MB.');
    let output: Buffer;
    try { output = await sharp(bytes, { limitInputPixels: 25000000 }).rotate().resize(1800, 1800, { fit: 'inside', withoutEnlargement: true }).webp({ quality: 85 }).toBuffer(); }
    catch { return fail('Upload a valid JPEG, PNG or WebP image.'); }
    const assetId = hash(output.toString('base64')), path = `private/ticketing/${eventId}/${assetId}.webp`;
    await getStorage().bucket(storageBucket('ticketing')).file(path).save(output, { resumable: false, contentType: 'image/webp', metadata: { cacheControl: 'private, no-store' } });
    await this.event(eventId).collection('media').doc(assetId).set({ path, size: output.length, uploadedBy: uid, at: Date.now() });
    return { assetId, alt: '', caption: '', focalX: 50, focalY: 50 };
  }
  async media(eventId: string, assetId: string, uid?: string) {
    if (uid) await this.role(uid, eventId);
    else { const projection = (await this.db.collection('publishedEvents').doc(id(eventId)).get()).data(); if (!projection || !allMedia(projection as EventDraft).some(m => m.assetId === assetId)) fail('Image not found.', 404); }
    const record = (await this.event(eventId).collection('media').doc(id(assetId)).get()).data(); if (!record) fail('Image not found.', 404);
    return (await getStorage().bucket(storageBucket('ticketing')).file(record.path).download())[0];
  }
  async setStaff(eventId: string, staffUid: string, roles: unknown, uid: string, promoterId = '') {
    await this.admin(uid); id(staffUid); id(eventId);
    if (!Array.isArray(roles) || roles.some(r => !['manager', 'cash', 'refund', 'admission', 'promoter'].includes(r))) fail('Invalid staff roles.');
    const ref = this.db.collection('ticketingStaff').doc(`${eventId}_${staffUid}`);
    if (!roles.length) await ref.delete(); else await ref.set({ eventId, uid: staffUid, roles, promoterId: promoterId ? id(promoterId) : '' });
    return { saved: true };
  }
}
