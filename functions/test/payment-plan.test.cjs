const test = require('node:test');
const assert = require('node:assert/strict');
const { addMonths, allocateCredit, availableCredit, installmentDates, nextRetryAt, planQuote, splitEvenly, validatePaymentPlan } = require('../lib/ticketing/payment-plan');

const day = 86400000;
test('monthly dates keep the day of month and clamp short months', () => {
  const jan31 = Date.UTC(2027, 0, 31, 15);
  assert.equal(new Date(addMonths(jan31, 1)).toISOString(), '2027-02-28T15:00:00.000Z');
  assert.equal(new Date(addMonths(jan31, 2)).toISOString(), '2027-03-31T15:00:00.000Z');
  assert.deepEqual(installmentDates(0, 'biweekly', 30 * day), [14 * day, 28 * day]);
});

test('installments split evenly with leftover cents first and quotes add up', () => {
  assert.deepEqual(splitEvenly(1000, 3), [334, 333, 333]);
  const now = Date.UTC(2027, 0, 1), startAt = new Date(now + 150 * day).toISOString();
  const settings = validatePaymentPlan({ enabled: true }, startAt);
  assert.equal(settings.depositAmount, 5000); assert.equal(settings.feeAmount, 1000);
  const quote = planQuote({ settings, startAt, total: 30001, ticketCount: 2, credit: 0, cadence: 'monthly', now });
  assert.equal(quote.dueToday, 6000);
  assert.equal(quote.deposit + quote.installments.reduce((n, e) => n + e.amount, 0), 30001);
  assert.ok(quote.installments.at(-1).dueAt <= Date.parse(startAt) - 30 * day, 'final payment is due 30 days before the event by default');
  const credited = planQuote({ settings, startAt, total: 30000, ticketCount: 2, credit: 45000, cadence: null, now });
  assert.equal(credited.creditApplied, 30000); assert.equal(credited.dueToday, 0);
  assert.throws(() => planQuote({ settings, startAt, total: 4000, ticketCount: 1, credit: 0, cadence: 'monthly', now }), /pay in full/);
  assert.throws(() => planQuote({ settings, startAt, total: 30000, ticketCount: 5, credit: 0, cadence: 'monthly', now }), /limited to 4/);
  assert.throws(() => planQuote({ settings: { ...settings, enabled: false }, startAt, total: 30000, ticketCount: 1, credit: 0, cadence: 'monthly', now }), /not offered/);
});

test('plan settings reject a final payment after the event and late sign-ups', () => {
  const startAt = '2027-06-01T00:00:00.000Z';
  assert.throws(() => validatePaymentPlan({ enabled: true, finalDueAt: '2027-06-02T00:00:00.000Z' }, startAt), /before the event/);
  assert.throws(() => validatePaymentPlan({ enabled: true, signupEndsAt: '2027-05-20T00:00:00.000Z', finalDueAt: '2027-05-10T00:00:00.000Z' }, startAt), /close on or before/);
  assert.throws(() => validatePaymentPlan({ enabled: true, cadences: [] }, startAt), /at least one/);
  assert.equal(validatePaymentPlan(null, startAt).enabled, false);
});

test('retries land on days 3, 7 and 10 after the first failure', () => {
  assert.deepEqual([0, 1, 2, 3].map(n => nextRetryAt(0, n)), [3 * day, 7 * day, 10 * day, null]);
});

test('credit spends the soonest-expiring balance first and ignores expired credit', () => {
  const rows = [{ id: 'b', remaining: 3000, held: 0, expiresAt: 20 }, { id: 'a', remaining: 2000, held: 500, expiresAt: 10 }, { id: 'old', remaining: 9000, held: 0, expiresAt: 1 }];
  assert.equal(availableCredit(rows, 5), 4500);
  assert.deepEqual(allocateCredit(rows, 4000, 5), [{ creditId: 'a', amount: 1500 }, { creditId: 'b', amount: 2500 }]);
});
