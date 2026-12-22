import { fail } from './domain';

// Pluto payment plans are layaway, not credit: no interest, a flat plan fee,
// tickets issue only after the last payment, and the buyer may stop at any
// time. Money already paid toward tickets is refunded to the card when a plan is cancelled.
export type PlanCadence = 'monthly' | 'biweekly';
export const planCadences: PlanCadence[] = ['monthly', 'biweekly'];
export const planGraceDays = 10;
export const planRetryDays = [3, 7, planGraceDays];
export const planReminderDays = 3;
export const creditLifetimeMs = 365 * 86400000;
const day = 86400000;
const dollars = (cents: number) => `$${(cents / 100).toFixed(cents % 100 ? 2 : 0)}`;

export interface PaymentPlanSettings {
  enabled: boolean;
  depositAmount: number;
  feeAmount: number;
  maxTickets: number;
  capacityPercent: number;
  // Smallest order (after discounts, before credit) that can use a plan.
  minimumTotal: number;
  cadences: PlanCadence[];
  // Empty means "derive from the event start": sign-ups close 60 days out and
  // the final payment is due 30 days out, so defaults can be resold.
  signupEndsAt: string;
  finalDueAt: string;
}

export const defaultPaymentPlan: PaymentPlanSettings = {
  enabled: false, depositAmount: 5000, feeAmount: 1000, maxTickets: 10, capacityPercent: 30, minimumTotal: 10000,
  cadences: [...planCadences], signupEndsAt: '', finalDueAt: '',
};

const whole = (value: unknown, label: string, min: number, max: number) => {
  if (!Number.isSafeInteger(value) || (value as number) < min || (value as number) > max) fail(`Check the payment plan ${label}.`);
  return value as number;
};
const optionalDate = (value: unknown, label: string) => {
  if (value === undefined || value === null || value === '') return '';
  if (typeof value !== 'string' || !/^\d{4}-\d{2}-\d{2}T/.test(value) || !Number.isFinite(Date.parse(value))) return fail(`Check the payment plan ${label}.`);
  return new Date(value).toISOString();
};

export function validatePaymentPlan(raw: any, startAt: string): PaymentPlanSettings {
  if (!raw || typeof raw !== 'object') return { ...defaultPaymentPlan, cadences: [...planCadences] };
  const cadences = Array.isArray(raw.cadences) ? planCadences.filter(c => raw.cadences.includes(c)) : [...planCadences];
  const settings: PaymentPlanSettings = {
    enabled: raw.enabled === true,
    depositAmount: whole(raw.depositAmount ?? defaultPaymentPlan.depositAmount, 'deposit', 100, 1000000),
    feeAmount: whole(raw.feeAmount ?? defaultPaymentPlan.feeAmount, 'fee', 0, 10000),
    maxTickets: whole(raw.maxTickets ?? defaultPaymentPlan.maxTickets, 'ticket limit', 1, 20),
    capacityPercent: whole(raw.capacityPercent ?? defaultPaymentPlan.capacityPercent, 'capacity share', 1, 100),
    minimumTotal: whole(raw.minimumTotal ?? defaultPaymentPlan.minimumTotal, 'minimum order', 0, 10000000),
    cadences: cadences.length ? cadences : fail('Choose at least one payment plan schedule.'),
    signupEndsAt: optionalDate(raw.signupEndsAt, 'sign-up deadline'),
    finalDueAt: optionalDate(raw.finalDueAt, 'final payment date'),
  };
  const { signupEndsAt, finalDueAt } = planWindow(settings, startAt);
  if (settings.enabled && finalDueAt >= Date.parse(startAt)) fail('The final payment plan date must be before the event starts.');
  if (settings.enabled && signupEndsAt > finalDueAt) fail('Payment plan sign-ups must close on or before the final payment date.');
  return settings;
}

export function planWindow(settings: PaymentPlanSettings, startAt: string) {
  const start = Date.parse(startAt);
  return {
    signupEndsAt: settings.signupEndsAt ? Date.parse(settings.signupEndsAt) : start - 60 * day,
    finalDueAt: settings.finalDueAt ? Date.parse(settings.finalDueAt) : start - 30 * day,
  };
}

/** Adds whole calendar months, keeping the day of month where it exists (Jan 31 + 1 month = Feb 28/29). */
export function addMonths(at: number, months: number) {
  const date = new Date(at), dayOfMonth = date.getUTCDate();
  const target = new Date(Date.UTC(date.getUTCFullYear(), date.getUTCMonth() + months, 1, date.getUTCHours(), date.getUTCMinutes(), date.getUTCSeconds(), date.getUTCMilliseconds()));
  const lastDay = new Date(Date.UTC(target.getUTCFullYear(), target.getUTCMonth() + 1, 0)).getUTCDate();
  target.setUTCDate(Math.min(dayOfMonth, lastDay));
  return target.getTime();
}

