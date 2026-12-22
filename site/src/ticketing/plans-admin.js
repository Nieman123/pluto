import { action, api, dialog, esc, message, money } from './api.js';

const statusLabels = { active: 'On track', 'past-due': 'Payment failed', 'paying-off': 'Paid off · issuing tickets', paid: 'Paid off', cancelled: 'Cancelled · refunded', refunded: 'Refunded' };

/** Staff view of an event's payment plans with cancel, refund and extend actions. */
export async function adminPlans(root, eventId) {
  const data = await api('staff/plans', { eventId });
  const { summary, plans } = data;
  if (!plans.length) { root.hidden = true; document.querySelector('a[href="#event-plans"]')?.setAttribute('hidden', ''); return; }
  root.hidden = false; document.querySelector('a[href="#event-plans"]')?.removeAttribute('hidden');
  root.innerHTML = `<h2>Payment plans</h2><div class="ticket-stat-grid">${[['Active plans', summary.active], ['Past due', summary.pastDue], ['Paused', summary.paused || 0], ['Tickets on plans', summary.tickets], ['Collected so far', money(summary.collected)], ['Still scheduled', money(summary.scheduled)], ['Keep liquid for refunds', money((summary.refundable || 0) + (summary.refundsPending || 0))], ['Plan fees kept', money(summary.feesKept || 0)]].map(([label, value]) => `<div class="ticket-stat"><span>${esc(label)}</span><strong>${esc(value)}</strong></div>`).join('')}</div>
  <p>Plan tickets hold inventory and count toward sales once the plan is paid off. A plan that stays unpaid 10 days after a failed payment is cancelled automatically: its spot goes back on sale and what the buyer paid toward tickets is refunded to their card. The plan fee is kept. <strong>Keep liquid for refunds</strong> is the card money on open plans that would go back if they all cancelled${summary.refundsPending ? `, including ${money(summary.refundsPending)} in cancellation refunds still going through` : ''}.</p>
  ${data.eventCancelled && summary.active ? `<div class="plan-cancelled-notice" role="status"><p><strong>This event is cancelled.</strong> Automatic plan charges have stopped. Refund every plan in full, plan fees included, or handle plans one by one below.</p><button type="button" class="button button-primary plan-refund-all">Refund all ${esc(summary.active)} plan${summary.active === 1 ? '' : 's'}</button></div>` : ''}
  <div class="ticket-toolbar"><label>Show<select class="plan-filter"><option value="live">Active and past due</option><option value="past-due">Past due only</option><option value="paused">Paused</option><option value="all">All plans</option></select></label><button type="button" class="button button-quiet plan-refresh">Refresh plans</button></div><div class="plan-rows" tabindex="0" role="region" aria-label="Payment plans"></div>`;
  const filter = root.querySelector('.plan-filter');
  if (!summary.active) filter.value = 'all';
  const draw = () => {
    const rows = plans.filter(p => filter.value === 'all' || (filter.value === 'paused' ? p.paused : filter.value === 'past-due' ? p.status === 'past-due' : ['active', 'past-due'].includes(p.status)));
    root.querySelector('.plan-rows').innerHTML = rows.length ? rows.map(p => `<article class="guest-row plan-row" data-status="${esc(p.status)}"><div><strong>${esc(p.name)}</strong><p>${esc(p.email)}</p>
      <p>${esc(p.paused ? 'Paused' : statusLabels[p.status] || p.status)} · ${esc(p.cadence === 'biweekly' ? 'Every 2 weeks' : 'Monthly')} · ${esc(p.tickets.length)} ticket${p.tickets.length === 1 ? '' : 's'}</p>
      <p>${esc(money(p.paid + p.creditApplied))} of ${esc(money(p.total))} paid${['active', 'past-due'].includes(p.status) && p.nextPayment ? ` · next ${esc(money(p.nextPayment.amount))} on ${esc(p.nextPayment.label)}` : ''}</p>
      ${p.status === 'past-due' ? `<p class="plan-row-alert">${esc(p.failures)} failed attempt${p.failures === 1 ? '' : 's'}${p.lastFailure ? ` · ${esc(p.lastFailure)}` : ''}${p.graceEndsLabel ? ` · cancels ${esc(p.graceEndsLabel)}` : ''}</p>` : ''}
      ${p.paused ? `<p class="plan-row-alert">Paused ${esc(new Date(p.pausedAt).toLocaleDateString())}${p.pauseNote ? ` · ${esc(p.pauseNote)}` : ''}. No charges, reminders or cancellation until resumed.</p>` : ''}
      ${['cancelled', 'refunded'].includes(p.status) && p.cancelReason ? `<p>Why it ended: ${esc(p.cancelReason)}</p>` : ''}
      ${p.agreedAt ? `<p>Agreed to plan terms ${esc(new Date(p.agreedAt).toLocaleString())}${p.termsVersion ? ` (terms ${esc(p.termsVersion)})` : ''}</p>` : ''}
      ${p.reviewReason ? `<p class="plan-row-alert">${esc(p.reviewReason)}</p>` : ''}</div>
      <div class="ticket-toolbar">${p.status === 'past-due' && !p.paused ? `<button class="button button-quiet" type="button" data-plan="extend" data-id="${esc(p.planId)}">Give more time</button>` : ''}${['active', 'past-due'].includes(p.status) ? `<button class="button button-quiet" type="button" data-plan="${p.paused ? 'resume' : 'pause'}" data-id="${esc(p.planId)}">${p.paused ? 'Resume plan' : 'Pause plan'}</button>` : ''}${['active', 'past-due'].includes(p.status) ? `<button class="button button-quiet" type="button" data-plan="cancel" data-id="${esc(p.planId)}">Cancel plan</button><button class="button button-quiet" type="button" data-plan="refund" data-id="${esc(p.planId)}">Cancel & refund</button>` : ''}</div></article>`).join('') : '<p>No plans match this view.</p>';
    root.querySelectorAll('[data-plan]').forEach(button => button.onclick = () => openAction(plans.find(p => p.planId === button.dataset.id), button.dataset.plan));
  };
  const openAction = (plan, kind) => {
    const copy = {
      pause: ['Pause plan', `Stops automatic charges, reminders and the cancellation countdown for ${plan.name}. Their spot stays held and they keep festival access. When you resume, unpaid dates move later by however long the plan was paused (never past the final due date).`, '<label>Reason (kept in the audit log)<textarea name="note" maxlength="500" required></textarea></label>', 'Pause plan'],
      resume: ['Resume plan', `Restarts automatic charges for ${plan.name}. Unpaid dates move later by the length of the pause.`, '', 'Resume plan'],
      extend: ['Give more time', `Push back the automatic cancellation for ${plan.name}. The card is tried again one day before the new deadline, and they can pay or change their card in the app any time before then.`, '<label>Extra days (1–30)<input name="days" type="number" min="1" max="30" value="7" required></label>', 'Extend grace period'],
      cancel: ['Cancel plan', `Releases ${plan.tickets.length} ticket${plan.tickets.length === 1 ? '' : 's'} back on sale and refunds ${plan.name} ${money(plan.refundOnCancel || 0)} to their card. The plan fee is kept.${plan.creditApplied ? ` The ${money(plan.creditApplied)} of ticket credit they used is restored.` : ''} They get an email.`, '<label>Reason (kept in the audit log)<textarea name="note" maxlength="500" required></textarea></label>', 'Cancel plan'],
      refund: ['Cancel and refund', `Releases the tickets and refunds every card payment on this plan, including the plan fee, to the original card. Any ticket credit they applied is restored. They get an email.`, '<label>Reason (kept in the audit log)<textarea name="note" maxlength="500" required></textarea></label>', 'Cancel and refund'],
    }[kind];
    const content = dialog(`<h2>${esc(copy[0])}</h2><p>${esc(plan.name)} · ${esc(plan.email)}</p><p>${esc(copy[1])}</p><form id="plan-action-form">${copy[2]}<p class="rsvp-error" role="alert"></p><button class="button button-primary" type="submit">${esc(copy[3])}</button></form>`);
    content.querySelector('form').onsubmit = event => { event.preventDefault(); action(event.submitter, async () => {
      const form = new FormData(event.target);
      try {
        await api(`staff/plan/${kind}`, { planId: plan.planId, note: form.get('note') || '', days: Number(form.get('days') || 0) });
      } catch (error) { content.querySelector('.rsvp-error').textContent = error.message; return; }
      document.querySelector('#ticketing-dialog').close();
      message(kind === 'pause' ? 'Plan paused.' : kind === 'resume' ? 'Plan resumed.' : kind === 'extend' ? 'Grace period extended.' : kind === 'cancel' ? 'Plan cancelled. Refund is processing.' : 'Plan cancelled. Refunds are processing.');
      await adminPlans(root, eventId);
    }); };
  };
  root.querySelector('.plan-refund-all')?.addEventListener('click', () => {
    const content = dialog(`<h2>Refund all payment plans</h2><p>Every active plan for this cancelled event is cancelled and every card payment on it is refunded in full, plan fees included. Any ticket credit buyers applied is restored. Each buyer gets an email.</p><form id="plan-refund-all-form"><label class="check-field"><input type="checkbox" name="confirm" required> <span>I understand refunds can't be undone</span></label><p class="rsvp-error" role="alert"></p><button class="button button-primary" type="submit">Refund all plans</button></form>`);
    content.querySelector('form').onsubmit = event => { event.preventDefault(); action(event.submitter, async () => {
      let result;
      try { result = await api('staff/plans/refund-cancelled', { eventId }); } catch (error) { content.querySelector('.rsvp-error').textContent = error.message; return; }
      document.querySelector('#ticketing-dialog').close(); message(`${result.refunded} plan${result.refunded === 1 ? '' : 's'} refunded. Refunds are processing.`);
      await adminPlans(root, eventId);
    }); };
  });
  filter.onchange = draw;
  root.querySelector('.plan-refresh').onclick = event => action(event.currentTarget, () => adminPlans(root, eventId));
  draw();
}

