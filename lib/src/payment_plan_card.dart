import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'theme/pluto_ui.dart';

/// Buyer actions on a payment plan. `due` pays what is owed now (or the next
/// installment early), `balance` pays the plan off, `card` replaces the card.
typedef PlanAction = Future<void> Function(
    Map<String, dynamic> plan, String action);

const Color _muted = Color(0xFFBDB0CB);
const Color _accent = Color(0xFFD49CFF);
const Color _warning = Color(0xFFFFB4AB);

String planMoney(dynamic cents) => NumberFormat.simpleCurrency(name: 'USD')
    .format((cents as num? ?? 0) / 100);

String _date(dynamic millis) => millis is num
    ? DateFormat.yMMMd().format(DateTime.fromMillisecondsSinceEpoch(millis.toInt()))
    : '';

/// One payment plan in the wallet: progress, next payment and actions.
class PaymentPlanCard extends StatelessWidget {
  const PaymentPlanCard(
      {super.key,
      required this.plan,
      required this.busy,
      required this.onAction,
      required this.onCancel});

  final Map<String, dynamic> plan;
  final bool busy;
  final PlanAction onAction;
  final Future<void> Function(Map<String, dynamic> plan) onCancel;

  @override
  Widget build(BuildContext context) {
    final String status = plan['status'] as String? ?? '';
    final bool live = status == 'active' || status == 'past-due';
    final bool pastDue = status == 'past-due';
    final num total = plan['total'] as num? ?? 0;
    final num paid = (plan['paid'] as num? ?? 0) +
        (plan['creditApplied'] as num? ?? 0);
    final num outstanding = plan['outstanding'] as num? ?? 0;
    final double progress =
        total <= 0 ? 0 : (paid / total).clamp(0, 1).toDouble();
    final Map<dynamic, dynamic>? next = plan['nextPayment'] as Map?;
    final Map<dynamic, dynamic>? card = plan['card'] as Map?;
    final List<dynamic> schedule = plan['schedule'] as List? ?? <dynamic>[];
    final List<dynamic> tickets = plan['tickets'] as List? ?? <dynamic>[];
    final Color border = pastDue
        ? _warning.withValues(alpha: .6)
        : _accent.withValues(alpha: .45);
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: PlutoSurface(
        borderColor: border,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(children: <Widget>[
              Expanded(
                child: Text('PAYMENT PLAN',
                    style: TextStyle(
                        color: _accent.withValues(alpha: .9),
                        fontSize: 11,
                        letterSpacing: 1.4,
                        fontWeight: FontWeight.w800)),
              ),
              _StatusChip(status: status),
            ]),
            const SizedBox(height: 10),
            Text(plan['eventTitle'] as String? ?? 'Pluto event',
                style: const TextStyle(
                    fontSize: 21, height: 1.25, fontWeight: FontWeight.w800)),
            if (tickets.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(_ticketSummary(tickets),
                    style: const TextStyle(color: _muted, height: 1.5)),
              ),
            const SizedBox(height: 18),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: <Widget>[
                Expanded(
                  child: Text.rich(TextSpan(children: <InlineSpan>[
                    TextSpan(
                        text: planMoney(paid),
                        style: const TextStyle(
                            fontSize: 26, fontWeight: FontWeight.w900)),
                    TextSpan(
                        text: '  of ${planMoney(total)} paid',
                        style: const TextStyle(color: _muted, fontSize: 14)),
                  ])),
                ),
                Text('${(progress * 100).round()}%',
                    style: const TextStyle(
                        color: _accent, fontWeight: FontWeight.w800)),
              ],
            ),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: LinearProgressIndicator(
                value: progress,
                minHeight: 8,
                backgroundColor: Colors.white.withValues(alpha: .08),
                color: pastDue ? PlutoColors.orange : _accent,
              ),
            ),
            const SizedBox(height: 16),
            if (pastDue) _pastDueNotice(),
            if (live && next != null)
              _row(Icons.event_outlined, 'Next payment',
                  '${planMoney(next['amount'])} on ${next['label'] ?? _date(next['dueAt'])}'),
            if (live)
              _row(Icons.account_balance_wallet_outlined, 'Remaining',
                  planMoney(outstanding)),
            if (live && card != null)
              _row(Icons.credit_card, 'Card',
                  '${_brand(card['brand'])} ending ${card['last4'] ?? '••••'}'),
            if (status == 'paying-off')
              _note('Your plan is paid off. Your tickets are being issued and '
                  'will show up here in a moment.'),
            if (status == 'paid')
              _note('Paid in full. Your tickets are in your wallet.'),
            if (status == 'cancelled')
              _note((plan['creditId'] as String? ?? '').isNotEmpty
                  ? 'This plan was cancelled. What you paid (minus the plan fee) '
                      'is now ticket credit on your account.'
                  : 'This plan was cancelled.'),
            if (status == 'refunded') _note('This plan was refunded.'),
            if (live) ...<Widget>[
              const SizedBox(height: 14),
              Wrap(spacing: 10, runSpacing: 10, children: <Widget>[
                FilledButton(
                  onPressed: busy ? null : () => onAction(plan, 'due'),
                  child: Text(pastDue
                      ? 'Pay ${planMoney(plan['dueNow'])} now'
                      : 'Pay next payment early'),
                ),
                OutlinedButton(
                  onPressed: busy ? null : () => onAction(plan, 'balance'),
                  child: Text('Pay off ${planMoney(outstanding)}'),
                ),
              ]),
              const SizedBox(height: 4),
              Wrap(spacing: 4, children: <Widget>[
                TextButton.icon(
                  onPressed: busy ? null : () => onAction(plan, 'card'),
                  icon: const Icon(Icons.credit_card, size: 18),
                  label: const Text('Change card'),
                ),
                TextButton(
                  onPressed: busy ? null : () => onCancel(plan),
                  style: TextButton.styleFrom(foregroundColor: _muted),
                  child: const Text('Cancel plan'),
                ),
              ]),
            ],
            if (schedule.isNotEmpty)
              Theme(
                data: Theme.of(context)
                    .copyWith(dividerColor: Colors.transparent),
                child: ExpansionTile(
                  // Its own storage key: without one it shares the wallet
                  // scroll view's PageStorage slot and reads back a scroll
                  // offset (double) as its expanded flag, which throws.
                  key: PageStorageKey<String>('plan-schedule-${plan['planId']}'),
                  tilePadding: EdgeInsets.zero,
                  childrenPadding: const EdgeInsets.only(bottom: 4),
                  iconColor: _accent,
                  collapsedIconColor: _muted,
                  title: const Text('Payment schedule',
                      style: TextStyle(
                          fontSize: 14, fontWeight: FontWeight.w700)),
                  children: <Widget>[
                    for (final dynamic entry in schedule)
                      _scheduleRow(entry as Map),
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                          'Includes a ${planMoney(plan['feeAmount'])} non-refundable plan fee. '
                          'Tickets are issued once the plan is paid in full.',
                          style: const TextStyle(
                              color: _muted, fontSize: 12, height: 1.5)),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _pastDueNotice() => Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: 14),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: _warning.withValues(alpha: .1),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: _warning.withValues(alpha: .35)),
        ),
        child: Text(
          'A payment didn’t go through. ${_sentence(plan['lastFailure'])}'
          'We’ll retry automatically, or pay now to stay on track. '
          '${(plan['graceEndsLabel'] as String? ?? '').isNotEmpty ? 'If it’s still unpaid on ${plan['graceEndsLabel']}, the plan is cancelled and what you’ve paid becomes ticket credit.' : ''}',
          style: const TextStyle(color: _warning, height: 1.55, fontSize: 13.5),
        ),
      );

  Widget _row(IconData icon, String label, String value) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Row(children: <Widget>[
          Icon(icon, size: 18, color: _accent),
          const SizedBox(width: 10),
          Text(label, style: const TextStyle(color: _muted)),
          const SizedBox(width: 12),
          Expanded(
            child: Text(value,
                textAlign: TextAlign.right,
                style: const TextStyle(fontWeight: FontWeight.w700)),
          ),
        ]),
      );

  Widget _note(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: Text(text, style: const TextStyle(color: _muted, height: 1.6)),
      );

  Widget _scheduleRow(Map<dynamic, dynamic> entry) {
    final num amount = entry['amount'] as num? ?? 0;
    final num paid = entry['paid'] as num? ?? 0;
    final bool done = paid >= amount;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(children: <Widget>[
        Icon(done ? Icons.check_circle : Icons.radio_button_unchecked,
            size: 18, color: done ? PlutoColors.mint : _muted),
        const SizedBox(width: 10),
        Expanded(
            child: Text(entry['label'] as String? ?? _date(entry['dueAt']),
                style: TextStyle(color: done ? _muted : null))),
        Text(planMoney(amount),
            style: TextStyle(
                fontWeight: FontWeight.w700,
                color: done ? _muted : null,
                decoration: done ? TextDecoration.lineThrough : null)),
      ]),
    );
  }

  static String _sentence(dynamic text) {
    final String value = (text as String? ?? '').trim();
    if (value.isEmpty) return '';
    return value.endsWith('.') ? '$value ' : '$value. ';
  }

  static String _ticketSummary(List<dynamic> names) {
    final Map<String, int> counts = <String, int>{};
    for (final dynamic name in names) {
      counts[name.toString()] = (counts[name.toString()] ?? 0) + 1;
    }
    return counts.entries
        .map((e) => e.value > 1 ? '${e.value} × ${e.key}' : e.key)
        .join(' · ');
  }

  static String _brand(dynamic brand) {
    final String text = (brand as String? ?? 'Card').trim();
    if (text.isEmpty) return 'Card';
    return text[0].toUpperCase() + text.substring(1);
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.status});
  final String status;

  @override
  Widget build(BuildContext context) {
    final (String label, Color color) = switch (status) {
      'active' => ('On track', PlutoColors.mint),
      'past-due' => ('Payment failed', _warning),
      'paying-off' => ('Paid off', PlutoColors.mint),
      'paid' => ('Paid off', PlutoColors.mint),
      'cancelled' => ('Cancelled', _muted),
      'refunded' => ('Refunded', _muted),
      _ => ('Starting', _accent),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .12),
        borderRadius: BorderRadius.circular(99),
        border: Border.all(color: color.withValues(alpha: .4)),
      ),
      child: Text(label,
          style: TextStyle(
              color: color, fontSize: 12, fontWeight: FontWeight.w700)),
    );
  }
}

