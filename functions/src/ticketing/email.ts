import type { EventDraft } from './domain';
import type { Order } from './orders';

export type EmailKind = 'receipt' | 'recovery' | 'transfer' | 'refund' | 'checkout-expired' | 'rsvp-pending' | 'rsvp-declined' | 'rsvp-confirmed' | 'rsvp-verification' | 'waitlist-verification' | 'waitlist-offer' | 'announcement' | 'event-reminder' | 'event-location' | 'event-rescheduled' | 'event-cancelled' | 'plan-started' | 'plan-payment' | 'plan-reminder' | 'plan-failed' | 'plan-final-notice' | 'plan-cancelled' | 'refund-plan' | 'plan-card-expiring' | 'credit-expiring';
export interface TicketingEmailInput {
  kind: EmailKind;
  order: Pick<Order, 'eventTitle' | 'total' | 'currency' | 'units' | 'taxAmount'>;
  orderId: string;
  actionUrl: string;
  baseUrl: string;
  // Only published schedule / city fields are used. Exact locations stay in the app.
  event?: Pick<EventDraft, 'startAt' | 'timezone' | 'city' | 'region' | 'venueVisibility' | 'venueRevealScheduled' | 'venueRevealAt'> & Partial<Pick<EventDraft, 'slug' | 'endAt'>>;
  amount?: number;
  note?: string;
  staging?: boolean;
  heading?: string;
}

const escape = (value: string) => value.replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]!));
const money = (amount: number, currency: string) => new Intl.NumberFormat('en-US', { style: 'currency', currency }).format(amount / 100);
function eventTime(value?: string | null, timezone?: string) {
  if (!value || !timezone) return '';
  try {
    return new Intl.DateTimeFormat('en-US', { timeZone: timezone, weekday: 'short', month: 'short', day: 'numeric', year: 'numeric', hour: 'numeric', minute: '2-digit', timeZoneName: 'short' }).format(new Date(value));
  } catch { return ''; }
}