/** Global admin: look up a buyer's ticket credit, issue goodwill credit and extend expiry dates. */
export function adminCredits(root, lookupEmail = '') {
  root.innerHTML = `<h2>Ticket credit</h2><p>Credit lives on a buyer's Pluto account, is applied automatically at checkout and is separate from Pluto Points. Look someone up by the email they sign in with.</p>
  <form class="ticket-toolbar credit-lookup"><label>Account email<input type="email" name="email" required value="${esc(lookupEmail)}"></label><button class="button button-quiet" type="submit">Look up credit</button></form><div class="credit-result"></div>`;
  const result = root.querySelector('.credit-result');
  const show = data => {
    const date = ms => new Date(ms).toLocaleDateString();
    result.innerHTML = `<p role="status"><strong>${esc(data.name || data.email)}</strong> · ${esc(money(data.available))} available</p>
    ${data.credits.length ? data.credits.map(c => `<article class="guest-row"><div><strong>${esc(money(c.remaining))} of ${esc(money(c.amount))} left</strong><p>${esc(c.source)}${c.note ? ` · ${esc(c.note)}` : ''}</p><p>${c.expired ? 'Expired' : 'Expires'} ${esc(date(c.expiresAt))}${c.held ? ` · ${esc(money(c.held))} held in a checkout` : ''} · issued ${esc(date(c.createdAt))}</p></div><div class="ticket-toolbar">${c.remaining > 0 ? `<button class="button button-quiet" type="button" data-credit-extend="${esc(c.id)}">Extend expiry</button>` : ''}</div></article>`).join('') : '<p>No ticket credit on this account yet.</p>'}
    <details class="credit-issue"><summary>Issue goodwill credit</summary><form class="form-grid"><label>Amount (USD)<input name="amount" type="number" min="1" max="5000" step="0.01" required></label><label>Expires after (months)<input name="months" type="number" min="1" max="24" value="12" required></label><label>Reason (kept in the audit log)<input name="note" maxlength="500" required></label><p class="rsvp-error" role="alert"></p><button class="button button-primary" type="submit">Issue credit</button></form></details>`;
    const issue = result.querySelector('.credit-issue form'), requestKey = crypto.randomUUID();
    issue.onsubmit = event => { event.preventDefault(); action(event.submitter, async () => {
      const form = new FormData(issue);
      try { show(await api('staff/credits/issue', { email: data.email, amount: Math.round(Number(form.get('amount')) * 100), months: Number(form.get('months')), note: form.get('note'), requestKey })); message('Credit issued.'); }
      catch (error) { issue.querySelector('.rsvp-error').textContent = error.message; }
    }); };
    result.querySelectorAll('[data-credit-extend]').forEach(button => button.onclick = () => {
      const content = dialog(`<h2>Extend ticket credit</h2><p>Adds days to this credit's expiry date. The buyer's reminder emails move with it.</p><form><label>Extra days<input name="days" type="number" min="1" max="365" value="90" required></label><p class="rsvp-error" role="alert"></p><button class="button button-primary" type="submit">Extend</button></form>`);
      content.querySelector('form').onsubmit = event => { event.preventDefault(); action(event.submitter, async () => {
        try { show(await api('staff/credits/extend', { creditId: button.dataset.creditExtend, days: Number(new FormData(event.target).get('days')) })); }
        catch (error) { content.querySelector('.rsvp-error').textContent = error.message; return; }
        document.querySelector('#ticketing-dialog').close(); message('Credit extended.');
      }); };
    });
  };
  root.querySelector('.credit-lookup').onsubmit = event => { event.preventDefault(); action(event.submitter, async () => show(await api('staff/credits', { email: new FormData(event.target).get('email') }))); };
}