/// Ticket credit balance. Credit applies automatically at checkout.
class TicketCreditCard extends StatelessWidget {
  const TicketCreditCard(
      {super.key, required this.credit, required this.onBrowse});

  final Map<String, dynamic> credit;
  final VoidCallback onBrowse;

  @override
  Widget build(BuildContext context) {
    final List<dynamic> rows = credit['credits'] as List? ?? <dynamic>[];
    final num available = credit['available'] as num? ?? 0;
    final Map<dynamic, dynamic>? soonest =
        rows.isEmpty ? null : rows.first as Map;
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: PlutoSurface(
        borderColor: PlutoColors.orange.withValues(alpha: .5),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(children: <Widget>[
              const Icon(Icons.redeem_outlined,
                  color: PlutoColors.orange, size: 26),
              const SizedBox(width: 12),
              const Expanded(
                child: Text('TICKET CREDIT',
                    style: TextStyle(
                        color: PlutoColors.orange,
                        fontSize: 11,
                        letterSpacing: 1.4,
                        fontWeight: FontWeight.w800)),
              ),
              Text(planMoney(available),
                  style: const TextStyle(
                      fontSize: 24, fontWeight: FontWeight.w900)),
            ]),
            const SizedBox(height: 12),
            const Text(
                'Your credit is applied automatically when you check out for any '
                'Pluto event while signed in. You can turn it off at checkout if '
                'you want to save it.',
                style: TextStyle(color: _muted, height: 1.6, fontSize: 14)),
            if (soonest != null) ...<Widget>[
              const SizedBox(height: 10),
              Text(
                  rows.length == 1
                      ? 'Expires ${_date(soonest['expiresAt'])}.'
                      : '${planMoney(soonest['remaining'])} expires ${_date(soonest['expiresAt'])}; the rest later.',
                  style: const TextStyle(
                      color: _muted, fontSize: 13, height: 1.5)),
            ],
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: onBrowse,
              icon: const Icon(Icons.explore_outlined),
              label: const Text('Use credit on an event'),
            ),
          ],
        ),
      ),
    );
  }
}