function content(input: TicketingEmailInput) {
  const { kind, order, amount, note } = input;
  const title = order.eventTitle;
  const linkHelp = 'Keep this link private. It can be opened once within 30 days. You can request another link from My tickets.';
  switch (kind) {
    case 'checkout-expired': return {
      subject: `Your checkout for ${title} expired`, label: 'CHECKOUT EXPIRED', heading: 'Still joining us?',
      preview: 'Your ticket reservation expired. Start a fresh checkout if you would still like to attend.',
      paragraphs: ["Your checkout wasn't completed before the ticket reservation expired. Those tickets are no longer held for you.", 'If you would still like to join us, open the event page and choose your tickets again.'],
      button: 'View event & tickets', help: 'If you have already completed another purchase, you can ignore this email.',
      notice: 'A fresh checkout uses current ticket availability and pricing. This email is not an admission pass.',
    };
    case 'waitlist-verification': return {
      subject: `${title} waitlist email code`, label: 'VERIFY YOUR EMAIL', heading: 'One more step to join.', preview: 'Confirm your email address to join the waitlist.',
      paragraphs: [`Your verification code is ${note}. Enter it on the event page within 15 minutes.`], button: 'Open event page', help: 'Ignore this email if you did not request it.', notice: 'Joining the waitlist does not grant admission or reserve a spot.',
    };
    case 'waitlist-offer': return {
      subject: `A spot is available for ${title}`, label: 'YOUR WAITLIST OFFER', heading: 'Your turn to join us.', preview: 'Complete registration before your reserved spot expires.',
      paragraphs: [note || 'Open Pluto to claim your reserved admission pass.'], button: 'Claim my spot', help: 'This link is private and expires at the time shown above.', notice: 'A paid pass requires successful payment. Admission QR codes stay in Pluto.',
    };
    case 'announcement': case 'event-reminder': case 'event-location': case 'event-rescheduled': case 'event-cancelled': return {
      subject: `${kind === 'event-cancelled' ? 'Cancelled: ' : kind === 'event-location' ? 'Location available: ' : kind === 'event-reminder' ? 'Reminder: ' : 'Update: '}${title}`,
      label: kind === 'event-cancelled' ? 'EVENT CANCELLED' : kind === 'event-location' ? 'LOCATION AVAILABLE' : kind === 'event-reminder' ? 'EVENT REMINDER' : 'EVENT UPDATE',
      heading: input.heading || title, preview: note?.slice(0, 120) || 'Open Pluto for the latest event information.', paragraphs: [note || 'Check Pluto for the latest event information.'],
      button: 'Open Pluto', help: '', notice: 'Exact private locations and admission QR codes stay in the Pluto app.',
    };
    case 'rsvp-verification': return {
      subject: `${title} RSVP email code`, label: 'VERIFY YOUR EMAIL', heading: 'One more step to RSVP.',
      preview: 'Confirm your email address to submit your RSVP.',
      paragraphs: [`Your verification code is ${note}. Enter it on the event page within 15 minutes.`, 'This code verifies your email only. Organizer approval is still required when applicable.'],
      button: 'Open event page', help: 'If you did not request this code, ignore this email.', notice: 'This email does not grant admission or reserve capacity.',
    };
    case 'plan-started': return {
      subject: `Your ${title} payment plan is set`, label: 'PAYMENT PLAN STARTED', heading: 'Your tickets are on hold.',
      preview: `Your deposit for ${title} is in. We'll charge the rest on schedule.`,
      paragraphs: ['Thanks! Your deposit is in and your tickets are held for you. We will charge your saved card on each date below and email you three days before every payment.', 'Your tickets and QR codes appear in the Pluto app as soon as the last payment clears.'],
      button: 'View my payment plan', help: 'You can pay early, pay off the balance or change your card at any time from My tickets.', note, noteLabel: true,
      notice: 'Payment plans are layaway, not a loan: no interest and no credit check. The plan fee is non-refundable. If a payment is not made within 10 days of a failed charge, the order is cancelled and what you paid toward tickets becomes Pluto ticket credit for 12 months.',
    };
    case 'plan-payment': return {
      subject: `${title} payment received`, label: 'PAYMENT RECEIVED', heading: 'Payment received.',
      preview: `We received ${money(amount || 0, order.currency)} toward your ${title} tickets.`,
      paragraphs: [`We received ${money(amount || 0, order.currency)} toward your ${title} tickets. Thank you!`],
      button: 'View my payment plan', help: '', note, noteLabel: true,
      notice: 'Your tickets and QR codes appear in the Pluto app as soon as the last payment clears.',
    };
    case 'plan-reminder': return {
      subject: `Upcoming ${title} payment`, label: 'PAYMENT REMINDER', heading: 'Your next payment is coming up.',
      preview: `Your next ${title} payment plan charge is in a few days.`,
      paragraphs: ['Just a heads-up that your next payment plan charge is coming up. Nothing to do if your card is up to date.'],
      button: 'Review my payment plan', help: 'Need to change your card? Update it from My tickets before the charge date.', note, noteLabel: true,
      notice: 'You can pay early or pay off your balance at any time.',
    };
    case 'plan-failed': return {
      subject: `Action needed: ${title} payment didn't go through`, label: 'PAYMENT FAILED', heading: "Your payment didn't go through.",
      preview: `We couldn't charge your card for ${title}. Update it to keep your tickets.`,
      paragraphs: ["We couldn't charge your saved card for your payment plan. We'll try again automatically, but the quickest fix is to update your card or pay now."],
      button: 'Fix my payment', help: 'Your tickets stay on hold during the grace period.', note, noteLabel: true,
      notice: 'If you no longer want the tickets, you can cancel the plan from My tickets and what you paid toward tickets becomes Pluto ticket credit.',
    };
    case 'plan-final-notice': return {
      subject: `Final notice: your ${title} tickets`, label: 'FINAL NOTICE', heading: 'Last chance to keep your tickets.',
      preview: `Your ${title} payment plan is past due. Pay now to keep your tickets.`,
      paragraphs: ['Your payment plan is still past due after our automatic retries. Please update your card or pay now to keep your tickets.'],
      button: 'Pay now', help: '', note, noteLabel: true,
      notice: 'After the grace period your order is cancelled and the tickets go back on sale. What you paid toward tickets becomes Pluto ticket credit for 12 months.',
    };
    case 'plan-cancelled': return {
      subject: `Your ${title} payment plan was cancelled`, label: 'PLAN CANCELLED', heading: 'Your payment plan was cancelled.',
      preview: amount ? `${money(amount, order.currency)} is now Pluto ticket credit on your account.` : `Your ${title} payment plan was cancelled.`,
      paragraphs: ['Your payment plan has been cancelled and the held tickets were released.', ...(amount ? ['The good news: the money you paid toward tickets is not lost. It is now Pluto ticket credit, and it is applied automatically at checkout when you are signed in.'] : [])],
      button: 'View my credit', help: 'Use your credit for this event while tickets remain, or for any Pluto event in the next 12 months.', note, noteLabel: true,
      notice: 'Ticket credit is separate from Pluto Points and cannot be exchanged for cash. The payment plan fee is non-refundable.',
    };
    case 'plan-card-expiring': return {
      subject: `Update your card for your ${title} payment plan`, label: 'CARD EXPIRING', heading: 'Your card expires before your plan ends.',
      preview: `The card on your ${title} payment plan expires before your last payment. Update it to avoid a missed payment.`,
      paragraphs: ['The card saved on your payment plan expires before your final payment is due. Update it now so your next payments go through and your tickets stay on hold.'],
      button: 'Update my card', help: 'It takes a minute from My tickets. Your schedule and amounts stay the same.', note, noteLabel: true,
      notice: 'If a payment fails we retry automatically, but an up-to-date card avoids any risk to your tickets.',
    };
    case 'credit-expiring': return {
      subject: 'Your Pluto ticket credit expires soon', label: 'TICKET CREDIT', heading: `You have ${money(amount || 0, order.currency)} to spend.`,
      preview: `Your ${money(amount || 0, order.currency)} Pluto ticket credit expires soon. Use it on any Pluto event.`,
      paragraphs: [`You have ${money(amount || 0, order.currency)} in Pluto ticket credit, and it expires soon. It's applied automatically when you check out for any Pluto event while signed in.`],
      button: 'Find an event', help: 'Sign in with the same account when you check out and the credit comes off your total.', note, noteLabel: true,
      notice: 'Ticket credit is separate from Pluto Points and cannot be exchanged for cash.',
    };
    case 'refund-plan': return {
      subject: `${title} payment plan refund`, label: 'REFUND PROCESSED', heading: 'Your refund is on its way.',
      preview: `Your ${money(amount || 0, order.currency)} payment plan refund for ${title} was processed.`,
      paragraphs: [`We refunded ${money(amount || 0, order.currency)} to the card${amount ? 's' : ''} used for your payment plan. Refunds usually appear within 5 to 10 business days.`],
      button: 'View my tickets', help: '',
      notice: 'Your payment plan has ended and its held tickets were released.',
    };
    case 'receipt': return {
      subject: `Your ${title} tickets`, label: 'ORDER CONFIRMED', heading: 'See you on the dance floor.',
      preview: `Your ${title} order is confirmed. Open your tickets in the Pluto app.`,
      paragraphs: ['Thanks for joining us. Your receipt and tickets are ready in the Pluto app.'],
      button: 'Open my tickets', help: linkHelp,
      notice: 'Keep this email for your records. Open the app at the door to show your admission QR. QR codes stay in the app; no ticket PDF is attached.',
    };
    case 'recovery': return {
      subject: `Your ${title} tickets`, label: 'SECURE ORDER ACCESS', heading: 'Back to your tickets.',
      preview: `Use this secure link to recover your ${title} order.`,
      paragraphs: ['Use the button below to recover your order in the Pluto app.'],
      button: 'Recover my order', help: 'This link expires in 30 minutes and can be used once.',
      notice: 'If you did not request this email, you can ignore it. Keep this link private: it gives access to your order.',
    };
    case 'transfer': return {
      subject: `A ${title} ticket was sent to you`, label: 'TICKET TRANSFER', heading: 'A ticket is waiting for you.',
      preview: `Accept your ${title} ticket in the Pluto app.`,
      paragraphs: ['Someone sent you a ticket. Accept it in the Pluto app to make it yours.', 'Sign in with the email address that received this message.'],
      button: 'Accept my ticket', help: "Transfers close when the event's first admission window opens.",
      notice: 'This email is an invitation to accept a ticket. After accepting, open the app at the door to show your admission QR. QR codes stay in the app; no ticket PDF is attached.',
    };
    case 'refund': return {
      subject: `${title} refund confirmation`, label: 'REFUND PROCESSED', heading: 'Your refund is confirmed.',
      preview: `Your ${money(amount || 0, order.currency)} refund for ${title} was processed.`,
      paragraphs: ['Your refund was approved and processed by the event organizer.'],
      button: 'View my order', help: '',
      notice: 'Refunded tickets are no longer valid for admission. Check your order in the Pluto app for the current status of each ticket.',
    };
    case 'rsvp-pending': return {
      subject: `${title} RSVP received`, label: 'AWAITING APPROVAL', heading: 'Your RSVP is with us.',
      preview: `Your ${title} RSVP request is awaiting organizer approval.`,
      paragraphs: ['Your RSVP request was received. Organizer approval is required before you can attend or receive an admission QR.', 'We will email you when the organizer makes a decision.'],
      button: 'View RSVP status', help: linkHelp,
      notice: 'This request does not grant admission. QR codes stay in the app and become available only after approval; no ticket PDF is attached.',
    };
    case 'rsvp-declined': return {
      subject: `${title} RSVP declined`, label: 'RSVP UPDATE', heading: 'An update on your RSVP.',
      preview: `The organizer has declined your RSVP for ${title}.`,
      paragraphs: ['Your RSVP was declined by the event organizer. This does not grant admission.'],
      button: 'View my RSVP', help: linkHelp, note,
      notice: 'No admission pass has been issued for this RSVP. QR codes stay in the app; no ticket PDF is attached.',
    };
    case 'rsvp-confirmed': return {
      subject: `${title} RSVP confirmed`, label: 'RSVP CONFIRMED', heading: "You're on the list.",
      preview: `Your ${title} RSVP is confirmed. Your admission pass is in the Pluto app.`,
      paragraphs: ['Your RSVP is confirmed. Open your admission QR in the Pluto app.'],
      button: 'Open my RSVP pass', help: linkHelp,
      notice: 'This pass is for the named attendee and cannot be transferred. QR codes stay in the app; no ticket PDF is attached.',
    };
  }
}

