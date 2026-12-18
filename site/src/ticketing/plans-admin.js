import { action, api, dialog, esc, message, money } from './api.js';

const statusLabels = { active: 'On track', 'past-due': 'Payment failed', 'paying-off': 'Paid off · issuing tickets', paid: 'Paid off', cancelled: 'Cancelled to credit', refunded: 'Refunded' };

/** Staff view of an event's payment plans with cancel, refund and extend actions. */
export async function adminPlans(root, eventId) {
  const data = await api('staff/plans', { eventId });
  const { summary, plans } = data;
  if (!plans.length) { root.hidden = true; document.querySelector('a[href="#event-plans"]')?.setAttribute('hidden', ''); return; }
  root.hidden = false; document.querySelector('a[href="#event-plans"]')?.removeAttribute('hidden');
  root.innerHTML = `<h2>Payment plans</h2><div class="ticket-stat-grid">${[['Active plans', summary.active], ['Past due', summary.pastDue], ['Tickets on plans', summary.tickets], ['Collected so far', money(summary.collected)], ['Still scheduled', money(summary.scheduled)]].map(([label, value]) => `<div class="ticket-stat"><span>${esc(label)}</span><strong>${esc(value)}</strong></div>`).join('')}</div>
  <p>Plan tickets hold inventory and count toward sales once the plan is paid off. A plan that stays unpaid 10 days after a failed payment is cancelled automatically: its spot goes back on sale and what the buyer paid, minus the plan fee, becomes 12-month ticket credit.</p>
  <div class="ticket-toolbar"><label>Show<select class="plan-filter"><option value="live">Active and past due</option><option value="past-due">Past due only</option><option value="all">All plans</option></select></label><button type="button" class="button button-quiet plan-refresh">Refresh plans</button></div><div class="plan-rows" tabindex="0" role="region" aria-label="Payment plans"></div>`;
  const filter = root.querySelector('.plan-filter');
  if (!summary.active) filter.value = 'all';
  const draw = () => {
    const rows = plans.filter(p => filter.value === 'all' || (filter.value === 'past-due' ? p.status === 'past-due' : ['active', 'past-due'].includes(p.status)));
    root.querySelector('.plan-rows').innerHTML = rows.length ? rows.map(p => `<article class="guest-row plan-row" data-status="${esc(p.status)}"><div><strong>${esc(p.name)}</strong><p>${esc(p.email)}</p>
      <p>${esc(statusLabels[p.status] || p.status)} · ${esc(p.cadence === 'biweekly' ? 'Every 2 weeks' : 'Monthly')} · ${esc(p.tickets.length)} ticket${p.tickets.length === 1 ? '' : 's'}</p>
      <p>${esc(money(p.paid + p.creditApplied))} of ${esc(money(p.total))} paid${['active', 'past-due'].includes(p.status) && p.nextPayment ? ` · next ${esc(money(p.nextPayment.amount))} on ${esc(p.nextPayment.label)}` : ''}</p>
      ${p.status === 'past-due' ? `<p class="plan-row-alert">${esc(p.failures)} failed attempt${p.failures === 1 ? '' : 's'}${p.lastFailure ? ` · ${esc(p.lastFailure)}` : ''}${p.graceEndsLabel ? ` · cancels ${esc(p.graceEndsLabel)}` : ''}</p>` : ''}
      ${p.reviewReason ? `<p class="plan-row-alert">${esc(p.reviewReason)}</p>` : ''}</div>
      <div class="ticket-toolbar">${p.status === 'past-due' ? `<button class="button button-quiet" type="button" data-plan="extend" data-id="${esc(p.planId)}">Give more time</button>` : ''}${['active', 'past-due'].includes(p.status) ? `<button class="button button-quiet" type="button" data-plan="cancel" data-id="${esc(p.planId)}">Cancel to credit</button><button class="button button-quiet" type="button" data-plan="refund" data-id="${esc(p.planId)}">Cancel & refund</button>` : ''}</div></article>`).join('') : '<p>No plans match this view.</p>';
    root.querySelectorAll('[data-plan]').forEach(button => button.onclick = () => openAction(plans.find(p => p.planId === button.dataset.id), button.dataset.plan));
  };
  const openAction = (plan, kind) => {
    const credit = plan.paid - plan.feeAmount + plan.creditApplied;
    const copy = {
      extend: ['Give more time', `Push back the automatic cancellation for ${plan.name}. Retries continue in the meantime.`, '<label>Extra days (1–30)<input name="days" type="number" min="1" max="30" value="7" required></label>', 'Extend grace period'],
      cancel: ['Cancel plan to credit', `Releases ${plan.tickets.length} ticket${plan.tickets.length === 1 ? '' : 's'} back on sale and gives ${plan.name} ${money(Math.max(credit, 0))} in ticket credit (12 months). The plan fee is kept. They get an email.`, '<label>Reason (kept in the audit log)<textarea name="note" maxlength="500" required></textarea></label>', 'Cancel to credit'],
      refund: ['Cancel and refund', `Releases the tickets and refunds every card payment on this plan, including the plan fee, to the original card. Any ticket credit they applied is restored. They get an email.`, '<label>Reason (kept in the audit log)<textarea name="note" maxlength="500" required></textarea></label>', 'Cancel and refund'],
    }[kind];
    const content = dialog(`<h2>${esc(copy[0])}</h2><p>${esc(plan.name)} · ${esc(plan.email)}</p><p>${esc(copy[1])}</p><form id="plan-action-form">${copy[2]}<p class="rsvp-error" role="alert"></p><button class="button button-primary" type="submit">${esc(copy[3])}</button></form>`);
    content.querySelector('form').onsubmit = event => { event.preventDefault(); action(event.submitter, async () => {
      const form = new FormData(event.target);
      try {
        await api(`staff/plan/${kind}`, { planId: plan.planId, note: form.get('note') || '', days: Number(form.get('days') || 0) });
      } catch (error) { content.querySelector('.rsvp-error').textContent = error.message; return; }
      document.querySelector('#ticketing-dialog').close();
      message(kind === 'extend' ? 'Grace period extended.' : kind === 'cancel' ? 'Plan cancelled. Credit issued.' : 'Plan cancelled. Refunds are processing.');
      await adminPlans(root, eventId);
    }); };
  };
  filter.onchange = draw;
  root.querySelector('.plan-refresh').onclick = event => action(event.currentTarget, () => adminPlans(root, eventId));
  draw();
}
