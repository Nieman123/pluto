import { accessKey, action, api, bind, dialog, download, esc, message, money, stateLabel, statePill, user } from './api.js';
import { scannerPins } from './scanner-pins.js';
import { adminGuestList } from './guestlist.js';
import { adminRsvps } from './rsvps.js';
import { adminCredits, adminPlans } from './plans-admin.js';
import { revenueChart } from './revenue-chart.js';
import { allOrders, eventOrders } from './orders.js';
import { updateEventSchedule } from './event-schedule.js';
import { healthDashboard } from './health.js';
import { attendancePanel, communicationsPanel, waitlistPanel } from './event-tools.js';

let record, events = [], dirty = false, pendingUploads = 0, studio = false, globalAdmin = false, saving, publishing = false, allOrdersMode = false;
async function healthBadge() {
  if (!globalAdmin || !user) return;
  const uid = user.uid;
  try {
    const data = await api('staff/health');
    if (!user || user.uid !== uid) return;
    const button = document.querySelector('#system-health');
    button.innerHTML = `System health${data.issues.length ? ` <span class="tab-count">${data.issues.length}<span class="admin-sr-only"> alerts</span></span>` : ''}`;
    button.classList.toggle('health-alert', data.counts.critical > 0);
  } catch { /* Keep event editing usable while health services are unavailable. */ }
}
const get = (path, object = record?.draft) => path.split('.').reduce((o, key) => o?.[key], object);
// The admin tabs stay in place; the current one is marked instead of disappearing.
function setTab(name) {
  for (const [selector, tab] of [['#events-back', 'events'], ['#orders-all', 'orders'], ['#system-health', 'health']]) {
    const button = document.querySelector(selector); if (button) tab === name ? button.setAttribute('aria-current', 'page') : button.removeAttribute('aria-current');
  }
}
function setWorkspaceStatus(status) {
  const pill = document.querySelector('#workspace-status'); pill.textContent = stateLabel(status); pill.className = `status-pill status-${status}`;
}
let flyerQueue = [], flyerActive = 0, revenueTimer, revenueGeneration = 0, eventLoadGeneration = 0;
function pumpCardFlyers() {
  if (document.querySelector('#events-index')?.hidden) return;
  while (flyerActive < 2 && flyerQueue.length) {
    const { image, uid } = flyerQueue.shift();
    if (!image.isConnected || user?.uid !== uid || image.closest('#event-history') && !image.closest('#event-history').open) { delete image.dataset.loading; continue; }
    flyerActive++;
    (async () => {
      try {
        const blob = await api('staff/card-flyer', { eventId: image.dataset.cardFlyer }, true);
        if (!image.isConnected || user?.uid !== uid) return;
        const url = URL.createObjectURL(blob); image.onload = image.onerror = () => URL.revokeObjectURL(url); image.src = url;
      } catch { if (image.isConnected && user?.uid === uid) image.remove(); }
      finally { flyerActive--; pumpCardFlyers(); }
    })();
  }
}
function loadCardFlyers(cards) {
  const uid = user?.uid;
  flyerQueue = flyerQueue.filter(job => job.image.isConnected && job.uid === uid);
  for (const image of cards.querySelectorAll('[data-card-flyer]')) {
    if (image.hasAttribute('src') || image.dataset.loading || image.closest('#event-history') && !image.closest('#event-history').open) continue;
    image.dataset.loading = 'true'; flyerQueue.push({ image, uid });
  }
  // One shared queue bounds requests across catalog refreshes and history.
  pumpCardFlyers();
}
function stopRevenueRefresh() { clearTimeout(revenueTimer); return ++revenueGeneration; }
const revenueViewActive = () => !!user && !record && !allOrdersMode && document.querySelector('#events-index')?.hidden === false;
const eventScope = list => JSON.stringify(list.map(e => [e.id, e.revision, e.status, e.roles]).sort((a, b) => String(a[0]).localeCompare(String(b[0]))));
const cardRevenue = revenue => revenue?.ready ? '<span>This week <b>' + money(revenue.thisWeek) + '</b></span><span>Total gross <b>' + money(revenue.gross) + '</b></span>' : revenue ? '<span>Preparing revenue…</span>' : '';
function renderIndexRevenue() {
  const weekly = document.querySelector('#weekly-revenue'), financial = events.filter(e => e.revenue?.ready), preparing = events.some(e => e.revenue && !e.revenue.ready);
  weekly.hidden = !financial.length && !preparing;
  weekly.innerHTML = '<div class="ticket-stat-grid weekly-stat-grid">' + [['This week', 'thisWeek'], ['Last week', 'lastWeek'], ['Total gross sales', 'gross'], ['Total refunds', 'refunds'], ['Sales after refunds', 'salesAfterRefunds']].map(([label, key]) => '<div class="ticket-stat"><span>' + label + '</span><strong>' + money(financial.reduce((n, e) => n + e.revenue[key], 0)) + '</strong></div>').join('') + '</div><p class="revenue-note">Weekly gross sales · Monday–Sunday in each event’s timezone. Total refunds include unmapped refunds. Sales after refunds still include tax and payment fees.</p>';
  weekly.querySelector('.weekly-stat-grid').hidden = preparing;
  if (preparing) weekly.insertAdjacentHTML('beforeend', '<p role="status">Revenue history is being prepared.</p>');
  weekly.insertAdjacentHTML('beforeend', '<div class="ticket-toolbar"><button class="button button-quiet" data-index-revenue-refresh>Refresh totals</button></div>');
  weekly.querySelector('[data-index-revenue-refresh]').onclick = e => action(e.currentTarget, () => refreshIndexRevenue(stopRevenueRefresh(), 2000));
  const byId = new Map(events.map(e => [e.id, e]));
  for (const card of document.querySelectorAll('#events-index [data-open-event]')) {
    const revenue = byId.get(card.dataset.openEvent)?.revenue, slot = card.querySelector('.card-revenue');
    if (slot) { slot.hidden = !revenue; slot.innerHTML = cardRevenue(revenue); }
  }
}
function scheduleRevenueRefresh(generation = revenueGeneration, delay = 2000) {
  clearTimeout(revenueTimer);
  if (!revenueViewActive() || !events.some(e => e.revenue && !e.revenue.ready)) return;
  revenueTimer = setTimeout(() => action(null, () => refreshIndexRevenue(generation, delay)), delay);
}
async function refreshIndexRevenue(generation, delay) {
  if (generation !== revenueGeneration || !revenueViewActive()) return;
  const uid = user.uid, result = await api('staff/events', { revenue: true });
  if (generation !== revenueGeneration || user?.uid !== uid || !revenueViewActive()) return;
  if (result.admin !== globalAdmin || eventScope(result.events) !== eventScope(events)) { await loadEvents(); return; }
  events = result.events; renderIndexRevenue();
  // Revenue updates preserve artwork, card focus and downloads. Back off while
  // large historical summaries are still being prepared.
  scheduleRevenueRefresh(generation, Math.min(30000, delay * 2));
}
window.addEventListener('pluto-auth', stopRevenueRefresh);
function eventGroup(event, now = Date.now()) {
  if (['archived', 'cancelled'].includes(event.status)) return event.status;
  return event.status === 'published' && Date.parse(event.endAt) <= now ? 'completed' : 'current';
}
function eventCard(event) {
  const status = eventGroup(event) === 'completed' ? 'completed' : event.status;
  return `<button class="admin-event-card ${event.flyer ? 'has-flyer' : ''}" data-open-event="${esc(event.id)}">${event.flyer ? `<img class="admin-card-flyer" data-card-flyer="${esc(event.id)}" alt="Flyer for ${esc(event.title)}">` : ''}${statePill(status)}<span class="event-card-date">${esc(new Date(event.startAt).toLocaleDateString(undefined, { weekday: 'short', month: 'short', day: 'numeric', year: 'numeric', timeZone: event.timezone }))}</span><strong>${esc(event.title)}</strong><span>${esc(event.city || 'Location to be announced')}${event.region ? `, ${esc(event.region)}` : ''}</span><span class="card-revenue" ${event.revenue ? '' : 'hidden'}>${cardRevenue(event.revenue)}</span></button>`;
}
function bindEventCards(root) {
  root.querySelectorAll('[data-open-event]').forEach(button => { button.onclick = () => action(button, () => selectEvent(button.dataset.openEvent)); });
}
function renderEventHistory() {
  const root = document.querySelector('#history-event-list'); if (!root) return;
  const now = Date.now(), history = events.filter(event => eventGroup(event, now) !== 'current'), filter = document.querySelector('#history-event-filter').value;
  const visible = history.filter(event => filter === 'all' || eventGroup(event, now) === filter).sort((a, b) => Date.parse(b.endAt || b.startAt) - Date.parse(a.endAt || a.startAt));
  document.querySelector('#history-events-count').textContent = `${history.length} ${history.length === 1 ? 'event' : 'events'}`;
  document.querySelector('#history-results-count').textContent = `${visible.length} ${visible.length === 1 ? 'event' : 'events'} shown`;
  root.innerHTML = visible.length ? visible.map(eventCard).join('') : `<div class="empty-state"><h3>${filter === 'all' ? 'No event history yet.' : `No ${esc(filter)} events.`}</h3><p>Completed, archived and cancelled events stay here with their dashboards and orders.</p></div>`;
  bindEventCards(root);
  if (document.querySelector('#event-history').open && !document.querySelector('#events-index').hidden) loadCardFlyers(root);
}
function set(path, value) {
  if (!updateEventSchedule(record.draft, path, value)) {
    const keys = path.split('.'), last = keys.pop(); let target = record.draft; for (const key of keys) target = target[key] ??= {}; target[last] = value;
  }
  dirty = true; syncSaveState();
}
function syncSaveState() {
  document.querySelectorAll('[data-save-state]').forEach(el => { el.textContent = pendingUploads ? 'Image upload in progress…' : dirty ? 'Unsaved changes' : `Saved · Revision ${record?.revision || 0}`; el.classList.toggle('unsaved', dirty); });
  const published = record?.status === 'published' && !(record.hasUnpublishedChanges ?? (record.publishedRevision !== record.revision)) && !dirty;
  document.querySelectorAll('[data-event-action="publish"]').forEach(button => {
    const sticky = button.hasAttribute('data-studio-publish');
    button.disabled = publishing || !!saving || pendingUploads > 0 || (sticky && published);
    if (sticky) button.textContent = publishing ? 'Publishing…' : published ? 'Published' : record?.status === 'published' ? 'Publish changes' : 'Publish event';
  });
}
function localDate(utc, timezone) {
  const values = Object.fromEntries(new Intl.DateTimeFormat('en-CA', { timeZone: timezone, year: 'numeric', month: '2-digit', day: '2-digit', hour: '2-digit', minute: '2-digit', hourCycle: 'h23' }).formatToParts(new Date(utc)).map(p => [p.type, p.value]));
  return `${values.year}-${values.month}-${values.day}T${values.hour}:${values.minute}`;
}
function utcDate(local, timezone) {
  const target = Date.parse(`${local}:00Z`); if (!Number.isFinite(target)) throw new Error('Check the event dates.');
  let guess = target;
  for (let i = 0; i < 4; i++) { const represented = Date.parse(`${localDate(new Date(guess).toISOString(), timezone)}:00Z`); guess += target - represented; }
  if (localDate(new Date(guess).toISOString(), timezone) !== local) throw new Error('This local time does not exist because of a daylight-saving change. Choose another time.');
  return new Date(guess).toISOString();
}
function field(path, label, type = 'text', options = {}) {
  let value = get(path) ?? options.defaultValue ?? '';
  const inputId = `field-${path.replaceAll('.', '-')}`;
  if (type === 'date' && value) value = localDate(value, record.draft.timezone);
  if (type === 'money') value = Number(value) / 100;
  const attr = `id="${inputId}" data-field="${esc(path)}" data-kind="${type}"`;
  let control;
  if (type === 'select') control = `<select ${attr}>${options.choices.map(([key, name]) => `<option value="${esc(key)}" ${String(value) === key ? 'selected' : ''}>${esc(name)}</option>`).join('')}</select>`;
  else if (type === 'multi') control = `<select multiple ${attr}>${options.choices.map(([key, name]) => `<option value="${esc(key)}" ${value.includes(key) ? 'selected' : ''}>${esc(name)}</option>`).join('')}</select>`;
  else if (type === 'textarea') control = `<textarea ${attr} ${options.maxlength ? `maxlength="${esc(options.maxlength)}"` : ''}>${esc(value)}</textarea>`;
  else if (type === 'check') control = `<input ${attr} type="checkbox" ${value ? 'checked' : ''}>`;
  else control = `<input ${attr} type="${type === 'date' ? 'datetime-local' : type === 'money' ? 'number' : type}" value="${esc(value)}" ${type === 'money' ? `step="0.01" ${options.min === undefined ? 'min="0"' : ''}` : ''} ${['min', 'max', 'step'].filter(key => options[key] !== undefined).map(key => `${key}="${esc(options[key])}"`).join(' ')} ${options.required ? 'required' : ''}>`;
  return `<label for="${inputId}"${type === 'check' ? ' class="check-field"' : ''}>${type === 'check' ? `${control} <span>${esc(label)}</span>` : `${esc(label)} ${control}`}</label>`;
}
function rich(path, label) {
  return `<div class="rich-field"><p class="field-label">${esc(label)}</p><div class="ticket-toolbar rich-toolbar" data-rich-target="${esc(path)}"><button type="button" data-format="bold">Bold</button><button type="button" data-format="italic">Italic</button><button type="button" data-format="insertUnorderedList">List</button><button type="button" data-format="formatBlock" data-value="h3">Heading</button></div><div contenteditable="true" role="textbox" aria-multiline="true" aria-label="${esc(label)}" data-rich="${esc(path)}" class="rich-content">${get(path) || ''}</div></div>`;
}
function media(path, label) {
  const m = get(path);
  return `<div class="media-editor"><h3>${esc(label)}</h3><label class="upload-zone">${m?.assetId ? 'Replace image' : '+ Choose an image'}<span>JPEG, PNG or WebP · up to 20 MB · resized automatically</span><input type="file" accept="image/jpeg,image/png,image/webp" data-upload="${esc(path)}"></label><p class="upload-status" data-upload-status="${esc(path)}" role="status">${m?.assetId ? 'Image ready. Save your draft to keep this artwork.' : ''}</p>${m?.assetId ? `<img class="media-thumb ${path === 'flyer' ? 'flyer-thumb' : ''}" data-media-thumb="${esc(m.assetId)}" alt="${esc(m.alt || label)}"><div class="form-grid">${field(`${path}.alt`, 'Image description')}${field(`${path}.caption`, 'Caption')}${field(`${path}.focalX`, 'Focal point across (%)', 'number')}${field(`${path}.focalY`, 'Focal point down (%)', 'number')}</div><button class="button button-quiet" type="button" data-clear-media="${esc(path)}">Remove image</button>` : ''}</div>`;
}
async function imagePayload(file) {
  if (file.size > 20 * 1024 * 1024) throw new Error('Choose an image smaller than 20 MB.');
  let bitmap;
  try { bitmap = await createImageBitmap(file); } catch { throw new Error('This file could not be opened. Export your flyer as JPEG, PNG or WebP.'); }
  try {
    const scale = Math.min(1, 1800 / Math.max(bitmap.width, bitmap.height)), canvas = document.createElement('canvas');
    canvas.width = Math.max(1, Math.round(bitmap.width * scale)); canvas.height = Math.max(1, Math.round(bitmap.height * scale));
    canvas.getContext('2d').drawImage(bitmap, 0, 0, canvas.width, canvas.height);
    return canvas.toDataURL('image/webp', .88).split(',')[1];
  } finally { bitmap.close(); }
}
function defaultDraft() {
  const startAt = new Date(Date.now() + 7 * 86400000).toISOString(), endAt = new Date(Date.now() + 7 * 86400000 + 8 * 3600000).toISOString(), salesStart = new Date(Date.now() - 60000).toISOString();
  return { registrationMode: 'tickets', remindersEnabled: true, waitlistEnabled: false, waitlistOfferMinutes: 30, title: 'New Pluto event', slug: `new-event-${crypto.randomUUID().slice(0, 8)}`, subtitle: '', descriptionHtml: '<p>Tell your guests what makes this event special.</p>', startAt, endAt, admissionStartsAt: startAt,
    timezone: 'America/New_York', city: 'Asheville', region: 'NC', venueName: '', address: '', directions: '', venueVisibility: 'holders', venueRevealScheduled: false, venueRevealAt: null, hero: null, flyer: null, gallery: [], lineup: [],
    sections: [{ id: 'faq', type: 'faq', title: 'Good to know', bodyHtml: '<p>Bring your ticket and a valid photo ID.</p>', visible: true }], theme: { preset: 'pluto', accent: '#ffae45', font: 'Montserrat' },
    pools: [{ id: 'admission', name: 'General admission', capacity: 200 }], offers: [{ id: 'general', name: 'General admission', description: '', kind: 'admission', unitAmount: 4000, checkInPoints: 0, maxPerOrder: 10, salesStart, salesEnd: endAt, validFrom: startAt, validUntil: endAt, active: true, pools: { admission: 1 }, requiresOfferIds: [], taxCode: '', stripeProductId: '', stripeTaxRateIds: [] }], promos: [], tax: { mode: 'sandbox', confirmed: false, performanceLocationId: '' } };
}
export async function loadEvents() {
  const uid = user?.uid, generation = ++eventLoadGeneration; stopRevenueRefresh();
  const result = await api('staff/events', { revenue: true });
  if (generation !== eventLoadGeneration || user?.uid !== uid) return result;
  events = result.events; globalAdmin = result.admin;
  document.querySelector('#orders-all').hidden = !globalAdmin; document.querySelector('#events-back').hidden = false;
  document.querySelector('#system-health').hidden = !globalAdmin;
  healthBadge();
  const selector = document.querySelector('#staff-event'), current = selector.value;
  selector.innerHTML = '<option value="">Select an event</option>' + events.map(e => `<option value="${esc(e.id)}">${esc(e.title)} · ${esc(stateLabel(e.status))}</option>`).join('');
  if (events.some(e => e.id === current)) selector.value = current;
  document.querySelector('#staff-controls').hidden = false;
  const newButton = document.querySelector('#event-new'); if (newButton) newButton.hidden = !result.admin;
  const roleButton = document.querySelector('#event-roles'); if (roleButton) roleButton.hidden = !result.admin;
  const cards = document.querySelector('#event-list');
  if (cards) {
    const now = Date.now(), currentEvents = events.filter(event => eventGroup(event, now) === 'current').sort((a, b) => Date.parse(a.startAt) - Date.parse(b.startAt));
    document.querySelector('#current-events-count').textContent = `${currentEvents.length} ${currentEvents.length === 1 ? 'event' : 'events'}`;
    cards.innerHTML = currentEvents.length ? currentEvents.map(eventCard).join('') : '<div class="empty-state"><h3>Your next event starts here.</h3><p>Create an event, add the artwork and ticket types, then publish when you’re ready.</p></div>';
    renderEventHistory();
    renderIndexRevenue();
    bindEventCards(cards);
    const requested = new URLSearchParams(location.search).get('event');
    if (!record && requested && events.some(e => e.id === requested) && document.querySelector('#event-workspace')?.hidden) await selectEvent(requested, new URLSearchParams(location.search).get('view') === 'studio');
    else if (!record && globalAdmin && new URLSearchParams(location.search).get('view') === 'orders') await showAllOrders();
    else if (!record && globalAdmin && new URLSearchParams(location.search).get('view') === 'health') await showHealth();
    if (!document.querySelector('#events-index').hidden) { loadCardFlyers(cards); scheduleRevenueRefresh(); }
  }
  message(allOrdersMode ? 'Orders across all events are ready.' : result.admin ? 'Choose an event to open its dashboard.' : 'Your assigned events are ready.');
  return result;
}
async function selectEvent(eventId, edit = false) {
  if (!eventId) return;
  if (pendingUploads) throw new Error('Wait for the image upload to finish before switching views.');
  if (dirty) await save();
  const scope = events.find(e => e.id === eventId);
  allOrdersMode = false; document.querySelector('#all-orders-view').hidden = true; document.querySelector('#all-orders-view').replaceChildren(); document.querySelector('#orders-all').hidden = !globalAdmin;
  setTab('events');
  studio = edit; document.querySelector('#staff-event').value = eventId;
  document.querySelector('#events-index').hidden = true; document.querySelector('#event-workspace').hidden = false;
  document.querySelector('#workspace-title').textContent = scope?.title || 'Your event'; setWorkspaceStatus(scope?.status || 'draft');
  document.querySelector('#event-studio').hidden = edit || !scope?.roles.includes('manager');
  const publicPage = document.querySelector('#event-public-page');
  publicPage.hidden = edit || !scope?.publishedSlug;
  publicPage.href = scope?.publishedSlug ? `/events/${encodeURIComponent(scope.publishedSlug)}` : '#';
  document.querySelector('#event-roles').hidden = !globalAdmin || edit;
  document.querySelector('#event-scanner-pins').hidden = edit || !scope?.roles.includes('manager') || ['free', 'door'].includes(scope?.registrationMode);
  document.querySelector('#event-promoter-stats').hidden = edit || !scope?.roles.includes('promoter');
  document.querySelector('#event-communications').hidden = edit || !scope?.roles.includes('manager');
  document.querySelector('#event-waitlist').hidden = edit || !scope?.roles.includes('manager') || ['free', 'door'].includes(scope?.registrationMode);
  document.querySelector('#event-attendance').hidden = edit || !scope?.roles.some(r => ['manager', 'admission'].includes(r));
  document.querySelector('#event-orders').hidden = !edit;
  document.querySelector('#event-cash').hidden = edit || !scope?.roles.includes('cash');
  document.querySelector('#event-editor').hidden = !edit; document.querySelector('#event-dashboard').hidden = edit;
  if (!edit) document.querySelector('#event-editor').replaceChildren();
  history.replaceState(null, '', `/tickets/admin?event=${encodeURIComponent(eventId)}${edit ? '&view=studio' : ''}`);
  if (scope?.roles.includes('manager')) record = await api('staff/get', { eventId }); else record = null;
  if (record) { record.draft.remindersEnabled ??= true; record.draft.waitlistEnabled ??= false; record.draft.waitlistOfferMinutes ??= 30; }
  if (scope?.registrationMode && scope.registrationMode !== 'tickets') document.querySelector('#event-cash').hidden = true;
  dirty = false;
  if (edit && record) render();
  else if (scope?.roles.some(r => ['manager', 'cash', 'refund'].includes(r))) await dashboard();
  else { document.querySelector('#event-dashboard').innerHTML = '<div class="empty-state"><h3>You’re on the team.</h3><p>Use your assigned operations tools above, or open Admission to check tickets at the door.</p></div>'; }
}
async function showAllOrders() {
  if (!globalAdmin) throw new Error('Administrator access is required.');
  if (pendingUploads) throw new Error('Wait for the image upload to finish before switching views.');
  if (dirty) await save();
  record = null; allOrdersMode = true; document.querySelector('#staff-event').value = '';
  document.querySelector('#events-index').hidden = true; document.querySelector('#event-workspace').hidden = true;
  document.querySelector('#event-editor').replaceChildren(); document.querySelector('#event-dashboard').replaceChildren();
  setTab('orders');
  const root = document.querySelector('#all-orders-view'); root.hidden = false;
  history.replaceState(null, '', '/tickets/admin?view=orders'); await allOrders(root, events, selectEvent);
  const credits = document.createElement('section'); credits.id = 'ticket-credit-admin'; credits.setAttribute('aria-label', 'Ticket credit'); root.append(credits); adminCredits(credits);
}
async function showHealth() {
  if (!globalAdmin) throw new Error('Administrator access is required.');
  if (pendingUploads) throw new Error('Wait for the image upload to finish before switching views.');
  if (dirty) await save();
  record = null; allOrdersMode = true;
  document.querySelector('#staff-event').value = '';
  document.querySelector('#events-index').hidden = true;
  document.querySelector('#event-workspace').hidden = true;
  setTab('health');
  const root = document.querySelector('#all-orders-view'); root.hidden = false;
  history.replaceState(null, '', '/tickets/admin?view=health');
  await healthDashboard(root, selectEvent);
}
async function save() {
  if (pendingUploads) throw new Error('Wait for the image upload to finish before saving.');
  if (saving) return saving;
  record.draft.gallery = record.draft.gallery.filter(m => m?.assetId);
  const snapshot = JSON.stringify(record.draft), savedRecord = record, ticketingOnly = !studio;
  saving = (async () => {
    const result = await api(ticketingOnly ? 'staff/ticket-settings' : 'staff/save', { eventId: savedRecord.id, draft: JSON.parse(snapshot), revision: savedRecord.revision });
    const changedDuringSave = JSON.stringify(savedRecord.draft) !== snapshot;
    Object.assign(savedRecord, { revision: result.revision, hasUnpublishedChanges: result.hasUnpublishedChanges, publishedRevision: result.publishedRevision });
    if (!changedDuringSave && result.draft) savedRecord.draft = result.draft;
    if (record === savedRecord) { dirty = changedDuringSave; if (ticketingOnly && !dirty) render(); syncSaveState(); }
    message(!ticketingOnly ? 'Draft saved. Publish when the page is ready.' : result.appliedToPublicPage ? 'Ticketing settings saved. The public page is updated.' : 'Ticketing settings saved. Publish the event in Event Studio when it is ready.'); return result;
  })();
  syncSaveState();
  try { return await saving; } finally { saving = null; syncSaveState(); }
}
function studioFields(d) {
  return `<fieldset><legend>The essentials</legend><div class="form-grid">${field('title', 'Event title', 'text', { required: true })}${field('slug', 'Event URL /events/…', 'text', { required: true })}${field('subtitle', 'Short introduction')}${field('timezone', 'Timezone', 'select', { choices: [['America/New_York', 'Eastern'], ['America/Chicago', 'Central'], ['America/Denver', 'Mountain'], ['America/Los_Angeles', 'Pacific'], ['UTC', 'UTC']] })}${field('startAt', 'Event starts (event timezone)', 'date')}${field('endAt', 'Event ends (event timezone)', 'date')}${!['free', 'door'].includes(d.registrationMode) ? field('admissionStartsAt', 'First admission / transfer cutoff', 'date') : ''}</div>${rich('descriptionHtml', 'Event description')}</fieldset>
  <fieldset><legend>Venue & directions</legend><div class="form-grid">${field('city', 'Public city')}${field('region', 'Public state')}${field('venueVisibility', 'Exact venue visibility', 'select', { choices: ['free', 'door'].includes(d.registrationMode) ? [['public', 'Public']] : [['holders', 'Ticket holders only'], ['public', 'Public']] })}${field('venueName', 'Venue name')}${field('address', 'Street address')}${field('postalCode', 'Venue ZIP code')}</div>${field('directions', 'Directions, parking and access notes', 'textarea')}<div data-private-location ${d.venueVisibility !== 'holders' ? 'hidden' : ''}>${field('venueRevealScheduled', 'Schedule location reveal', 'check')}<p>The public page always shows only the city/state. Without a schedule, confirmed ticket holders can see the exact venue immediately.</p><div data-location-reveal ${!d.venueRevealScheduled ? 'hidden' : ''}>${field('venueRevealAt', 'Reveal exact venue & directions at', 'date', { required: d.venueVisibility === 'holders' && d.venueRevealScheduled === true })}<p>Time shown in ${esc(d.timezone)}. Confirmed holders see the location in their app at this time. Save and publish to apply it.</p></div></div></fieldset>
  <fieldset><legend>Artwork & gallery</legend>${media('hero', 'Hero artwork')}${media('flyer', 'Event flyer')}${d.gallery.map((_, i) => media(`gallery.${i}`, `Gallery photo ${i + 1}`)).join('')}<button type="button" class="button button-quiet" data-add="gallery">Add gallery photo</button></fieldset>
  <fieldset><legend>Page theme</legend><div class="form-grid">${field('theme.preset', 'Theme', 'select', { choices: [['pluto', 'Pluto Default'], ['artwork-dark', 'Artwork Dark'], ['light', 'Light']] })}${field('theme.accent', 'Accent color', 'color')}${field('theme.font', 'Font', 'select', { choices: [['Montserrat', 'Montserrat'], ['SourceCodePro', 'Source Code Pro']] })}</div></fieldset>
  <fieldset><legend>Lineup & set times</legend>${d.lineup.map((a, i) => `<details><summary>${esc(a.name || `Artist ${i + 1}`)}</summary><div class="form-grid">${field(`lineup.${i}.name`, 'Artist name')}${field(`lineup.${i}.genre`, 'Genre')}${field(`lineup.${i}.time`, 'Set time')}</div>${media(`lineup.${i}.image`, 'Artist photo')}<button type="button" class="button button-quiet" data-remove="lineup" data-index="${i}">Remove artist</button></details>`).join('')}<button type="button" class="button button-quiet" data-add="lineup">Add artist</button></fieldset>
  <fieldset><legend>Page sections</legend><p>Add schedule, FAQ, camping, parking, accessibility and other information. Use the arrows to change their order.</p>${d.sections.map((s, i) => `<details open><summary>${esc(s.title)}</summary>${field(`sections.${i}.title`, 'Section title')}${field(`sections.${i}.type`, 'Section kind', 'select', { choices: ['custom', 'schedule', 'faq', 'camping', 'parking', 'accessibility'].map(v => [v, v === 'faq' ? 'FAQ' : stateLabel(v)]) })}${field(`sections.${i}.visible`, 'Show on page', 'check')}${rich(`sections.${i}.bodyHtml`, 'Section content')}<div class="ticket-toolbar"><button type="button" class="button button-quiet" data-move="${i}" data-direction="-1">Move up</button><button type="button" class="button button-quiet" data-move="${i}" data-direction="1">Move down</button><button type="button" class="button button-quiet" data-remove="sections" data-index="${i}">Remove section</button></div></details>`).join('')}<button type="button" class="button button-quiet" data-add="sections">Add section</button></fieldset>`;
}
function rsvpUpgradePool(d, generated) {
  const admissionPools = new Set(d.offers.filter(o => o.active && o.unitAmount === 0).flatMap(o => Object.keys(o.pools)));
  const existing = d.offers.find(o => o.kind === 'upgrade' && Object.keys(o.pools).length && Object.keys(o.pools).every(pool => !admissionPools.has(pool)));
  if (existing) return { ...existing.pools };
  const pool = { id: `vip-${generated}`, name: 'VIP upgrades', capacity: 100 }; d.pools.push(pool); return { [pool.id]: 1 };
}
function paidRsvpOffer(d, generated) {
  const approval = d.registrationMode === 'rsvp-approval', admission = d.offers.find(o => o.active && o.kind === 'admission' && o.unitAmount === 0);
  return { ...defaultDraft().offers[0], id: `vip-${generated}`, name: approval ? 'VIP upgrade' : 'VIP admission', kind: approval ? 'upgrade' : 'admission', unitAmount: 10000, maxPerOrder: 1,
    description: approval ? 'Additional VIP access for an approved RSVP attendee.' : 'VIP access including event admission. No separate RSVP needed.', validFrom: d.admissionStartsAt, validUntil: d.endAt, salesEnd: d.endAt,
    pools: approval ? rsvpUpgradePool(d, generated) : admission ? { ...admission.pools } : d.pools.length ? { [d.pools[0].id]: 1 } : {} };
}
function taxFields(d) {
  const venue = record.status === 'published' ? record.liveDraft || d : d;
  return `<fieldset><legend>Event tax setup</legend><p>Ticket prices include tax. Taxes are based on the event venue.</p>${field('tax.mode', 'Sales tax', 'select', { choices: [['sandbox', 'Test payments · No tax collection'], ['automatic', 'Automatic · Use event address'], ['manual', 'Manual · Use configured Stripe rates']] })}
  ${d.tax.mode === 'automatic' ? `<p><strong>Venue:</strong> ${esc([venue.address, venue.city, venue.region, venue.postalCode].filter(Boolean).join(', ') || 'Add the venue address in Event Studio.')}</p><p>Pluto prepares the venue tax location and ticket products when you save. Stripe calculates tax at checkout. Stripe Tax and the venue state’s registration must already be enabled.</p><p>Default admission category: Admission to Amusement, Entertainment and Recreation Venues. Camping and vehicle passes need a category in their advanced tax settings.</p><details><summary>Advanced setup</summary>${field('tax.autoConfigure', 'Configure Stripe automatically from the event address', 'check')}${!d.tax.autoConfigure ? field('tax.performanceLocationId', 'Existing Stripe tax location') : '<p>Pluto reuses venue locations and creates ticket products automatically.</p>'}</details>` : d.tax.mode === 'manual' ? '<p>Enter the venue’s combined inclusive Stripe tax rate in each ticket type’s advanced tax settings. Use rates for the actual event location.</p>' : '<p>Use this for sandbox testing. Select automatic or manual tax before enabling live payments.</p>'}
  ${d.tax.mode !== 'sandbox' ? field('tax.confirmed', 'I confirm the venue and ticket tax categories, and have the required tax registrations', 'check') : ''}</fieldset>`;
}
function paymentPlanFields(d) {
  const plan = d.paymentPlan || {}, start = Date.parse(d.startAt), dayMs = 86400000;
  const fallback = offset => Number.isFinite(start) ? new Date(start - offset * dayMs).toLocaleDateString(undefined, { month: 'short', day: 'numeric', year: 'numeric', timeZone: d.timezone }) : '';
  return `<fieldset><legend>Payment plans</legend>${field('paymentPlan.enabled', 'Let buyers pay over time', 'check')}<p>Buyers put down a deposit plus a plan fee, then pay the rest monthly or every two weeks on a saved card. Tickets are issued once the plan is paid off; plan holders still get the festival tab right away. If a payment fails, Pluto retries on days 3, 7 and 10, then cancels the plan and turns what they paid (minus the fee) into 12-month ticket credit. Signed-in buyers only.</p>
  <div data-plan-settings ${plan.enabled ? '' : 'hidden'}><div class="form-grid">${field('paymentPlan.depositAmount', 'Deposit per order (USD)', 'money', { defaultValue: 5000, min: 1 })}${field('paymentPlan.feeAmount', 'Plan fee (USD, non-refundable)', 'money', { defaultValue: 1000 })}${field('paymentPlan.maxTickets', 'Most tickets per plan', 'number', { defaultValue: 10, min: 1, max: 20 })}${field('paymentPlan.minimumTotal', 'Smallest order that can use a plan (USD)', 'money', { defaultValue: 10000 })}${field('paymentPlan.capacityPercent', 'Share of capacity open to plans (%)', 'number', { defaultValue: 30, min: 1, max: 100 })}${field('paymentPlan.cadences', 'Schedules offered', 'multi', { defaultValue: ['monthly', 'biweekly'], choices: [['monthly', 'Monthly'], ['biweekly', 'Every 2 weeks']] })}${field('paymentPlan.signupEndsAt', 'Plan sign-ups close (blank = 60 days before)', 'date')}${field('paymentPlan.finalDueAt', 'Final payment due (blank = 30 days before)', 'date')}</div>
  <p>${fallback(60) ? `With the defaults, sign-ups close ${esc(fallback(60))} and the last payment is due ${esc(fallback(30))}.` : ''} Clear a date to go back to its default. Affirm and other Stripe options stay available for buyers who pay in full.</p></div></fieldset>`;
}
function ticketingFields(d) {
  const rsvp = ['rsvp', 'rsvp-approval'].includes(d.registrationMode);
  return `<fieldset><legend>Capacity pools</legend><p>Day and weekend passes can consume shared daily pools. Camping and vehicle passes can use separate pools.</p>${d.pools.map((p, i) => `<details open><summary>${esc(p.name)}</summary><div class="form-grid">${field(`pools.${i}.id`, 'Pool ID')}${field(`pools.${i}.name`, 'Pool name')}${field(`pools.${i}.capacity`, 'Capacity', 'number')}</div><button type="button" class="button button-quiet" data-remove="pools" data-index="${i}">Remove pool</button></details>`).join('')}<button type="button" class="button button-quiet" data-add="pools">Add pool</button></fieldset>
  <fieldset><legend>Ticket types & passes</legend><p>${d.registrationMode === 'rsvp-approval' ? 'Free RSVP provides admission after approval. Paid VIP upgrades require that approved RSVP and use a separate capacity pool. Each option is for one named person.' : rsvp ? 'Guests can choose a free RSVP or buy a paid VIP admission ticket. Paid tickets include entry and use the same admission capacity pools; each option is for one person.' : 'Every pass can be purchased on its own.'} Save here to update ticket options on the published event immediately.</p><div class="ticket-toolbar"><button type="button" class="button button-primary" data-save-ticket-types>Save ticket types</button><span data-save-state role="status"></span></div>${d.offers.map((o, i) => `<details><summary>${esc(o.name)} · ${money(o.unitAmount)}</summary><div class="form-grid">${field(`offers.${i}.id`, 'Ticket ID')}${field(`offers.${i}.name`, 'Ticket name')}${field(`offers.${i}.description`, 'Description')}${field(`offers.${i}.kind`, 'Ticket kind', 'select', { choices: [['admission', 'Admission'], ...(d.registrationMode === 'rsvp-approval' ? [['upgrade', 'VIP upgrade · Approved RSVP required']] : rsvp ? [] : [['camping', 'Camping'], ['vehicle', 'Vehicle']])] })}${field(`offers.${i}.unitAmount`, 'Price in USD (tax included)', 'money')}${field(`offers.${i}.maxPerOrder`, 'Maximum per order', 'number')}${field(`offers.${i}.checkInPoints`, 'Pluto Points on check-in (0 = off)', 'number', { min: 0, max: 1000000, step: 1, defaultValue: 0 })}<p>Each ticket earns this reward once on its first successful check-in. Changes apply to tickets not yet checked in. Points go to the current holder’s linked account; guest rewards wait until they claim their ticket. Scavenger-hunt QR rewards remain separate.</p>${field(`offers.${i}.salesStart`, 'Sales start', 'date')}${field(`offers.${i}.salesEnd`, 'Sales end', 'date')}${field(`offers.${i}.validFrom`, 'Admission valid from', 'date')}${field(`offers.${i}.validUntil`, 'Admission valid until', 'date')}${field(`offers.${i}.active`, 'Available for sale', 'check')}${d.pools.map(p => field(`offers.${i}.pools.${p.id}`, `Units from ${p.name} (0 = unused)`, 'number')).join('')}</div><details data-offer-tax><summary>Advanced tax settings</summary>${d.tax.mode === 'automatic' ? `${field(`offers.${i}.taxCode`, 'Tax category override (Stripe code)')}${!d.tax.autoConfigure ? field(`offers.${i}.stripeProductId`, 'Stripe product with venue tax location') : ''}<p>Admission passes use “Admission to Amusement, Entertainment and Recreation Venues” unless overridden. Choose an appropriate category for camping or vehicle passes.</p>` : d.tax.mode === 'manual' ? field(`offers.${i}.stripeTaxRateIds`, 'Inclusive venue tax rate IDs (comma separated)') : '<p>Test mode does not collect sales tax.</p>'}</details><div class="ticket-toolbar"><button type="button" class="button button-primary" data-save-ticket-types>Save ticket types</button><button type="button" class="button button-quiet" data-remove="offers" data-index="${i}">Remove ticket type</button></div></details>`).join('')}<button type="button" class="button button-quiet" data-add="offers">Add ticket type</button>${rsvp ? '<button type="button" class="button button-quiet" data-add="paid-rsvp">Add paid VIP option</button>' : ''}</fieldset>
  ${d.registrationMode === 'tickets' ? paymentPlanFields(d) : ''}
  <fieldset><legend>Promotions</legend>${d.promos.map((p, i) => `<details><summary>${esc(p.code)}</summary><div class="form-grid">${field(`promos.${i}.code`, 'Promo code')}${field(`promos.${i}.type`, 'Discount kind', 'select', { choices: [['percent', 'Percent'], ['fixed', 'Fixed amount in cents']] })}${field(`promos.${i}.value`, 'Discount value', 'number')}${field(`promos.${i}.limit`, 'Global redemption limit', 'number')}${field(`promos.${i}.startsAt`, 'Starts', 'date')}${field(`promos.${i}.endsAt`, 'Ends', 'date')}${field(`promos.${i}.offerIds`, 'Eligible ticket types (empty = all)', 'multi', { choices: d.offers.map(o => [o.id, o.name]) })}</div><button type="button" class="button button-quiet" data-remove="promos" data-index="${i}">Remove promotion</button></details>`).join('')}<button type="button" class="button button-quiet" data-add="promos">Add promotion</button></fieldset>
  ${taxFields(d)}`;
}
function render() {
  const root = document.querySelector(studio ? '#event-editor' : '#event-ticket-settings'), d = record.draft, eid = record.id, walkIn = ['free', 'door'].includes(d.registrationMode);
  const groups = [...root.querySelectorAll('.ticket-settings-group')], expanded = new Set(groups.filter(g => g.open).map(g => g.dataset.section));
  if (studio) document.querySelector('#event-dashboard').replaceChildren();
  const studioHeader = `<form id="event-editor-form"><div class="studio-actions"><div class="ticket-toolbar"><button type="button" class="button button-primary" data-event-action="publish">Publish</button><button type="submit" class="button button-quiet">Save draft</button><button type="button" class="button button-quiet" data-event-action="preview">Preview</button></div><div class="ticket-toolbar studio-more"><button type="button" class="button" data-event-action="history">Version history</button><button type="button" class="button" data-event-action="duplicate">Duplicate</button>${record.status === 'published' ? '<button type="button" class="button" data-event-action="unpublish">Unpublish</button>' : ''}<button type="button" class="button" data-event-action="archive">Archive</button><button type="button" class="button is-danger" data-event-action="cancel">Mark cancelled</button></div></div>
  <nav class="studio-navigation" aria-label="Event editor sections"><a href="#event-details">Details</a><a href="#event-venue">Venue</a><a href="#event-artwork">Artwork</a><a href="#event-theme">Theme</a><a href="#event-lineup">Lineup</a><a href="#event-sections">Page sections</a></nav>`;
  const ticketingHeader = `<h2>${walkIn ? 'Event setup' : 'Ticketing setup'}</h2>${walkIn ? '<p>Manage your event type here and build the public page in Event Studio.</p>' : '<p>Manage capacity, passes, promotions and event taxes. Save settings to update ticket sales and the public page immediately. Unpublished events stay drafts.</p><nav class="studio-navigation" aria-label="Ticketing settings sections"><a href="#event-capacity">Capacity pools</a><a href="#event-tickets">Ticket types & passes</a><a href="#event-payment-plans">Payment plans</a><a href="#event-promotions">Promotions</a><a href="#event-tax">Event tax setup</a></nav>'}<form id="event-ticket-settings-form"><div class="ticket-toolbar"><button type="submit" class="button button-primary">${walkIn ? 'Save event settings' : 'Save ticketing settings'}</button><span data-save-state role="status"></span></div>`;
  root.innerHTML = `${studio ? studioHeader : ticketingHeader}${studio ? studioFields(d) : walkIn ? '' : ticketingFields(d)}${!studio && !walkIn ? `<fieldset><legend>Reminders & waitlist</legend>${field('remindersEnabled', 'Email attendees 24 hours and 4 hours before the event', 'check')}<p>Emails link to Pluto for tickets and private venue details. Published schedule changes, cancellations and scheduled location releases also notify current attendees.</p>${field('waitlistEnabled', 'Enable waitlists for sold-out admission passes', 'check')}${field('waitlistOfferMinutes', 'Waitlist offer claim window (15–120 minutes)', 'number')}<p>One independent admission pass per offer, in join order. Approval-required RSVPs need organizer approval before an offer is sent. Save to apply these settings to a published event.</p></fieldset>` : ''}<div class="studio-save-bar"><span data-save-state role="status"></span><div class="studio-save-actions"><button type="submit" class="button ${studio ? 'button-quiet' : 'button-primary'}">${studio ? 'Save draft' : walkIn ? 'Save event settings' : 'Save ticketing settings'}</button>${studio ? '<button type="button" class="button button-primary" data-event-action="publish" data-studio-publish>Publish changes</button>' : ''}</div></div></form>`;
  root.querySelector('form').addEventListener('input', () => { dirty = true; syncSaveState(); });
  {
    const rsvp = ['rsvp', 'rsvp-approval'].includes(d.registrationMode);
    const settingsHtml = `<div class="registration-settings">${field('registrationMode', 'Event registration', 'select', { choices: [['tickets', 'Ticketed event'], ['rsvp', 'Open RSVP · No approval needed'], ['rsvp-approval', 'RSVP · Organizer approval required'], ['free', 'Free event · Just show up'], ['door', 'Pay at the door · No online sales']] })}<p>${d.registrationMode === 'door' ? 'Guests pay at the venue. No online sales, RSVP or Pluto ticket required. Venue and directions are public. Ticket types are deactivated in this draft; existing orders stay valid.' : walkIn ? 'Free entry with no tickets, RSVP or admission QR required. Venue and directions are public. Ticket types are deactivated in this draft; existing orders stay valid.' : d.registrationMode === 'rsvp-approval' ? 'RSVPs are free, one pass per named person. Attendees receive no QR until you approve their request. Pending requests hold no capacity. Paid VIP upgrades can be added in the dashboard and require an approved RSVP.' : d.registrationMode === 'rsvp' ? 'RSVPs are free, one pass per named person. Attendees receive their in-app QR immediately, within available capacity. You can also sell paid VIP admission tickets; guests choose free RSVP or VIP.' : 'Use tickets for paid or free ticket sales. Choose Free event for gatherings people can simply show up to.'}</p>${d.registrationMode === 'door' ? `${field('doorPrice', 'Door price in USD', 'money', { required: true, min: 0.01, max: 10000 })}${field('admissionNotes', 'Admission notes (optional)', 'textarea', { maxlength: 1000 })}<p>Shown with the door price. For example: Admission handled by the venue. Cash only.</p>` : ''}${rsvp ? '<button class="button button-quiet" type="button" id="setup-rsvp-pass">Set up free RSVP pass</button><p>This deactivates existing ticket options and adds one free RSVP pass using the first admission option’s capacity pools. Existing orders stay valid. Edit and save the pass in the event dashboard. Promotions do not apply to RSVPs.</p>' : ''}</div>`;
    if (studio) root.querySelector('.studio-navigation').insertAdjacentHTML('afterend', settingsHtml); else root.querySelector('form').insertAdjacentHTML('afterbegin', settingsHtml);
    root.querySelector('#setup-rsvp-pass')?.addEventListener('click', () => {
      const source = d.offers.find(o => o.kind === 'admission') || defaultDraft().offers[0];
      const pools = d.offers.some(o => o.kind === 'admission') ? { ...source.pools } : d.pools.length ? { [d.pools[0].id]: 1 } : {};
      d.offers.forEach(o => { o.active = false; });
      d.offers.push({ ...source, id: `rsvp-${crypto.randomUUID().slice(0, 8)}`, name: 'RSVP admission', description: 'One pass per named attendee.', kind: 'admission', unitAmount: 0, maxPerOrder: 1, active: true, salesStart: new Date().toISOString(), salesEnd: d.endAt, validFrom: d.admissionStartsAt, validUntil: d.endAt, pools, stripeProductId: '', stripeTaxRateIds: [], taxCode: '' });
      dirty = true; render(); message('Free RSVP pass added. Save to update this event’s registration options.');
    });
  }
  root.querySelectorAll('[data-field]').forEach(input => input.addEventListener('change', () => {
    try {
      let value = input.value, kind = input.dataset.kind, path = input.dataset.field;
      if (kind === 'number') value = Number(value);
      if (kind === 'money') value = Math.round(Number(value) * 100);
      if (kind === 'check') value = input.checked;
      if (kind === 'multi') value = [...input.selectedOptions].map(o => o.value);
      if (kind === 'date') value = path === 'venueRevealAt' && !value ? null : path.startsWith('paymentPlan.') && !value ? '' : utcDate(value, record.draft.timezone);
      if (path.endsWith('stripeTaxRateIds')) value = input.value.split(',').map(v => v.trim()).filter(Boolean);
      if (path.includes('.pools.') && Number(value) === 0) { const parts = path.split('.'), key = parts.pop(); delete get(parts.join('.'))[key]; dirty = true; } else set(path, value);
      if (path === 'registrationMode' && ['free', 'door'].includes(value)) {
        d.offers.forEach(offer => { offer.active = false; });
        d.venueVisibility = 'public'; d.venueRevealScheduled = false; d.venueRevealAt = null;
        d.waitlistEnabled = false;
        d.sections.forEach(section => { if (section.id === 'faq' && ['<p>Bring your ticket and a valid photo ID.</p>', '<p>Free entry. No ticket or RSVP required.</p>', '<p>Pay at the venue. No advance tickets or RSVP required.</p>'].includes(section.bodyHtml)) section.bodyHtml = value === 'door' ? '<p>Pay at the venue. No advance tickets or RSVP required.</p>' : '<p>Free entry. No ticket or RSVP required.</p>'; });
      }
      if (['startAt', 'endAt', 'admissionStartsAt'].includes(path)) {
        root.querySelectorAll('[data-field][data-kind="date"]').forEach(control => {
          const date = get(control.dataset.field); control.value = date ? localDate(date, record.draft.timezone) : '';
        });
      }
      syncSaveState();
      if (path === 'venueVisibility' || path === 'venueRevealScheduled') {
        root.querySelector('[data-private-location]').hidden = d.venueVisibility !== 'holders';
        root.querySelector('[data-location-reveal]').hidden = !d.venueRevealScheduled;
        root.querySelector('[data-field="venueRevealAt"]').required = d.venueVisibility === 'holders' && d.venueRevealScheduled === true;
      }
      if (path.startsWith('offers.') && path.endsWith('.unitAmount') && d.registrationMode === 'rsvp-approval') {
        const index = Number(path.split('.')[1]), offer = d.offers[index];
        if (value > 0 && offer.kind === 'admission') { offer.kind = 'upgrade'; offer.maxPerOrder = 1; offer.pools = rsvpUpgradePool(d, crypto.randomUUID().slice(0, 8)); render(); root.querySelector(`[data-field="offers.${index}.unitAmount"]`).closest('details').open = true; message('Paid option changed to a VIP upgrade with separate capacity. An approved RSVP is required.'); }
      }
      if (path === 'paymentPlan.enabled') root.querySelector('[data-plan-settings]').hidden = !value;
      if (path === 'tax.mode') { d.tax.confirmed = false; d.tax.autoConfigure = value === 'automatic'; render(); }
      if (path === 'timezone' || path === 'registrationMode' || path === 'tax.autoConfigure') render();
    } catch (error) { message(error.message, true); input.focus(); }
  }));
  root.querySelectorAll('[data-rich]').forEach(content => {
    content.addEventListener('input', () => set(content.dataset.rich, content.innerHTML));
    content.addEventListener('paste', event => { event.preventDefault(); document.execCommand('insertText', false, event.clipboardData.getData('text/plain')); set(content.dataset.rich, content.innerHTML); });
  });
  root.querySelectorAll('[data-field]').forEach(input => input.addEventListener('input', () => { dirty = true; syncSaveState(); }));
  root.querySelectorAll('[data-format]').forEach(button => button.addEventListener('mousedown', event => { event.preventDefault(); document.execCommand(button.dataset.format, false, button.dataset.value || null); const path = button.closest('[data-rich-target]').dataset.richTarget; set(path, root.querySelector(`[data-rich="${path}"]`).innerHTML); }));
  root.querySelector('form').addEventListener('submit', event => { event.preventDefault(); action(event.submitter, save); });
  root.querySelectorAll('[data-add]').forEach(button => button.onclick = () => {
    const key = button.dataset.add, generated = crypto.randomUUID().slice(0, 8);
    if (key === 'paid-rsvp') {
      d.offers.push(paidRsvpOffer(d, generated)); dirty = true; render();
      root.querySelector(`[data-field="offers.${d.offers.length - 1}.unitAmount"]`).closest('details').open = true;
      message(d.registrationMode === 'rsvp-approval' ? 'VIP upgrade added with separate VIP capacity. Edit its price and stock, then save.' : 'Paid VIP admission added. Guests can choose VIP or free RSVP. Save when ready.'); return;
    }
    const values = { gallery: { assetId: '', alt: '', caption: '', focalX: 50, focalY: 50 }, lineup: { name: 'New artist', genre: '', time: '', image: null },
      sections: { id: generated, type: 'custom', title: 'New section', bodyHtml: '<p>Add event information.</p>', visible: true }, pools: { id: `pool-${generated}`, name: 'New pool', capacity: 100 },
      offers: { ...defaultDraft().offers[0], ...(['rsvp', 'rsvp-approval'].includes(d.registrationMode) ? { unitAmount: 0, maxPerOrder: 1, name: 'RSVP admission' } : { name: 'New ticket' }), id: `ticket-${generated}`, validFrom: d.admissionStartsAt, validUntil: d.endAt, salesEnd: d.endAt, pools: d.pools.length ? { [d.pools[0].id]: 1 } : {} },
      promos: { code: `PROMO-${generated.toUpperCase()}`, type: 'percent', value: 10, limit: 100, startsAt: new Date().toISOString(), endsAt: d.endAt, offerIds: [] } };
    d[key].push(values[key]); dirty = true; render(); if (key === 'offers') { const details = document.querySelector('#event-tickets').querySelectorAll(':scope > details'); details[details.length - 1].open = true; details[details.length - 1].scrollIntoView({ block: 'center', behavior: 'smooth' }); }
  });
  root.querySelectorAll('[data-remove]').forEach(button => button.onclick = () => { d[button.dataset.remove].splice(Number(button.dataset.index), 1); dirty = true; render(); });
  root.querySelectorAll('[data-move]').forEach(button => button.onclick = () => { const index = Number(button.dataset.move), target = index + Number(button.dataset.direction); if (target < 0 || target >= d.sections.length) return; [d.sections[index], d.sections[target]] = [d.sections[target], d.sections[index]]; dirty = true; render(); });
  root.querySelectorAll('[data-clear-media]').forEach(button => button.onclick = () => { const path = button.dataset.clearMedia; if (path.startsWith('gallery.')) d.gallery.splice(Number(path.split('.')[1]), 1); else set(path, null); dirty = true; render(); });
  root.querySelectorAll('[data-upload]').forEach(input => input.onchange = () => action(null, async () => {
    const file = input.files[0]; if (!file) return;
    const status = root.querySelector(`[data-upload-status="${input.dataset.upload}"]`);
    pendingUploads++; root.inert = true; root.setAttribute('aria-busy', 'true'); syncSaveState(); status.textContent = 'Preparing and uploading your image…'; message('Uploading your image…');
    try {
      const asset = await api('staff/media', { eventId: eid, image: await imagePayload(file) }); set(input.dataset.upload, { ...asset, alt: file.name.replace(/\.[^.]+$/, '') }); render(); message('Image uploaded. Save your draft, then publish to show it on the event page.');
    } catch (error) { status.textContent = error.message; status.classList.add('error'); input.value = ''; throw error; }
    finally { pendingUploads--; root.inert = false; root.removeAttribute('aria-busy'); syncSaveState(); }
  }));
  root.querySelectorAll('[data-media-thumb]').forEach(async image => { try { if (!image.dataset.mediaThumb) return; const blob = await api('staff/media/view', { eventId: eid, assetId: image.dataset.mediaThumb }, true), url = URL.createObjectURL(blob); image.src = url; image.onload = () => URL.revokeObjectURL(url); } catch { image.alt = 'Image unavailable'; } });
  root.querySelectorAll('[data-event-action]').forEach(button => button.onclick = () => action(button, async () => {
    const command = button.dataset.eventAction;
    if (command === 'publish') {
      if (publishing || !root.querySelector('form').reportValidity()) return;
      publishing = true; root.inert = true; root.setAttribute('aria-busy', 'true'); syncSaveState();
    }
    try {
      if (command === 'history') {
        const versions = await api('staff/revisions', { eventId: eid }), content = dialog(`<h2>Content history</h2><p>Restoring changes page content and theme. Ticket prices, capacity and financial records keep their current values.</p>${versions.map(v => `<p class="revision-row">Revision ${v.revision} · ${esc(new Date(v.savedAt).toLocaleString())} <button class="button button-quiet" data-restore="${v.revision}">Restore content</button></p>`).join('')}`);
        content.querySelectorAll('[data-restore]').forEach(b => b.onclick = () => action(b, async () => { await api('staff/restore', { eventId: eid, revision: record.revision, restoreRevision: Number(b.dataset.restore) }); document.querySelector('#ticketing-dialog').close(); await selectEvent(eid, true); })); return;
      }
      d.gallery = d.gallery.filter(m => m.assetId);
      if (dirty) await save();
      if (command === 'preview') { const result = await api('staff/preview', { eventId: eid }); const content = dialog('<h2>Private event preview</h2><iframe title="Event landing page preview" sandbox="allow-same-origin"></iframe>'); content.querySelector('iframe').srcdoc = result.html; return; }
      if (command === 'duplicate') { const result = await api('staff/duplicate', { eventId: eid }); await loadEvents(); document.querySelector('#staff-event').value = result.id; await selectEvent(result.id, true); return; }
      const currentView = studio;
      await api('staff/publish', { eventId: eid, revision: record.revision, publicationVersion: record.calendarSequence || 0, action: command }); await loadEvents(); document.querySelector('#staff-event').value = eid; await selectEvent(eid, currentView); message(`Event ${command === 'publish' ? 'published' : command === 'unpublish' ? 'unpublished' : command === 'archive' ? 'archived' : 'cancelled'}.`);
    } finally { if (command === 'publish') { publishing = false; root.inert = false; root.removeAttribute('aria-busy'); syncSaveState(); } }
  }));
  root.querySelectorAll('[data-save-ticket-types]').forEach(button => button.onclick = () => action(button, async () => {
    if (!root.querySelector('form').reportValidity()) return;
    const result = await save(); message(result.appliedToPublicPage ? 'Ticket types saved. The public page is updated.' : 'Ticket types saved. Publish the event in Event Studio when ready.');
  }));
  root.querySelectorAll('fieldset').forEach(section => {
    const name = section.querySelector('legend')?.textContent;
    section.id = { 'The essentials': 'event-details', 'Venue & directions': 'event-venue', 'Artwork & gallery': 'event-artwork', 'Page theme': 'event-theme', 'Lineup & set times': 'event-lineup', 'Page sections': 'event-sections', 'Capacity pools': 'event-capacity', 'Ticket types & passes': 'event-tickets', 'Payment plans': 'event-payment-plans', 'Promotions': 'event-promotions', 'Event tax setup': 'event-tax', 'Reminders & waitlist': 'event-engagement' }[name] || '';
    if (!studio) {
      const group = document.createElement('details'), summary = document.createElement('summary'); group.className = 'ticket-settings-group'; group.dataset.section = section.id; summary.textContent = name;
      group.open = groups.length ? expanded.has(section.id) : section.id === 'event-tickets';
      section.replaceWith(group); group.append(summary, section);
    }
  });
  root.querySelectorAll('.studio-navigation a').forEach(link => link.addEventListener('click', () => {
    const section = root.querySelector(link.getAttribute('href')); if (section?.parentElement.classList.contains('ticket-settings-group')) section.parentElement.open = true;
  }));
  syncSaveState();
}
// Marks the dashboard section being read so the sticky section links double as a "you are here".
let sectionObserver;
function watchSections(nav) {
  sectionObserver?.disconnect(); if (!nav || !('IntersectionObserver' in window)) return;
  const links = new Map([...nav.querySelectorAll('a')].map(link => [document.querySelector(link.getAttribute('href')), link])), visible = new Set();
  links.delete(null);
  sectionObserver = new IntersectionObserver(entries => {
    entries.forEach(entry => entry.isIntersecting ? visible.add(entry.target) : visible.delete(entry.target));
    const current = [...links.keys()].filter(section => visible.has(section)).pop();
    if (current) links.forEach((link, section) => section === current ? link.setAttribute('aria-current', 'true') : link.removeAttribute('aria-current'));
  }, { rootMargin: '-140px 0px -65% 0px' });
  links.forEach((_, section) => sectionObserver.observe(section));
}
async function dashboard() {
  const eventId = document.querySelector('#staff-event').value; if (!eventId) throw new Error('Choose an event first.');
  const data = await api('staff/performance', { eventId }), { gross, tax, refunds, fees, pendingFees, provisional, proceeds, discounts } = data.summary;
  const root = document.querySelector('#event-dashboard');
  if (['free', 'door'].includes(record?.draft.registrationMode) && !data.summary.orderCount && data.summary.ready) {
    root.innerHTML = `<h2>Event overview</h2><p>${record.draft.registrationMode === 'door' ? 'Pay at the door — admission is handled at the venue. No online sales or RSVP.' : 'Free entry — guests can simply show up. No ticket or RSVP is required.'}</p><nav class="studio-navigation" aria-label="Event dashboard sections"><a href="#event-guestlist">Guest list</a><a href="#event-ticket-settings">Event setup</a></nav><section id="event-guestlist" aria-label="Event guest list"></section><section id="event-ticket-settings" aria-label="Event setup"></section>`;
    render(); await adminGuestList(root.querySelector('#event-guestlist'), eventId); return;
  }
  const stat = ([label, value]) => `<div class="ticket-stat"><span>${esc(label)}</span><strong>${esc(value)}</strong></div>`;
  const pool = p => {
    const share = value => `${p.capacity ? Math.min(100, value / p.capacity * 100) : 0}%`, left = p.capacity - p.sold - p.held, checkout = p.held - (p.planned || 0);
    return `<div class="inventory-row"><div class="inventory-line"><strong>${esc(p.name)}</strong><span>${p.sold} of ${p.capacity} sold</span></div><div class="inventory-meter" aria-hidden="true"><i style="width:${share(p.sold)}"></i>${p.planned ? `<i class="is-planned" style="width:${share(p.planned)}"></i>` : ''}<i class="is-held" style="width:${share(checkout)}"></i></div><p>${left} available${p.planned ? ` · ${p.planned} on payment plans` : ''} · ${checkout} reserved in checkout</p></div>`;
  };
  root.innerHTML = `${record ? '<nav class="studio-navigation" aria-label="Event dashboard sections"><a href="#event-performance">Overview</a><a href="#event-rsvps">RSVPs</a><a href="#event-order-list">Orders</a><a href="#event-guestlist">Guest list</a><a href="#event-plans" hidden>Payment plans</a><a href="#event-ticket-settings">Ticketing setup</a></nav>' : ''}<section id="event-performance" aria-label="Event performance"><h2>Orders & event performance</h2>
  <div class="performance-figures"><div class="ticket-stat-grid">${[['Gross sales', money(gross)], ['Sales after refunds', money(gross - refunds)], [provisional ? 'Provisional proceeds before operating costs' : 'Proceeds before operating costs', money(proceeds)], ['Tickets issued', data.summary.tickets]].map(stat).join('')}</div>
  <div class="ticket-stat-grid stat-details">${[['Paid orders', data.summary.paidOrders], ['Total refunds (including unmapped)', money(refunds)], ['Discounts', money(discounts)], ['Inclusive tax', money(tax)], [pendingFees ? 'Confirmed Stripe payment fees' : 'Stripe payment fees', money(fees)], ['Cash sales', money(data.summary.cash)], ['Comps', data.summary.comps], ...(data.plans?.open ? [['Collected on open payment plans (incl. fees)', money(data.plans.collected + data.plans.fees)], ['Still scheduled on payment plans', money(data.plans.scheduled)]] : [])].map(stat).join('')}</div></div>
  ${provisional ? `<p class="revenue-note" role="status">Proceeds are provisional.${pendingFees ? ` Stripe fees are still pending for ${pendingFees} paid order${pendingFees === 1 ? '' : 's'}.` : ''} Payment reviews and unmapped refunds must be resolved before final reconciliation.</p>` : ''}
  ${data.plans?.open ? `<p class="revenue-note">Payment plan money counts as a sale only when a plan is paid off. ${esc(data.plans.open)} open plan${data.plans.open === 1 ? ' holds' : 's hold'} ${esc(data.plans.tickets)} ticket${data.plans.tickets === 1 ? '' : 's'}.</p>` : ''}
  <section class="revenue-panel" aria-label="Revenue tracking"></section>
  ${data.pools.length ? `<h3>Inventory</h3><div class="inventory">${data.pools.map(pool).join('')}</div>` : ''}</section>
  ${record ? '<section id="event-rsvps" aria-label="Event RSVPs"></section>' : ''}<section id="event-order-list" aria-label="Event orders"></section>${record ? '<section id="event-guestlist" aria-label="Event guest list"></section>' : ''}<section id="event-plans" aria-label="Event payment plans" hidden></section>${record ? '<section id="event-ticket-settings" aria-label="Event ticketing setup"></section>' : ''}`;
  const graph = root.querySelector('.revenue-panel');
  root.querySelector('h2').insertAdjacentHTML('afterend', `<div class="ticket-toolbar"><button class="button button-quiet" id="performance-refresh">Refresh performance</button><span class="toolbar-note">${data.summary.updatedAt ? `Summary updated ${esc(new Date(data.summary.updatedAt).toLocaleString())}. Recent payments may take a few seconds to appear.` : 'Waiting for revenue summary.'}</span></div>`);
  root.querySelector('#performance-refresh').onclick = e => action(e.currentTarget, dashboard);
  revenueChart(graph, data.summary.revenue, data.summary.revenue.timezone);
  if (!data.summary.ready) {
    graph.hidden = true; root.querySelector('.performance-figures').hidden = true;
    root.querySelector('h2').insertAdjacentHTML('afterend', '<p role="status">Revenue history is being prepared in the background. <button class="button button-quiet" id="summary-refresh">Refresh totals</button></p>');
    root.querySelector('#summary-refresh').onclick = e => action(e.currentTarget, dashboard);
    setTimeout(() => { if (document.querySelector('#staff-event').value === eventId && !studio && root.querySelector('#summary-refresh')?.isConnected) action(null, dashboard); }, 2000);
  }
  await eventOrders(root.querySelector('#event-order-list'), eventId, {
    refresh: dashboard, openEvent: selectEvent,
    exportOrders: async () => download(await api('staff/export', { eventId }, true), 'Pluto-orders.csv'),
    retry: globalAdmin ? async () => { await api('staff/retry', { eventId }); message('Recovery queued. Check System health for progress.'); } : undefined,
  });
  if (record) render();
  if (record) {
    const showRsvps = ['rsvp', 'rsvp-approval'].includes(record.draft.registrationMode) || data.summary.rsvpTotal > 0;
    root.querySelector('#event-rsvps').hidden = !showRsvps;
    root.querySelector('a[href="#event-rsvps"]').hidden = !showRsvps;
    if (showRsvps) await adminRsvps(root.querySelector('#event-rsvps'), eventId, data.summary, dashboard);
  }
  if (record) await adminGuestList(root.querySelector('#event-guestlist'), eventId);
  if (record?.draft.registrationMode === 'tickets' || record?.draft.paymentPlan?.enabled) await adminPlans(root.querySelector('#event-plans'), eventId).catch(() => undefined);
  watchSections(root.querySelector('.studio-navigation'));
}
async function cash() {
  const eventId = document.querySelector('#staff-event').value; if (!eventId) throw new Error('Choose an event first.');
  const event = await api('staff/cash-options', { eventId }), content = dialog(`<h2>Cash sale or guest-list comp</h2><form id="cash-form"><label>Guest name <input name="name" required></label><label>Guest email <input name="email" type="email" required></label>${event.offers.map(o => `<label>${esc(o.name)} · ${money(o.unitAmount)}<input name="offer-${esc(o.id)}" type="number" min="0" max="${o.maxPerOrder}" value="0"></label>`).join('')}<label>Promo code <input name="promoCode"></label><label>Cash received (USD)<input name="cash" type="number" min="0" step="0.01" value="0"></label><label class="check-field"><input name="comp" type="checkbox"> <span>Issue complimentary tickets</span></label><fieldset class="comp-fields" hidden><legend>Who is the comp for?</legend><div class="comp-choices">${[['guest', 'Guest'], ['artist', 'Artist'], ['vendor', 'Vendor'], ['crew', 'Crew'], ['other', 'Other']].map(([value, name]) => `<label class="comp-choice"><input type="radio" name="compCategory" value="${value}"> ${name}</label>`).join('')}</div><label>Comp reason <input name="reason" maxlength="500" placeholder="e.g. Headliner +1, food truck staff"></label></fieldset>${event.taxMode === 'automatic' ? `<fieldset><legend>US billing details for cash tax</legend><label>Street<input name="taxLine1"></label><label>City<input name="taxCity"></label><label>State code<input name="taxState" maxlength="2"></label><label>ZIP<input name="taxPostalCode" maxlength="10"></label></fieldset>` : ''}<button class="button button-primary">Issue tickets</button></form>`);
  const compBox = content.querySelector('input[name="comp"]'), compFields = content.querySelector('.comp-fields');
  const syncComp = () => { compFields.hidden = !compBox.checked; compFields.querySelectorAll('input').forEach(input => { input.required = compBox.checked; }); };
  compBox.addEventListener('change', syncComp);
  const pendingKey = `pluto-cash-attempt-${eventId}`;
  let frozen = JSON.parse(localStorage.getItem(pendingKey) || 'null');
  if (frozen) {
    if (frozen.comp) { compBox.checked = true; syncComp(); const pick = [...compFields.querySelectorAll('input[name="compCategory"]')].find(input => input.value === frozen.compCategory); if (pick) pick.checked = true; compFields.querySelector('input[name="reason"]').value = frozen.reason || ''; }
    content.querySelector('form').querySelectorAll('input').forEach(input => { input.disabled = true; });
    content.querySelector('form button').textContent = 'Resume previous issuance';
    content.querySelector('h2').insertAdjacentHTML('afterend', `<p>Resume the saved issuance for ${esc(frozen.name)} (${esc(frozen.email)}). This reuses the original attempt.</p>`);
  }
  content.querySelector('form').onsubmit = e => { e.preventDefault(); action(e.submitter, async () => {
    const data = new FormData(e.target); frozen ??= { eventId, accessKey: accessKey(), name: data.get('name'), email: data.get('email'), items: event.offers.filter(o => Number(data.get(`offer-${o.id}`)) > 0).map(o => ({ offerId: o.id, quantity: Number(data.get(`offer-${o.id}`)) })), promoCode: data.get('promoCode'), comp: data.has('comp'), ...(data.has('comp') ? { compCategory: data.get('compCategory') } : {}), reason: data.has('comp') ? data.get('reason') : '', cashReceived: Math.round(Number(data.get('cash')) * 100), ...Object.fromEntries(['taxLine1', 'taxCity', 'taxState', 'taxPostalCode'].map(k => [k, data.get(k) || ''])) };
    localStorage.setItem(pendingKey, JSON.stringify(frozen));
    let result;
    try { result = await api('staff/cash', frozen); }
    catch (error) {
      if ([400, 409].includes(error.status)) {
        const attempt = await api('checkout-attempt', { accessKey: frozen.accessKey }).catch(() => null);
        if (attempt?.exists === false) { localStorage.removeItem(pendingKey); frozen = null; content.querySelectorAll('input').forEach(input => { input.disabled = false; }); }
      }
      throw error;
    }
    localStorage.removeItem(pendingKey); localStorage.setItem(`pluto-order-${result.orderId}`, frozen.accessKey); content.innerHTML = `<h2>Tickets issued</h2><p>${money(result.total)} · ${esc(stateLabel(result.status))}</p><a class="button button-primary" href="/app/tickets?order=${esc(result.orderId)}" target="_blank" rel="noopener">Open tickets for guest</a>`;
  }); };
}
async function roles() {
  const eventId = document.querySelector('#staff-event').value; if (!eventId) throw new Error('Choose an event first.');
  const content = dialog(`<h2>Staff access & attribution</h2><form id="roles-form"><label>Firebase staff UID <input name="uid" required></label><fieldset class="role-fields"><legend>Roles</legend><div class="role-choices">${['manager', 'cash', 'refund', 'admission', 'promoter'].map(role => `<label class="check-field"><input type="checkbox" name="role" value="${role}"> <span>${stateLabel(role)}</span></label>`).join('')}</div></fieldset><label>Promoter ID (for promoter role) <input name="promoterId"></label><button class="button button-primary">Save event-scoped access</button><p>Clear every role to remove access.</p></form><form id="promoter-form"><h3>Promoter link</h3><label>Promoter ID <input name="promoterId" required></label><label class="check-field"><input name="active" type="checkbox" checked> <span>Active</span></label><button class="button button-primary">Save promoter link</button></form><p id="promoter-link"></p>`);
  content.querySelector('#roles-form').onsubmit = e => { e.preventDefault(); action(e.submitter, async () => { const data = new FormData(e.target); await api('staff/roles', { eventId, uid: data.get('uid'), roles: data.getAll('role'), promoterId: data.get('promoterId') }); message('Staff access updated.'); }); };
  content.querySelector('#promoter-form').onsubmit = e => { e.preventDefault(); action(e.submitter, async () => { const data = new FormData(e.target), promoterId = data.get('promoterId'); await api('staff/promoter', { eventId, promoterId, active: data.has('active') }); const selected = events.find(event => event.id === eventId); content.querySelector('#promoter-link').textContent = `${location.origin}/events/${selected.slug}?ref=${promoterId}`; }); };
}
export function initEditor() {
  document.querySelector('#history-event-filter')?.addEventListener('change', renderEventHistory);
  document.querySelector('#event-history')?.addEventListener('toggle', event => { if (event.target.open && !document.querySelector('#events-index').hidden) loadCardFlyers(event.target); });
  bind('#event-new', async () => { const eid = crypto.randomUUID(); await api('staff/save', { eventId: eid, draft: defaultDraft(), revision: 0 }); await loadEvents(); document.querySelector('#staff-event').value = eid; await selectEvent(eid, true); });
  document.querySelector('#staff-event')?.addEventListener('change', event => action(null, async () => { if (dirty) { event.target.value = record.id; message('Save your draft before switching events.', true); return; } await selectEvent(event.target.value); }));
  bind('#event-studio', () => selectEvent(document.querySelector('#staff-event').value, true));
  bind('#event-communications', () => communicationsPanel(document.querySelector('#staff-event').value));
  bind('#event-waitlist', () => waitlistPanel(document.querySelector('#staff-event').value));
  bind('#event-attendance', () => attendancePanel(document.querySelector('#staff-event').value));
  bind('#event-orders', async () => { if (dirty) await save(); await selectEvent(document.querySelector('#staff-event').value); });
  bind('#orders-all', showAllOrders);
  bind('#system-health', showHealth);
  setInterval(healthBadge, 60000);
  bind('#events-back', async () => { if (dirty) await save(); record = null; allOrdersMode = false; document.querySelector('#all-orders-view').hidden = true; document.querySelector('#all-orders-view').replaceChildren(); document.querySelector('#staff-event').value = ''; document.querySelector('#event-workspace').hidden = true; document.querySelector('#events-index').hidden = false; setTab('events'); history.replaceState(null, '', '/tickets/admin'); await loadEvents(); });
  bind('#event-cash', cash); bind('#event-roles', roles);
  bind('#event-scanner-pins', scannerPins);
  bind('#event-promoter-stats', async () => { const data = await api('staff/promoter-stats', { eventId: document.querySelector('#staff-event').value }); document.querySelector('#event-dashboard').innerHTML = `<h2>Your promoter performance</h2><p>${esc(data.promoterId)}</p><div class="ticket-stat-grid">${[['Attributed orders', data.orders], ['Ticket units', data.tickets], ['Gross', money(data.gross)], ['Refunds', money(data.refunds)]].map(([label, value]) => `<div class="ticket-stat"><span>${esc(label)}</span><strong>${esc(value)}</strong></div>`).join('')}</div>`; });
  window.addEventListener('beforeunload', event => { if (dirty) { event.preventDefault(); event.returnValue = ''; } });
}