export function installmentDates(now: number, cadence: PlanCadence, finalDueAt: number, max = 24) {
  const dates: number[] = [];
  for (let n = 1; n <= max; n++) {
    const at = cadence === 'monthly' ? addMonths(now, n) : now + n * 14 * day;
    if (at > finalDueAt) break;
    dates.push(at);
  }
  return dates;
}

/** Splits an amount into equal cent installments; earlier payments carry any leftover cents. */
export function splitEvenly(amount: number, count: number) {
  if (count <= 0) return [];
  const base = Math.floor(amount / count), extra = amount - base * count;
  return Array.from({ length: count }, (_, index) => base + (index < extra ? 1 : 0));
}

export interface PlanQuote {
  cadence: PlanCadence | null; total: number; creditApplied: number; deposit: number; fee: number; dueToday: number;
  installments: { dueAt: number; amount: number }[];
}

/**
 * Prices a purchase paid with credit and/or a plan. With no cadence the buyer
 * pays the remaining balance today. Credit always reduces the ticket balance
 * first; the plan fee is charged with the deposit.
 */
export function planQuote(input: { settings?: PaymentPlanSettings; startAt: string; total: number; ticketCount: number; credit: number; cadence: PlanCadence | null; now?: number }): PlanQuote {
  const now = input.now ?? Date.now(), creditApplied = Math.max(0, Math.min(input.credit, input.total));
  const balance = input.total - creditApplied;
  if (!input.cadence) return { cadence: null, total: input.total, creditApplied, deposit: 0, fee: 0, dueToday: balance, installments: [] };
  const settings = input.settings;
  if (!settings?.enabled) fail('Payment plans are not offered for this event.', 409);
  if (!settings.cadences.includes(input.cadence)) fail('Choose an available payment schedule.', 409);
  const window = planWindow(settings, input.startAt);
  if (now >= window.signupEndsAt) fail('Payment plan sign-ups have closed for this event. You can still pay in full.', 409);
  const minimum = settings.minimumTotal ?? defaultPaymentPlan.minimumTotal;
  if (input.total < minimum) fail(`Payment plans are for orders of ${dollars(minimum)} or more.`, 409);
  if (input.ticketCount > settings.maxTickets) fail(`Payment plans are limited to ${settings.maxTickets} ticket${settings.maxTickets === 1 ? '' : 's'} per order.`, 409);
  const deposit = Math.min(settings.depositAmount, balance), remaining = balance - deposit;
  if (remaining <= 0) fail('This order is small enough to pay in full today.', 409);
  const dates = installmentDates(now, input.cadence, window.finalDueAt);
  if (!dates.length) fail('There is not enough time left for this payment schedule. Try a shorter schedule or pay in full.', 409);
  const amounts = splitEvenly(remaining, dates.length);
  return { cadence: input.cadence, total: input.total, creditApplied, deposit, fee: settings.feeAmount, dueToday: deposit + settings.feeAmount,
    installments: dates.map((dueAt, index) => ({ dueAt, amount: amounts[index] })) };
}

/** Retry schedule after a failed installment, measured from the first failure. */
export function nextRetryAt(failedAt: number, attemptsSinceFailure: number) {
  const offset = planRetryDays[attemptsSinceFailure];
  return offset === undefined ? null : failedAt + offset * day;
}

export interface CreditRow { id: string; remaining: number; held: number; expiresAt: number }
/** Spends the soonest-expiring credit first. */
export function allocateCredit(rows: CreditRow[], amount: number, now = Date.now()) {
  const allocations: { creditId: string; amount: number }[] = [];
  let left = amount;
  for (const row of [...rows].filter(r => r.expiresAt > now).sort((a, b) => a.expiresAt - b.expiresAt || a.id.localeCompare(b.id))) {
    if (left <= 0) break;
    const free = Math.max(0, row.remaining - row.held), take = Math.min(free, left);
    if (take > 0) { allocations.push({ creditId: row.id, amount: take }); left -= take; }
  }
  return allocations;
}
export function availableCredit(rows: CreditRow[], now = Date.now()) {
  return rows.filter(r => r.expiresAt > now).reduce((n, r) => n + Math.max(0, r.remaining - r.held), 0);
}