/** Pure rendering: no remote requests, tracking pixels, admission credentials or attachments. */
export function renderTicketingEmail(input: TicketingEmailInput) {
  const c = content(input), { order, event, kind } = input;
  const begins = eventTime(event?.startAt, event?.timezone);
  const city = [event?.city, event?.region].filter(Boolean).join(', ');
  const reveal = event?.venueVisibility === 'holders' && event.venueRevealScheduled ? eventTime(event.venueRevealAt, event.timezone) : '';
  const location = event?.venueVisibility === 'holders' ? reveal ? `Exact location is shared with ticket holders in the app from ${reveal}.` : 'Exact location is shared with ticket holders in the app.' : '';
  const lines = new Map<string, { name: string; quantity: number; amount: number }>();
  if (kind === 'receipt') for (const unit of order.units) {
    const key = JSON.stringify([unit.offerId, unit.name, unit.amount]);
    const line = lines.get(key) || { name: unit.name, quantity: 0, amount: 0 };
    line.quantity++; line.amount += unit.amount; lines.set(key, line);
  }
  const totalLabel = kind === 'refund' ? 'Refund amount' : 'Order total';
  const total = kind === 'refund' ? input.amount || 0 : order.total;
  const showTotal = kind === 'receipt' || kind === 'refund';
  const showReference = kind !== 'transfer' && !!input.orderId;
  const calendarUrl = event?.slug ? `${input.baseUrl}/events/${encodeURIComponent(event.slug)}?calendar=1` : '';
  const reference = input.orderId.slice(0, 12).toUpperCase();
  const paragraph = (value: string, style = '') => `<p style="margin:0 0 16px;color:#ddd5e6;font-size:16px;line-height:1.65;${style}">${escape(value)}</p>`;
  const meta = (label: string, value: string) => `<tr><td style="padding:0 0 18px"><p style="margin:0 0 5px;color:#b7a5c5;font-size:11px;font-weight:700;letter-spacing:1.5px">${label}</p><p style="margin:0;color:#f7f3fc;font-size:15px;line-height:1.6;overflow-wrap:anywhere;word-break:break-word">${escape(value)}</p></td></tr>`;
  const summary = [...lines.values()].map(line => `<tr><td style="padding:8px 12px 8px 0;color:#ddd5e6;font-size:14px;line-height:1.5;overflow-wrap:anywhere;word-break:break-word">${escape(line.name)} &times; ${line.quantity}</td><td align="right" style="padding:8px 0;color:#f7f3fc;font-size:14px;white-space:nowrap">${escape(money(line.amount, order.currency))}</td></tr>`).join('');
  const text = [
    ['PLUTO', input.staging ? 'STAGING · TEST EMAIL' : '', c.label].filter(Boolean).join('\n'), c.heading, ...c.paragraphs,
    [order.eventTitle, begins ? `Event begins: ${begins}` : '', city, location, showReference ? `Order reference: ${reference}` : ''].filter(Boolean).join('\n'),
    [...[...lines.values()].map(line => `${line.name} × ${line.quantity}: ${money(line.amount, order.currency)}`),
      showTotal ? `${totalLabel}: ${money(total, order.currency)}` : '',
      kind === 'receipt' && order.taxAmount ? `Includes tax: ${money(order.taxAmount, order.currency)}` : ''].filter(Boolean).join('\n'),
    c.note ? ((c as any).noteLabel ? `Payment details\n${c.note}` : `Organizer note: ${c.note}`) : '', `${c.button}: ${input.actionUrl}`, calendarUrl ? `Add to Calendar: ${calendarUrl}` : '', c.help, c.notice,
    `My tickets: ${input.baseUrl}/app/tickets\nPluto · Events for dance music enthusiasts`,
  ].filter(Boolean).join('\n\n');
  /**
   * Payment details arrive one item per line. "Label: value" lines become
   * aligned rows, a line ending in nothing but text becomes a small heading
   * (e.g. "Upcoming payments") or, when it is a sentence, a short paragraph.
   */
  const paymentDetails = (note: string) => {
    const rows = note.split('\n').map(line => line.trim()).filter(Boolean).map(line => {
      const pair = /^([^:.]{1,40}): (.+)$/.exec(line);
      if (pair) return `<tr><td style="padding:7px 12px 7px 0;color:#b7a5c5;font-size:14px;line-height:1.5;vertical-align:top">${escape(pair[1])}</td><td align="right" style="padding:7px 0;color:#f7f3fc;font-size:14px;font-weight:700;line-height:1.5;vertical-align:top">${escape(pair[2])}</td></tr>`;
      if (!/[.!?]$/.test(line)) return `<tr><td colspan="2" style="padding:16px 0 4px;color:#c4a2ff;font-size:11px;font-weight:700;letter-spacing:1.5px">${escape(line.toUpperCase())}</td></tr>`;
      return `<tr><td colspan="2" style="padding:10px 0 4px;color:#ddd5e6;font-size:14px;line-height:1.6">${escape(line)}</td></tr>`;
    }).join('');
    return `<table role="presentation" width="100%" cellspacing="0" cellpadding="0" border="0" style="margin:0 0 26px;background-color:#251c30;border:1px solid #493855;border-radius:12px"><tr><td style="padding:20px 24px">
<p style="margin:0 0 6px;color:#ffcc8b;font-size:11px;font-weight:700;letter-spacing:1.5px">PAYMENT DETAILS</p>
<table role="presentation" width="100%" cellspacing="0" cellpadding="0" border="0">${rows}</table></td></tr></table>`;
  };
  const html = `<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1"><meta name="color-scheme" content="dark"><title>${escape(c.subject)}</title>
<style>@media only screen and (max-width:600px){.email-wrap{padding:16px 10px!important}.email-content{padding:28px 22px!important}.email-heading{font-size:29px!important}}</style></head>
<body style="margin:0;padding:0;background-color:#100e15;color:#f7f3fc;font-family:Arial,Helvetica,sans-serif;-webkit-text-size-adjust:100%">
<div style="display:none;font-size:1px;line-height:1px;color:#100e15;max-height:0;max-width:0;opacity:0;overflow:hidden;mso-hide:all">${escape(c.preview)}</div>
<table role="presentation" width="100%" cellspacing="0" cellpadding="0" border="0" bgcolor="#100e15"><tr><td class="email-wrap" align="center" style="padding:36px 16px">
<!--[if mso]><table role="presentation" width="600" cellspacing="0" cellpadding="0" border="0"><tr><td><![endif]-->
<table role="presentation" width="100%" cellspacing="0" cellpadding="0" border="0" style="max-width:600px">
<tr><td style="padding:0 8px 22px"><a href="${escape(input.baseUrl)}" style="text-decoration:none"><img src="${escape(input.baseUrl)}/assets/images/pluto-logo-email.png" width="72" height="70" alt="Pluto" style="display:block;width:72px;height:70px;border:0;outline:none;color:#f7f3fc;font-size:22px;font-weight:800"></a>${input.staging ? '<p style="margin:12px 0 0;color:#ffcc8b;font-size:11px;font-weight:700;letter-spacing:1.5px">STAGING · TEST EMAIL</p>' : ''}</td></tr>
<tr><td style="background-color:#1b1523;border:1px solid #3e304c;border-radius:20px;overflow:hidden">
<table role="presentation" width="100%" cellspacing="0" cellpadding="0" border="0">
<tr><td class="email-content" style="padding:38px 38px 34px">
<p style="margin:0 0 16px;color:#ffcc8b;font-size:11px;font-weight:700;letter-spacing:2px">${c.label}</p>
<h1 class="email-heading" style="margin:0 0 20px;color:#f7f3fc;font-size:36px;line-height:1.18;letter-spacing:-1px;font-weight:800">${escape(c.heading)}</h1>
${c.paragraphs.map(value => paragraph(value)).join('')}
<table role="presentation" width="100%" cellspacing="0" cellpadding="0" border="0" style="margin:26px 0;background-color:#251c30;border:1px solid #493855;border-radius:12px"><tr><td style="padding:24px">
<p style="margin:0 0 8px;color:#c4a2ff;font-size:11px;font-weight:700;letter-spacing:1.5px">THE EVENT</p>
<h2 style="margin:0 0 22px;color:#f7f3fc;font-size:23px;line-height:1.35;overflow-wrap:anywhere">${escape(order.eventTitle)}</h2>${calendarUrl ? `<p style="margin:0 0 20px"><a href="${escape(calendarUrl)}" style="color:#c4a2ff;font-size:14px">Add to Calendar</a></p>` : ''}
<table role="presentation" width="100%" cellspacing="0" cellpadding="0" border="0">${begins ? meta('EVENT BEGINS', begins) : ''}${city ? meta('CITY', city) : ''}</table>
${location ? paragraph(location, 'font-size:13px;line-height:1.6;') : ''}
${showReference ? `<p style="margin:0;color:#b7a5c5;font-size:11px;letter-spacing:1px">ORDER · ${escape(reference)}</p>` : ''}
${summary || showTotal ? `<table role="presentation" width="100%" cellspacing="0" cellpadding="0" border="0" style="margin-top:20px;border-top:1px solid #493855">${summary}${showTotal ? `<tr><td style="padding-top:18px;color:#f7f3fc;font-size:15px;font-weight:700">${totalLabel}</td><td align="right" style="padding-top:18px;color:#f7f3fc;font-size:23px;font-weight:700;white-space:nowrap">${escape(money(total, order.currency))}</td></tr>` : ''}</table>` : ''}
${kind === 'receipt' && order.taxAmount ? `<p style="margin:8px 0 0;color:#b7a5c5;font-size:12px;text-align:right">Includes tax ${escape(money(order.taxAmount, order.currency))}</p>` : ''}
</td></tr></table>
${c.note && (c as any).noteLabel ? paymentDetails(c.note) : ''}
${c.note && !(c as any).noteLabel ? `<table role="presentation" width="100%" cellspacing="0" cellpadding="0" border="0" style="margin:0 0 24px;border-left:3px solid #ffae45"><tr><td style="padding:4px 0 4px 16px"><p style="margin:0 0 8px;color:#ffcc8b;font-size:11px;font-weight:700;letter-spacing:1px">ORGANIZER NOTE</p><p style="margin:0;color:#ddd5e6;font-size:15px;line-height:1.6;white-space:pre-line;overflow-wrap:anywhere">${escape(c.note)}</p></td></tr></table>` : ''}
<table role="presentation" width="100%" cellspacing="0" cellpadding="0" border="0"><tr><td align="center" bgcolor="#c4a2ff" style="border-radius:10px;mso-padding-alt:17px 24px"><a href="${escape(input.actionUrl)}" style="display:block;padding:17px 24px;border:1px solid #c4a2ff;border-radius:10px;color:#20122c;font-size:16px;line-height:1.3;font-weight:700;text-align:center;text-decoration:none">${escape(c.button)} &rarr;</a></td></tr></table>
${c.help ? `<p style="margin:14px 0 0;color:#b7a5c5;font-size:12px;line-height:1.6;text-align:center">${escape(c.help)}</p>` : ''}
<p style="margin:28px 0 0;padding-top:24px;border-top:1px solid #3e304c;color:#b7a5c5;font-size:13px;line-height:1.7">${escape(c.notice)}</p>
<p style="margin:16px 0 0;color:#b7a5c5;font-size:12px;line-height:1.7">Button not opening? <a href="${escape(input.actionUrl)}" style="color:#d5baff;text-decoration:underline">Use this direct link</a>.</p>
</td></tr></table></td></tr>
<tr><td align="center" style="padding:24px 20px 0"><p style="margin:0 0 12px;color:#b7a5c5;font-size:12px;line-height:1.6">Events for dance music enthusiasts.</p><p style="margin:0;color:#b7a5c5;font-size:12px;line-height:1.6"><a href="${escape(input.baseUrl)}/app/tickets" style="color:#d5baff;text-decoration:underline">My tickets</a><span style="padding:0 12px">·</span><a href="${escape(input.baseUrl)}/events" style="color:#d5baff;text-decoration:underline">Explore Pluto</a></p></td></tr>
</table><!--[if mso]></td></tr></table><![endif]-->
</td></tr></table></body></html>`;
  return { subject: c.subject, text, html };
}

