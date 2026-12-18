import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pluto/src/payment_plan_card.dart';
import 'package:pluto/src/ticket_wallet.dart';

Map<String, dynamic> _plan(String status) => <String, dynamic>{
      'planId': 'p1',
      'eventTitle': 'Manafest 2027',
      'status': status,
      'total': 30000,
      'paid': 6000,
      'creditApplied': 0,
      'feeAmount': 1000,
      'outstanding': 25000,
      'dueNow': status == 'past-due' ? 12500 : 0,
      'tickets': <String>['GA', 'GA'],
      'card': <String, dynamic>{'brand': 'visa', 'last4': '4242'},
      'nextPayment': <String, dynamic>{
        'dueAt': 0,
        'amount': 12500,
        'label': 'Feb 1, 2027'
      },
      'schedule': <Map<String, dynamic>>[
        <String, dynamic>{'dueAt': 0, 'amount': 5000, 'paid': 5000, 'label': 'Dec 18, 2026'},
        <String, dynamic>{'dueAt': 1, 'amount': 12500, 'paid': 0, 'label': 'Feb 1, 2027'},
      ],
      'graceEndsLabel': 'Feb 11, 2027',
      'lastFailure': 'Your card was declined.',
    };

Widget _host(Widget child) => MaterialApp(
    home: Scaffold(body: SingleChildScrollView(child: child)));

void main() {
  test('wallet keeps payment plans and ticket credit from the account', () async {
    final result = await loadTicketWallet(
        signedIn: true,
        savedKeys: <String>[],
        readAccess: (_) => null,
        removeAccess: (_) {},
        request: (_, __) async => <String, dynamic>{
              'orders': <dynamic>[],
              'tickets': <dynamic>[],
              'plans': <dynamic>[_plan('active')],
              'credit': <String, dynamic>{'available': 4000, 'credits': <dynamic>[]},
            });
    expect((result['plans'] as List).single['planId'], 'p1');
    expect(result['credit']['available'], 4000);
  });

  testWidgets('active plan shows progress, next payment and actions',
      (tester) async {
    final actions = <String>[];
    await tester.pumpWidget(_host(PaymentPlanCard(
        plan: _plan('active'),
        busy: false,
        onAction: (plan, action) async => actions.add(action),
        onCancel: (_) async => actions.add('cancel'))));
    expect(find.text('Manafest 2027'), findsOneWidget);
    expect(find.text('2 × GA'), findsOneWidget);
    expect(find.text('On track'), findsOneWidget);
    expect(find.text(r'$125.00 on Feb 1, 2027'), findsOneWidget);
    expect(find.text('Visa ending 4242'), findsOneWidget);
    await tester.tap(find.text(r'Pay off $250.00'));
    await tester.tap(find.text('Change card'));
    await tester.tap(find.text('Cancel plan'));
    expect(actions, <String>['balance', 'card', 'cancel']);
  });

  testWidgets('past-due plan explains the grace period', (tester) async {
    await tester.pumpWidget(_host(PaymentPlanCard(
        plan: _plan('past-due'),
        busy: false,
        onAction: (_, __) async {},
        onCancel: (_) async {})));
    expect(find.text('Payment failed'), findsOneWidget);
    expect(find.textContaining('Your card was declined.'), findsOneWidget);
    expect(find.textContaining('Feb 11, 2027'), findsOneWidget);
    expect(find.text(r'Pay $125.00 now'), findsOneWidget);
  });

  testWidgets('credit card shows the balance and how to use it', (tester) async {
    var browsed = false;
    await tester.pumpWidget(_host(TicketCreditCard(
        credit: const <String, dynamic>{
          'available': 5000,
          'credits': <dynamic>[
            <String, dynamic>{'remaining': 5000, 'expiresAt': 1798761600000}
          ]
        },
        onBrowse: () => browsed = true)));
    expect(find.text(r'$50.00'), findsOneWidget);
    expect(find.textContaining('applied automatically'), findsOneWidget);
    await tester.tap(find.text('Use credit on an event'));
    expect(browsed, isTrue);
  });
}
