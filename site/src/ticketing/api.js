import { message, syncMessageLayer } from './messages.js';
import { appCheckHeaders } from '../app-check.js';
export { message, initMessages } from './messages.js';
export let user = null;
export let scannerSession = null;
export function setScannerSession(value) { scannerSession = value; }
const scannerPaths = new Set(['staff/scan', 'staff/manifest', 'staff/scan-review', 'staff/guestlist', 'staff/guestlist/arrive', 'staff/attendance', 'staff/attendance/move', 'scanner/session', 'scanner/logout']);
export const money = cents => new Intl.NumberFormat('en-US', { style: 'currency', currency: 'USD' }).format((cents || 0) / 100);
export const esc = value => String(value ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
// Stored states such as "pending-approval" read as "Pending approval" everywhere staff see them.
export const stateLabel = value => { const text = String(value || '').replaceAll('-', ' ').trim(); return text ? text[0].toUpperCase() + text.slice(1) : '—'; };
export const statePill = (value, text = stateLabel(value)) => value ? `<span class="status-pill status-${esc(String(value).toLowerCase().replace(/[^a-z-]/g, '-'))}">${esc(text)}</span>` : '—';
export const accessKey = () => [...crypto.getRandomValues(new Uint8Array(32))].map(n => n.toString(16).padStart(2, '0')).join('');
let clientId;
function clientIdentity() {
  if (clientId) return clientId;
  try { const saved = localStorage.getItem('pluto-ticket-client'); if (/^[a-f0-9]{64}$/.test(saved || '')) return clientId = saved; } catch { /* Ticketing also works when storage is restricted. */ }
  clientId = accessKey(); try { localStorage.setItem('pluto-ticket-client', clientId); } catch { /* Retain the in-memory counter identity. */ }
  return clientId;
}
export function setUser(value) { user = value; }
let checkoutSession = null, checkoutReady = Promise.resolve();
const checkoutPaths = new Set(['checkout', 'plan/quote', 'plan/checkout', 'plan/cancel', 'plan/view', 'rsvp', 'rsvp/verification', 'rsvp/upgrade/verification', 'rsvp/upgrade-access', 'waitlist/verification', 'waitlist/join', 'order', 'cancel', 'checkout-attempt']);
export function setCheckoutSession(value) { checkoutSession = value; }
export function setCheckoutReady(value) { checkoutReady = value; }
export async function api(path, body = {}, binary = false) {
  if (checkoutPaths.has(path)) await checkoutReady;
  const checkoutToken = checkoutPaths.has(path) ? checkoutSession?.token : '';
  const scannerToken = scannerPaths.has(path) ? scannerSession?.token : '', token =
    path !== 'native-checkout/redeem' && !(checkoutPaths.has(path) && checkoutSession) && !scannerToken && user ? await user.getIdToken() : '';
  const appCheck = await appCheckHeaders(path);
  const response = await fetch(`/tickets/api/${path}`, { method: 'POST', headers: { 'Content-Type': 'application/json', 'X-Pluto-Client': clientIdentity(), ...appCheck, ...(checkoutToken ? { 'X-Pluto-Checkout': checkoutToken } : {}), ...(token ? { Authorization: `Bearer ${token}` } : {}), ...(scannerToken ? { 'X-Pluto-Scanner': scannerToken } : {}) },
    body: JSON.stringify(body), credentials: 'same-origin', cache: 'no-store', signal: AbortSignal.timeout(45000) });
  if (!response.ok) { const detail = await response.json().catch(() => ({})); const error = new Error(detail.error || 'The request could not be confirmed. Please retry.'); error.status = response.status; error.code = detail.code || '';
    if (scannerToken && [401, 403].includes(response.status)) window.dispatchEvent(new Event('pluto-scanner-denied'));
    throw error; }
  return binary ? response.blob() : response.json();
}
export async function action(button, fn) {
  if (button?.disabled) return;
  if (button) button.disabled = true;
  try { await fn(); } catch (error) { message(error.message, true); } finally { if (button) button.disabled = false; }
}
export function download(blob, filename) {
  const url = URL.createObjectURL(blob), link = document.createElement('a'); link.href = url; link.download = filename; link.click(); setTimeout(() => URL.revokeObjectURL(url), 60000);
}
export function dialog(html) {
  const node = document.querySelector('#ticketing-dialog-content'); node.innerHTML = html;
  const modal = document.querySelector('#ticketing-dialog'); if (!modal.open) modal.showModal(); syncMessageLayer(); return node;
}
export function bind(selector, fn) { document.querySelector(selector)?.addEventListener('click', event => action(event.currentTarget, () => fn(event))); }
