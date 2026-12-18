// The page Claude opens when Nieman connects the admin connector. It signs in
// with Google (nothing is remembered on the page), shows exactly what Claude
// will be able to do, and only continues on Allow. No inline scripts.
import type { WebConfig } from '../deployment-config';

const escapeHtml = (value: string) => value.replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' })[c]!);

export function consentPolicy(authDomain = '') {
  return [
    "default-src 'self'",
    "script-src 'self' https://www.gstatic.com/firebasejs/ https://apis.google.com",
    "connect-src 'self' https://identitytoolkit.googleapis.com https://securetoken.googleapis.com https://www.googleapis.com",
    `frame-src https://apis.google.com https://accounts.google.com${authDomain ? ` https://${authDomain}` : ' https://*.firebaseapp.com'}`,
    "img-src 'self' data:", "style-src 'self'", "object-src 'none'", "base-uri 'none'", "form-action 'none'", "frame-ancestors 'none'",
  ].join('; ');
}

function shell(title: string, content: string, head = '') {
  return `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex"><title>${escapeHtml(title)}</title><link rel="stylesheet" href="/mcp/oauth/consent.css">${head}</head>
<body><main class="card">${content}</main></body></html>`;
}

export function errorPage(message: string) {
  return shell('Pluto admin connector', `<h1>Pluto admin connector</h1><p>${escapeHtml(message)}</p>`);
}

export function consentPage(input: { request: string; redirectHost: string; web: WebConfig; environment: string }) {
  const config = JSON.stringify({ apiKey: input.web.apiKey, authDomain: input.web.authDomain, projectId: input.web.projectId, appId: input.web.appId }).replace(/</g, '\\u003c');
  return shell('Connect Claude to Pluto', `
<p class="eyebrow">Pluto Events${input.environment === 'staging' ? ' · STAGING' : ''}</p>
<h1>Connect Claude to Pluto admin</h1>
<div data-consent data-request="${escapeHtml(input.request)}">
  <p>Claude is asking to manage festival content for you. After you allow it, Claude will be able to:</p>
  <ul>
    <li>Read festival lineups, schedules, vendors, info pages and updates</li>
    <li>Edit those, but only after showing you a preview you approve in the chat</li>
    <li>Post festival updates now or schedule them, including push notifications</li>
    <li>Read ticket sales and check-in numbers</li>
  </ul>
  <p class="never">It can never touch orders, refunds, payments, tickets or user accounts.</p>
  <p class="status" data-status role="status" aria-live="polite"></p>
  <div data-step="signin"><button type="button" class="primary" data-signin>Sign in with Google</button></div>
  <div data-step="confirm" hidden>
    <p>Signed in as <strong data-who></strong>.</p>
    <div class="actions"><button type="button" class="primary" data-allow>Allow</button><button type="button" data-deny>Cancel</button></div>
  </div>
  <p class="fine">You'll be sent back to <strong>${escapeHtml(input.redirectHost)}</strong>. Access lasts until you disconnect it in Claude or are removed from the admin connector list. Every action is logged.</p>
</div>
<noscript><p>Turn on JavaScript to sign in.</p></noscript>`,
  `<script id="firebase-config" type="application/json">${config}</script><script type="module" src="/mcp/oauth/consent.js"></script>`);
}

export const consentScript = `const sdk = 'https://www.gstatic.com/firebasejs/12.1.0';
const root = document.querySelector('[data-consent]');
const status = root.querySelector('[data-status]');
const say = text => { status.textContent = text; };
const step = name => root.querySelectorAll('[data-step]').forEach(el => { el.hidden = el.dataset.step !== name; });
const buttons = () => root.querySelectorAll('button');
let user = null;
const config = JSON.parse(document.getElementById('firebase-config').textContent);
const [{ initializeApp }, a] = await Promise.all([import(sdk + '/firebase-app.js'), import(sdk + '/firebase-auth.js')]);
const auth = a.initializeAuth(initializeApp(config), { persistence: a.inMemoryPersistence, popupRedirectResolver: a.browserPopupRedirectResolver });
async function post(path, body) {
  const response = await fetch('/mcp/oauth/' + path, { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body), cache: 'no-store', credentials: 'omit' });
  const result = await response.json().catch(() => ({}));
  if (!response.ok || !result.redirect) throw new Error(result.error_description || 'Something went wrong. Try again.');
  return result.redirect;
}
async function busy(work) {
  buttons().forEach(b => { b.disabled = true; });
  try { await work(); } catch (error) { say(error.message || 'Something went wrong. Try again.'); buttons().forEach(b => { b.disabled = false; }); }
}
root.querySelector('[data-signin]').addEventListener('click', () => busy(async () => {
  say('');
  const provider = new a.GoogleAuthProvider();
  provider.setCustomParameters({ prompt: 'select_account' });
  try { user = (await a.signInWithPopup(auth, provider)).user; }
  catch { throw new Error('Google sign-in did not finish. Try again.'); }
  root.querySelector('[data-who]').textContent = user.email || user.displayName || 'your account';
  step('confirm');
  buttons().forEach(b => { b.disabled = false; });
}));
root.querySelector('[data-allow]').addEventListener('click', () => busy(async () => {
  say('Checking your access…');
  const redirect = await post('approve', { request: root.dataset.request, idToken: await user.getIdToken() });
  await a.signOut(auth);
  say('Connected. Returning to Claude…');
  location.assign(redirect);
}));
root.querySelector('[data-deny]').addEventListener('click', () => busy(async () => {
  await a.signOut(auth).catch(() => {});
  location.assign(await post('deny', { request: root.dataset.request }));
}));
`;

export const consentStyles = `:root{color-scheme:dark;--bg:#1b1020;--card:#2a1a31;--text:#f4ecf6;--muted:#c9b8cf;--accent:#ffb45c}
*{box-sizing:border-box}body{margin:0;min-height:100vh;display:grid;place-items:center;background:var(--bg);color:var(--text);font:16px/1.5 system-ui,-apple-system,Segoe UI,sans-serif;padding:24px}
.card{max-width:520px;width:100%;background:var(--card);border-radius:16px;padding:28px;box-shadow:0 10px 40px #0006}
h1{font-size:1.5rem;margin:.2em 0 .6em}.eyebrow{color:var(--accent);text-transform:uppercase;letter-spacing:.08em;font-size:.8rem;margin:0}
ul{padding-left:1.2em}li{margin:.3em 0}.never{color:var(--muted)}.fine{color:var(--muted);font-size:.85rem;margin-top:1.5em}
.status{min-height:1.5em;color:var(--accent)}button{font:inherit;padding:.7em 1.3em;border-radius:999px;border:1px solid var(--muted);background:transparent;color:var(--text);cursor:pointer}
button.primary{background:var(--accent);color:#1b1020;border-color:var(--accent);font-weight:600}button:disabled{opacity:.6;cursor:wait}.actions{display:flex;gap:12px}
`;
