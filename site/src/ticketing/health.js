import { action, api, esc } from './api.js';
import { openOrder } from './orders.js';
const date = value => value ? new Date(value).toLocaleString() : 'No successful run yet';
// The same problem on many orders is one heading with its orders listed below, critical first.
function groups(issues) {
  const byTitle = new Map();
  for (const issue of issues) { const key = `${issue.severity}:${issue.title}`; byTitle.set(key, [...(byTitle.get(key) || []), issue]); }
  return [...byTitle.values()].sort((a, b) => (b[0].severity === 'critical') - (a[0].severity === 'critical'));
}
const issueRow = (i, shared) => `<article class="health-issue ${i.severity}" data-health-issue="${esc(i.id)}"><div>${shared ? '' : `<p>${esc(i.detail)}</p>`}<p class="health-since">Since ${esc(date(i.at))}</p></div><div class="ticket-toolbar">${i.orderId ? `<button class="button button-quiet" data-health-order="${esc(i.orderId)}">Open order</button>` : ''}${i.jobId && ['email', 'webhook', 'refund'].includes(i.kind) ? `<button class="button button-quiet" data-health-retry="${esc(i.jobId)}" data-kind="${esc(i.kind)}">Retry safely</button>` : ''}</div></article>`;
function group(issues) {
  const [first] = issues, shared = issues.every(issue => issue.detail === first.detail);
  return `<details class="health-group ${esc(first.severity)}" open><summary><strong>${esc(first.title)}</strong> <span class="status-pill status-${esc(first.severity)}">${first.severity === 'critical' ? 'Critical' : 'Warning'}${issues.length > 1 ? ` · ${issues.length}` : ''}</span></summary>${shared ? `<p>${esc(first.detail)}</p>` : ''}<div class="health-rows">${issues.map(issue => issueRow(issue, shared)).join('')}</div></details>`;
}
export async function healthDashboard(root, openEvent) {
  root.innerHTML = '<h2>System health</h2><p>Checking ticketing operations…</p>';
  async function draw(refresh = false) {
    const data = await api('staff/health', { refresh });
    if (!root.isConnected || root.hidden || new URL(location.href).searchParams.get('view') !== 'health') return;
    root.innerHTML = `<div class="workspace-heading"><div><h2>System health</h2><p>Check delivery, payment reconciliation and ticket issuance before opening the doors.</p></div><button class="button button-primary" data-health-refresh>Run health check</button></div><p role="status">Checked ${esc(date(data.checkedAt))} · Last successful maintenance ${esc(date(data.maintenance.completedAt))}</p><div class="ticket-stat-grid">${[['Critical alerts', data.counts.critical], ['Warnings', data.counts.warning], ['Pending payment events', data.counts.pendingWebhooks], ['Unresolved refunds', data.counts.pendingRefunds], ['Emails waiting', data.counts.pendingEmails]].map(([label, value]) => `<div class="ticket-stat"><span>${label}</span><strong>${esc(value)}</strong></div>`).join('')}</div><p>${data.checkedPaidOrders} confirmed orders checked for ticket issuance.${data.truncated ? ' Coverage is limited; continue review in All Orders.' : ''}</p><div class="health-issues">${data.issues.length ? groups(data.issues).map(group).join('') : '<div class="empty-state"><h3>No active alerts found.</h3><p>The checked queues and ticket allocations are healthy.</p></div>'}</div><p class="revenue-note">Email “sent” means accepted by the provider. Delivery tracking appears after the Resend webhook is enabled. Offline door devices still need to synchronize.</p>`;
    const button = document.querySelector('#system-health');
    if (button) button.innerHTML = `System health${data.issues.length ? ` <span class="tab-count">${data.issues.length}<span class="admin-sr-only"> alerts</span></span>` : ''}`;
    root.querySelector('[data-health-refresh]').onclick = e => action(e.currentTarget, () => draw(true));
    root.querySelectorAll('[data-health-order]').forEach(b => b.onclick = () => action(b, () => openOrder(b.dataset.healthOrder, { openEvent, refresh: () => draw(true) })));
    root.querySelectorAll('[data-health-retry]').forEach(b => b.onclick = () => action(b, async () => { await api('staff/health/retry', { kind: b.dataset.kind, jobId: b.dataset.healthRetry }); await draw(true); }));
  }
  await draw();
}
