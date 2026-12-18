import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pluto/src/payment_plan_card.dart';
import 'package:pluto/src/ticket_wallet_browser.dart';

Map<String, dynamic> _plan(String id, String status) => <String, dynamic>{
      'planId': id, 'eventTitle': 'Manafest 2027', 'status': status, 'total': 32000, 'paid': 10000,
      'creditApplied': 0, 'feeAmount': 1000, 'outstanding': 22000, 'dueNow': 0, 'tickets': <String>['Car Pass', 'Car Pass'],
      'card': <String, dynamic>{'brand': 'visa', 'last4': '4242'},
      'nextPayment': <String, dynamic>{'dueAt': 0, 'amount': 3143, 'label': 'Jan 18, 2027'},
      'schedule': <Map<String, dynamic>>[<String, dynamic>{'dueAt': 1, 'amount': 3143, 'paid': 0, 'label': 'Jan 18, 2027'}],
      'creditId': 'c',
    };

class Host extends StatefulWidget { const Host({super.key}); @override State<Host> createState() => HostState(); }
class HostState extends State<Host> {
  bool orders = false;
  @override
  Widget build(BuildContext context) => MaterialApp(home: Scaffold(body: Material(color: Colors.transparent, child: TicketWalletBrowser(
    header: <Widget>[
      TextButton(onPressed: () => setState(() => orders = !orders), child: const Text('toggle')),
      for (final p in [_plan('a', 'active'), _plan('b', 'cancelled')])
        PaymentPlanCard(plan: p, busy: false, onAction: (_, __) async {}, onCancel: (_) async {}),
    ],
    footer: const <Widget>[], tickets: const <dynamic>[], orders: const <dynamic>[], wallet: true, showOrders: orders,
    ticketBuilder: (_) => const SizedBox(), orderBuilder: (_) => const SizedBox(), onEvent: (_) {}))));
}

void main() {
  testWidgets('plan schedule survives switching to Orders and back after scrolling', (tester) async {
    tester.view.physicalSize = const Size(568, 1300); tester.view.devicePixelRatio = 1;
    await tester.pumpWidget(const Host());
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -200)); await tester.pumpAndSettle();
    await tester.tap(find.text('toggle')); await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('toggle')); await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