// An in-flight job sent by the previous release must retain its original provider
// payload. Resend rejects a different payload under the same idempotency key.
export function legacyTicketingEmail(input: TicketingEmailInput) {
  const { kind, order, actionUrl, note } = input;
  let subject = `Your ${order.eventTitle} tickets`, text = '';
  if (kind === 'recovery') text = `Recover your order in the Pluto app: ${actionUrl}\nThis link expires in 30 minutes and can be used once.`;
  else if (kind === 'transfer') { subject = `A ${order.eventTitle} ticket was sent to you`; text = `Accept your ticket in the Pluto app: ${actionUrl}\nTransfers close when the event's first admission window opens.`; }
  else if (kind === 'refund') { subject = `${order.eventTitle} refund confirmation`; text = `Your refund of $${((input.amount || 0) / 100).toFixed(2)} was approved and processed. Refunded tickets are no longer valid.`; }
  else if (kind.startsWith('rsvp-')) {
    subject = `${order.eventTitle} RSVP ${kind === 'rsvp-pending' ? 'received' : kind === 'rsvp-declined' ? 'declined' : 'confirmed'}`;
    text = kind === 'rsvp-pending' ? 'Your RSVP request was received. Organizer approval is required before you can attend or receive an admission QR. Check the current status in the Pluto app.' : kind === 'rsvp-declined' ? `Your RSVP was declined. This does not grant admission.${note ? `\nOrganizer note: ${note}` : ''}` : 'Your RSVP is confirmed. Open your admission QR in the Pluto app. This pass is for the named attendee and cannot be transferred.';
    text += `\nView your RSVP: ${actionUrl}\nThis link can be opened once within 30 days. QR codes stay in the app; no ticket PDF is attached.`;
  } else text = `Thanks for joining us. Your order total is $${(order.total / 100).toFixed(2)}.\nOpen the Pluto app to view your receipt, tickets and venue details: ${actionUrl}\nThis link can be opened once within 30 days. You can request another link from My tickets. Admission tickets are kept in the app; no ticket PDF is attached.`;
  return { subject, text };
}
