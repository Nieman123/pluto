import { accessKey, action, api, bind, dialog, esc, message, money, setCheckoutReady, setCheckoutSession } from './api.js';
import { initWaitlist } from './waitlist.js';
import { checkoutDestination } from './checkout-return.mjs';

export function initCheckout() {
  const fragment = new URLSearchParams(location.hash.slice(1)), handoff = fragment.get('pluto_checkout');
  // Strip the one-time capability before making any asynchronous requests.
  if (handoff) history.replaceState(history.state, '', `${location.pathname}${location.search}${fragment.get('anchor') ? `#${encodeURIComponent(fragment.get('anchor'))}` : ''}`);
  const form = document.querySelector('#native-checkout-form'); if (!form) return;
  const config = JSON.parse(document.querySelector('#native-checkout-config').textContent), storageKey = `pluto-checkout-${config.eventId}`;
  const rsvp = ['rsvp', 'rsvp-approval'].includes(config.registrationMode);
  // Signing in for a plan leaves this page, so the cart and plan choice are kept and put back on return.
  const signInCartKey = `pluto-sign-in-cart-${config.eventId}`;
  const openedInApp = new URLSearchParams(location.search).get('native_app') === '1';
  const signInCart = takeSignInCart();
  // Sign-in returns to the bare event path. Restore the app marker, so checkout
  // still ends in the app (also after a reload) instead of the web wallet.
  if (signInCart?.nativeApp && !openedInApp) {
    const query = new URLSearchParams(location.search); query.set('native_app', '1');
    history.replaceState(history.state, '', `${location.pathname}?${query}${location.hash}`);
  }
  const nativeApp = openedInApp || signInCart?.nativeApp === true;
  const openTickets = orderId => { location.href = checkoutDestination(orderId, nativeApp); };
  const openPlan = plan => { location.href = plan.orderId && plan.status === 'paid' ? checkoutDestination(plan.orderId, nativeApp) : `${nativeApp ? '/tickets/checkout-return' : '/app/tickets'}?plan=${plan.planId}`; };
  if (nativeApp) form.querySelector('a[href="/app/tickets"]')?.setAttribute('href', `${config.nativeAppScheme}://tickets`);
  const initiallyClosed = form.querySelector('[type=submit]').disabled;
  let checkout, result, frozen, countdown, checkingSaved = false, closing = false;
  let account = null, profileName = '';
  const payment = initPaymentOptions();
  const nativeContext = !!handoff && nativeApp;
  let nativePending = nativeContext;
  const contacts = { buyerName: form.elements.buyerName, email: form.elements.email };
  const filledFromAccount = new Map();
  function signInForPlan() {
    const plan = form.querySelector('[name=payPlan]:checked')?.value || 'full';
    localStorage.setItem(signInCartKey, JSON.stringify({ items: selectedItems(), plan, promoCode: form.elements.promoCode?.value || '', nativeApp, savedAt: Date.now() }));
    location.assign(`/app/sign-on?returnTo=${encodeURIComponent(location.pathname)}`);
  }
  function takeSignInCart() {
    let saved = null;
    try { saved = JSON.parse(localStorage.getItem(signInCartKey) || 'null'); } catch { /* Ignore a damaged entry. */ }
    localStorage.removeItem(signInCartKey);
    return saved && Date.now() - saved.savedAt < 3600000 && Array.isArray(saved.items) && saved.items.length ? saved : null;
  }
  function restoreSignInCart() {
    const saved = signInCart;
    // Opening the event from the app starts a fresh cart.
    if (!saved || frozen || openedInApp) return;
    form.querySelectorAll('[data-ticket-quantity]').forEach(select => { select.value = '0'; });
    for (const item of saved.items) {
      const select = form.elements[item.offerId];
      if (select?.matches?.('[data-ticket-quantity]') && [...select.options].some(o => o.value === String(item.quantity))) select.value = String(item.quantity);
    }
    if (form.elements.promoCode && typeof saved.promoCode === 'string') form.elements.promoCode.value = saved.promoCode.slice(0, 100);
    const plan = form.querySelector(`[name=payPlan][value="${['full', 'monthly', 'biweekly'].includes(saved.plan) ? saved.plan : 'full'}"]`);
    if (plan) plan.checked = true;
    cartSummary();
    form.scrollIntoView({ block: 'start' });
    message('Welcome back. Your tickets and payment choice are still selected.');
  }
  const selectedItems = () => [...form.querySelectorAll('[data-ticket-quantity]')].filter(s => Number(s.value) > 0).map(s => ({ offerId: s.name, quantity: Number(s.value) }));
  const freeRsvp = request => request.checkoutKind ? request.checkoutKind === 'rsvp' : rsvp && !request.items.some(item => config.offers.find(o => o.id === item.offerId)?.unitAmount > 0);
  // Pay over time and Pluto ticket credit. The server quote is authoritative:
  // every amount and date shown here comes from /plan/quote, never local math.
  function initPaymentOptions() {
    const box = form.querySelector('#payment-options'), state = { quote: null, timer: 0, seq: 0, key: '' };
    const choice = () => form.querySelector('[name=payPlan]:checked')?.value || 'full';
    const useCredit = () => !!form.elements.useCredit?.checked;
    const plansOffered = !!config.paymentPlan?.enabled;
    const show = (selector, visible) => { const node = box?.querySelector(selector); if (node) node.hidden = !visible; };
    function render() {
      if (!box) return;
      const quote = state.quote, items = selectedItems(), cadence = choice();
      const paid = items.some(item => config.offers.find(o => o.id === item.offerId)?.unitAmount > 0);
      box.hidden = !paid || frozen != null && frozen.checkoutKind !== 'plan' || (!plansOffered && !(quote?.credit > 0));
      const credit = quote?.credit || 0;
      show('#credit-callout', credit > 0);
      if (credit > 0) box.querySelector('[data-credit-amount]').textContent = `${money(credit)} Pluto ticket credit`;
      if (credit > 0) box.querySelector('[data-credit-expiry]').textContent = useCredit() ? `${money(quote.full.creditApplied)} applied to this order` : 'Not applied to this order';
      const full = box.querySelector('[data-pay-summary=full]');
      if (full) full.textContent = quote ? quote.full.dueToday ? `${money(quote.full.dueToday)} today${quote.full.creditApplied ? ` after ${money(quote.full.creditApplied)} credit` : ''}` : `Covered by your credit · Nothing to pay today` : 'One payment today';
      for (const option of quote?.plans || []) {
        const label = box.querySelector(`[data-plan-choice="${option.cadence}"]`); if (!label) continue;
        const input = label.querySelector('input'); input.disabled = !option.available || !!frozen;
        label.classList.toggle('is-unavailable', !option.available);
        if (!option.available && input.checked) form.querySelector('[name=payPlan][value=full]').checked = true;
        const count = option.installments?.length || 0, each = count ? option.installments[0].amount : 0;
        label.querySelector('[data-pay-summary]').textContent = option.available ? `${money(option.dueToday)} today, then ${count} ${option.cadence === 'monthly' ? 'monthly ' : ''}payment${count === 1 ? '' : 's'} of ${count > 1 && option.installments.some(e => e.amount !== each) ? 'about ' : ''}${money(each)}${option.cadence === 'monthly' ? '' : ' every 2 weeks'}` : option.reason;
      }
      const plan = cadence !== 'full' ? quote?.plans?.find(p => p.cadence === cadence && p.available) : null;
      show('#plan-sign-in', plansOffered && !quote?.signedIn && !!items.length && paid);
      show('#plan-schedule', !!plan);
      if (plan) {
        box.querySelector('[data-plan-lines]').innerHTML = [
          `<li><span>Today</span><span>${money(plan.dueToday)}</span><small>${money(plan.deposit)} deposit + ${money(plan.fee)} plan fee</small></li>`,
          ...plan.installments.map(entry => `<li><span>${esc(entry.label)}</span><span>${money(entry.amount)}</span></li>`)].join('');
        const terms = quote.terms;
        box.querySelector('[data-plan-note]').textContent = `${plan.creditApplied ? `${money(plan.creditApplied)} credit applied first. ` : ''}Your tickets are held for you now. They unlock in the Pluto app after your final payment${terms ? `, due by ${terms.finalDueLabel}` : ''}. You can pay early or change your card anytime.`;
      }
      cartSummaryText();
    }
    function cartSummaryText() {
      const quote = state.quote, cadence = choice(), total = document.querySelector('#ticket-total');
      if (!quote || !total || rsvp) return;
      const plan = cadence !== 'full' ? quote.plans.find(p => p.cadence === cadence && p.available) : null;
      if (plan) total.textContent = `${money(quote.total)} total · ${money(plan.dueToday)} due today`;
      else if (quote.full.creditApplied) total.textContent = `${money(quote.total)} total · ${money(quote.full.creditApplied)} credit · ${money(quote.full.dueToday)} due today`;
      else if (quote.discount) total.textContent = `${money(quote.total)} after promotion`;
    }
    async function load() {
      const items = selectedItems(), paid = items.some(item => config.offers.find(o => o.id === item.offerId)?.unitAmount > 0);
      if (!box || !paid || frozen || config.preview || (!plansOffered && !account)) { state.quote = null; render(); return; }
      const body = { eventId: config.eventId, items, promoCode: form.elements.promoCode?.value || '', useCredit: form.elements.useCredit ? useCredit() : true };
      const key = JSON.stringify([body, account?.uid || '']);
      if (key === state.key) { render(); return; }
      state.key = key; const seq = ++state.seq;
      try { const quote = await api('plan/quote', body); if (seq === state.seq) { state.quote = quote; render(); submitLabel(); } }
      catch { if (seq === state.seq) { state.quote = null; state.key = ''; render(); submitLabel(); } }
    }
    box?.querySelector('#plan-sign-in a')?.addEventListener('click', event => { event.preventDefault(); signInForPlan(); });
    box?.addEventListener('change', event => { if (event.target.matches('[name=payPlan],[name=useCredit]')) { if (event.target.name === 'useCredit') load(); render(); cartSummary(); } });
    return {
      refresh(force = false) { if (force) state.key = ''; clearTimeout(state.timer); state.timer = setTimeout(load, 250); render(); },
      buttonLabel() {
        const quote = state.quote, cadence = choice();
        if (cadence !== 'full' && !account) return 'Sign in to pay over time';
        if (cadence !== 'full' && quote?.plans?.some(p => p.cadence === cadence && p.available)) return 'Continue to deposit';
        if (quote?.full.creditApplied && useCredit()) return quote.full.dueToday ? `Use credit & pay ${money(quote.full.dueToday)}` : 'Get tickets with my credit';
        return 'Continue to payment';
      },
      request() {
        const quote = state.quote, cadence = choice();
        const plan = cadence !== 'full' ? quote?.plans?.find(p => p.cadence === cadence && p.available) : null;
        if (cadence !== 'full' && !account) { signInForPlan(); throw new Error('Sign in to pay over time.'); }
        if (cadence !== 'full' && !plan) throw new Error('That payment schedule is not available for this cart. Choose another option.');
        if (plan && !form.elements.planAgree?.checked) throw new Error('Review and accept the payment plan terms to continue.');
        if (plan) return { checkoutKind: 'plan', cadence, agreed: true, useCredit: useCredit() || !form.elements.useCredit };
        if (quote?.full.creditApplied && useCredit()) return { checkoutKind: 'plan', cadence: null, useCredit: true };
        return {};
      },
    };
  }
  function submitLabel() {
    const paid = selectedItems().some(item => config.offers.find(o => o.id === item.offerId)?.unitAmount > 0);
    form.querySelector('[type=submit]').textContent = checkingSaved ? 'Checking previous checkout…' : frozen ? freeRsvp(frozen) ? 'Resume RSVP request' : 'Resume reserved checkout' : !rsvp || paid ? payment.buttonLabel() : config.registrationMode === 'rsvp-approval' ? 'Request RSVP' : 'Confirm RSVP';
  }
  function cartSummary() {
    const items = selectedItems(), paid = !!items.some(item => config.offers.find(o => o.id === item.offerId)?.unitAmount > 0);
    const total = items.reduce((n, item) => n + item.quantity * (config.offers.find(o => o.id === item.offerId)?.unitAmount || 0), 0);
    document.querySelector('#ticket-total').textContent = rsvp && !paid ? 'Free RSVP · One pass per named person' : `${money(total)} before any promotion${config.registrationMode === 'rsvp-approval' && paid ? ' · Approved RSVP required' : ''}`;
    form.querySelector('[data-payment-only]')?.toggleAttribute('hidden', rsvp && !paid);
    submitLabel();
    payment.refresh();
  }
  async function verifyContact(request, upgrade = false) {
    const verification = await api(upgrade ? 'rsvp/upgrade/verification' : 'rsvp/verification', { eventId: config.eventId, email: request.email });
    if (verification.verified) return;
    const content = dialog(`<h2>${upgrade ? 'Verify your approved RSVP' : 'Verify your RSVP email'}</h2><p>We sent a six-digit code to ${esc(request.email)}. It expires in 15 minutes.</p><form id="rsvp-email-code"><label>Email verification code<input name="code" inputmode="numeric" autocomplete="one-time-code" pattern="[0-9]{6}" maxlength="6" required></label><p>${upgrade ? 'Use the email from your approved RSVP. VIP is for the same named attendee.' : 'Verifying your email does not grant admission. Organizer approval still applies.'}</p><button class="button button-primary">${upgrade ? 'Verify & continue to VIP' : 'Verify & submit RSVP'}</button></form>`);
    const code = await new Promise(resolve => {
      const modal = document.querySelector('#ticketing-dialog');
      const close = () => { modal.removeEventListener('close', close); resolve(null); };
      modal.addEventListener('close', close);
      content.querySelector('form').onsubmit = e => { e.preventDefault(); modal.removeEventListener('close', close); resolve(new FormData(e.target).get('code')); modal.close(); };
    });
    if (!code) throw new Error('Nothing was submitted. Verify your RSVP email to continue.');
    request.verificationToken = verification.verificationToken; request.verificationCode = code;
  }
  function syncContact() {
    const stored = { buyerName: profileName || account?.displayName || '', email: account?.email || '' };
    for (const [name, input] of Object.entries(contacts)) {
      const value = typeof stored[name] === 'string' ? stored[name].trim() : '';
      const known = !!account && !!value && value.length <= input.maxLength && (name !== 'email' || /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(value));
      if (!frozen) {
        if (known) { input.value = value; filledFromAccount.set(name, value); }
        else {
          if (input.value === filledFromAccount.get(name)) input.value = '';
          filledFromAccount.delete(name);
        }
      }
      // A reserved checkout keeps its original contact, even after account changes.
      input.closest('label').hidden = known && input.value === value;
    }
  }
  window.addEventListener('pluto-auth', event => {
    if (nativeContext) return;
    account = event.detail; profileName = ''; syncContact(); payment.refresh(true);
  });
  window.addEventListener('pluto-profile', event => {
    if (nativeContext) return;
    if (account?.uid !== event.detail.uid) return;
    profileName = event.detail.displayName; syncContact();
  });
  function lockCart() {
    form.querySelectorAll('input,select').forEach(input => { input.disabled = !!frozen || nativePending; });
    if (frozen) {
      for (const [name, value] of Object.entries({ buyerName: frozen.name, email: frozen.email, promoCode: frozen.promoCode })) if (form.elements[name]) form.elements[name].value = value || '';
      form.querySelectorAll('[data-ticket-quantity]').forEach(select => { select.value = '0'; });
      for (const item of frozen.items) { const select = form.elements[item.offerId]; if (select) select.value = String(item.quantity); }
    }
    syncContact();
    form.querySelector('[type=submit]').disabled = nativePending || checkingSaved || (frozen ? false : initiallyClosed);
    cartSummary();
  }
  const nativeReady = nativePending ? api('native-checkout/redeem', { handoff, eventId: config.eventId }).then(session => {
    setCheckoutSession(session); account = session.account; profileName = ''; syncContact(); payment.refresh(true);
  }).catch(() => {
    // Never substitute an unrelated account from this browser's stored login.
    setCheckoutSession({ token: null }); account = null; profileName = ''; syncContact();
    message('We couldn’t load your app account for checkout. Enter your details below, or reopen this event from the Pluto app.', true);
  }).finally(() => { nativePending = false; lockCart(); }) : Promise.resolve();
  setCheckoutReady(nativeReady);
  if (nativePending) lockCart();
  restoreSignInCart();
  const promoter = new URLSearchParams(location.search).get('ref');
  if (promoter && /^[a-zA-Z0-9_-]{1,80}$/.test(promoter)) localStorage.setItem(`pluto-promoter-${config.eventId}`, JSON.stringify({ promoterId: promoter, promoterClickedAt: Date.now() }));
  form.addEventListener('input', event => {
    if (rsvp && event.target.matches('[data-ticket-quantity]') && Number(event.target.value) > 0) form.querySelectorAll('[data-ticket-quantity]').forEach(select => { if (select !== event.target) select.value = '0'; });
    cartSummary();
  });
  async function mount(request) {
    if (nativeApp) request.nativeApp = true;
    request.checkoutKind ||= freeRsvp(request) ? 'rsvp' : 'payment';
    frozen = request; localStorage.setItem(storageKey, JSON.stringify(frozen));
    lockCart();
    try {
      result = await api(freeRsvp(frozen) ? 'rsvp' : frozen.checkoutKind === 'plan' ? 'plan/checkout' : 'checkout', frozen);
      if (frozen.checkoutKind === 'plan') { result.orderId = result.planId; frozen.planId = result.planId; localStorage.setItem(storageKey, JSON.stringify(frozen)); }
    }
    catch (error) {
      if (frozen.checkoutKind === 'plan' && [400, 401, 403, 409].includes(error.status)) { localStorage.removeItem(storageKey); frozen = null; lockCart(); throw error; }
      if ([400, 403, 409].includes(error.status)) {
        const attempt = await api('checkout-attempt', { accessKey: request.accessKey }).catch(() => null);
        if (frozen === request && attempt?.exists === false) { localStorage.removeItem(storageKey); frozen = null; lockCart(); }
      }
      throw error;
    }
    // A tab-return check may have already closed this attempt while the
    // original checkout request was in flight.
    if (frozen !== request) return;
    if (frozen.checkoutKind !== 'plan') localStorage.setItem(`pluto-order-${result.orderId}`, frozen.accessKey);
    if (frozen.checkoutKind === 'plan' && ['paid', 'paying-off', 'active'].includes(result.status)) { localStorage.removeItem(storageKey); openPlan(result); return; }
    if (freeRsvp(frozen) || result.status === 'paid') { localStorage.removeItem(storageKey); openTickets(result.orderId); return; }
    if (['expired', 'cancelled'].includes(result.status)) { localStorage.removeItem(storageKey); frozen = null; lockCart(); throw new Error('The previous reservation has closed. Choose your tickets again.'); }
    document.querySelector('#checkout-cancel').hidden = false;
    if (result.expiresAt <= Date.now()) { await closeReservation(); return; }
    if (!result.clientSecret || !result.publishableKey) throw new Error('Payment setup is incomplete. Your cart is saved; retry once checkout is configured.');
    if (!window.Stripe) await new Promise((resolve, reject) => { const script = document.createElement('script'); script.src = 'https://js.stripe.com/endive/stripe.js'; script.onload = resolve; script.onerror = () => reject(new Error('The payment form could not load. Check your connection and retry.')); document.head.append(script); });
    const current = result;
    const embedded = await window.Stripe(current.publishableKey).createEmbeddedCheckoutPage({ fetchClientSecret: async () => current.clientSecret,
      onComplete: () => { if (frozen === request) { clearSavedCart(); if (request.checkoutKind === 'plan') openPlan(current); else openTickets(current.orderId); } } });
    if (frozen !== request || closing) { embedded.destroy(); return; }
    if (current.expiresAt <= Date.now()) { embedded.destroy(); await closeReservation(); return; }
    checkout = embedded;
    checkout.mount('#stripe-checkout'); form.hidden = true; document.querySelector('#checkout-cancel').hidden = false;
    document.querySelector('.native-event').classList.add('checkout-active'); document.querySelector('.native-layout').classList.add('checkout-active');
    document.querySelector('#tickets').scrollIntoView({ block: 'start' }); message(request.checkoutKind === 'plan' && request.cadence ? 'Pay your deposit below. Your card is saved for the scheduled payments.' : 'Complete your payment below. Your tickets will appear in the Pluto app.');
    const tick = () => {
      const remaining = Math.max(0, Math.ceil((current.expiresAt - Date.now()) / 1000));
      document.querySelector('#checkout-countdown').textContent = remaining ? `Ticket reservation: ${Math.floor(remaining / 60)}:${String(remaining % 60).padStart(2, '0')}` : 'Reservation ended. Checking payment status…';
      if (!remaining) closeReservation().catch(error => message(error.message));
    };
    countdown = setInterval(tick, 1000); tick();
  }
  form.addEventListener('submit', event => {
    event.preventDefault(); if (config.preview || config.status !== 'published') return;
    action(event.submitter, async () => {
      await nativeReady;
      if (!frozen) {
        const data = new FormData(form), attribution = JSON.parse(localStorage.getItem(`pluto-promoter-${config.eventId}`) || '{}');
        const items = selectedItems();
        if (rsvp ? items.length !== 1 || items[0].quantity !== 1 : !items.length) throw new Error(rsvp ? 'Choose one free RSVP or paid VIP option. Each person registers separately.' : 'Choose at least one ticket.');
        const request = { eventId: config.eventId, accessKey: accessKey(), items, promoCode: data.get('promoCode'), name: data.get('buyerName'), email: data.get('email'), ...attribution };
        request.checkoutKind = freeRsvp(request) ? 'rsvp' : 'payment';
        if (!rsvp) Object.assign(request, payment.request());
        if (freeRsvp(request)) { request.promoCode = ''; await verifyContact(request); }
        else if (config.registrationMode === 'rsvp-approval') {
          await verifyContact(request, true);
          const access = await api('rsvp/upgrade-access', request);
          request.name = access.name; request.email = access.email; request.rsvpUpgradeToken = access.rsvpUpgradeToken;
        }
        frozen = request;
      }
      lockCart(); message(freeRsvp(frozen) ? 'Submitting your RSVP…' : 'Preparing your reserved checkout…'); await mount(frozen);
    });
  });
  async function closeReservation() {
    if (closing || !result || !frozen) return;
    const request = frozen, orderId = result.orderId;
    closing = true;
    checkout?.destroy(); checkout = null; clearInterval(countdown);
    try {
      const closed = request.checkoutKind === 'plan' ? await api('plan/cancel', { planId: orderId, eventId: config.eventId, checkoutOnly: true }) : await api('cancel', { orderId, accessKey: request.accessKey });
      if (frozen !== request) return;
      clearSavedCart();
      if (request.checkoutKind === 'plan' && closed.status !== 'expired') openPlan({ planId: orderId });
      else if (closed.status === 'paid') openTickets(orderId);
      else message('Your reservation is closed. You can choose another cart.');
    } finally { closing = false; }
  }
  bind('#checkout-cancel', closeReservation);
  function clearSavedCart() {
    checkout?.destroy(); checkout = null; clearInterval(countdown);
    localStorage.removeItem(storageKey); frozen = null; checkingSaved = false;
    form.querySelectorAll('[data-ticket-quantity]').forEach(select => { select.value = '0'; });
    if (form.elements.promoCode) form.elements.promoCode.value = '';
    form.hidden = false;
    document.querySelector('#checkout-cancel').hidden = true;
    document.querySelector('#checkout-countdown').textContent = '';
    document.querySelector('.native-event').classList.remove('checkout-active');
    document.querySelector('.native-layout').classList.remove('checkout-active');
    lockCart();
  }
  async function reconcileSavedCart() {
    if (!frozen || checkingSaved) return;
    const previous = frozen;
    checkingSaved = true; lockCart();
    try {
      if (previous.checkoutKind === 'plan') {
        const plan = previous.planId ? await api('plan/view', { planId: previous.planId, eventId: config.eventId, refresh: true }).catch(() => null) : null;
        if (frozen !== previous) return;
        if (!plan || ['expired', 'cancelled', 'refunded'].includes(plan.status)) { clearSavedCart(); message('Your previous reservation closed. Choose tickets for a new checkout.'); }
        else if (!['provisioning', 'open'].includes(plan.status)) { clearSavedCart(); message(plan.kind === 'installments' ? 'Your payment plan is active. Manage it in My tickets.' : 'Your previous checkout is complete. Your tickets are in the Pluto app.'); }
        else message('Your previous cart is saved. Continue to resume the same payment attempt.');
        return;
      }
      const attempt = await api('checkout-attempt', { accessKey: previous.accessKey });
      if (frozen !== previous) return;
      if (attempt.eventId && attempt.eventId !== config.eventId) return;
      if (['paid', 'refunded', 'partially-refunded', 'pending-approval', 'declined', 'withdrawn', 'expired', 'cancelled'].includes(attempt.status)) {
        if (attempt.orderId) localStorage.setItem(`pluto-order-${attempt.orderId}`, previous.accessKey);
        clearSavedCart();
        message(['expired', 'cancelled'].includes(attempt.status) ? 'Your previous reservation closed. Choose tickets for a new checkout.'
          : attempt.issuanceWithheld ? 'Payment was received after checkout closed. View the payment in My tickets.'
          : 'Your previous checkout is complete. Your tickets and order are in the Pluto app.');
      } else message('Your previous cart is saved. Continue to resume the same payment attempt.');
    } catch { message('Your saved checkout could not be checked. Resume the same attempt to avoid a duplicate purchase.'); }
    finally { checkingSaved = false; lockCart(); }
  }
  const saved = localStorage.getItem(storageKey);
  if (saved && !config.preview) { try {
    const parsed = JSON.parse(saved);
    if (parsed.eventId !== config.eventId || !/^[a-f0-9]{64}$/.test(parsed.accessKey) || !Array.isArray(parsed.items)) throw new Error('Invalid saved checkout');
    if (parsed.checkoutKind === 'plan' && parsed.planId && !/^[a-f0-9]{64}$/.test(parsed.planId)) throw new Error('Invalid saved checkout');
    frozen = parsed; lockCart(); reconcileSavedCart();
  } catch { clearSavedCart(); } }
  // Browser Back may restore this page from bfcache without rerunning init.
  window.addEventListener('pageshow', event => { if (event.persisted) reconcileSavedCart(); });
  document.addEventListener('visibilitychange', () => { if (!document.hidden) reconcileSavedCart(); });
  window.addEventListener('storage', event => {
    if (event.key === storageKey && event.newValue === null && frozen && !checkout) clearSavedCart();
  });
  initWaitlist(config, request => { if (frozen) throw new Error('Resume or close your saved checkout before claiming another offer.'); return mount(request); });
}
