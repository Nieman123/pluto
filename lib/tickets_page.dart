import 'dart:async';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher_string.dart';
import 'src/calendar_picker.dart';
import 'src/email_verification.dart';
import 'src/html_open_link.dart';
import 'src/offline_ticket_cache.dart';
import 'src/payment_plan_card.dart';
import 'src/theme/custom_theme.dart';
import 'src/theme/pluto_ui.dart';
import 'src/ticket_access_store.dart';
import 'src/ticket_checkout_cleanup.dart';
import 'src/ticket_qr.dart';
import 'src/ticket_wallet.dart';
import 'src/ticket_wallet_browser.dart';
import 'ticketing_repository.dart';

class TicketsPage extends StatefulWidget {
  const TicketsPage({super.key, required this.uri});
  final Uri uri;
  @override
  State<TicketsPage> createState() => _TicketsPageState();
}

class _TicketsPageState extends State<TicketsPage> with WidgetsBindingObserver {
  final TicketingRepository _repository = TicketingRepository();
  final OfflineTicketCache _cache = OfflineTicketCache(
      read: ticketAccessRead,
      write: ticketAccessWrite,
      remove: ticketAccessRemove,
      keys: ticketAccessKeys);
  String? _lastAccount;
  final TextEditingController _email = TextEditingController();
  StreamSubscription<User?>? _authSubscription;
  Map<String, dynamic>? _data;
  String? _orderId;
  String? _planId;
  String? _holderToken;
  String? _transferToken;
  String? _error;
  String? _notice;
  bool _busy = false;
  bool _refreshAfterAuthChange = false;
  static const bool _showAddToWallet =
      bool.fromEnvironment('TICKETING_WALLET_UI_ENABLED');
  Timer? _locationRevealTimer;
  Map<String, dynamic> _digitalWallets = <String, dynamic>{};
  String _money(dynamic cents) => NumberFormat.simpleCurrency(name: 'USD')
      .format((cents as num? ?? 0) / 100);
  /// "partially-refunded" reads as "Partially refunded".
  static String _sentence(String status) => status.isEmpty
      ? ''
      : status[0].toUpperCase() + status.substring(1).replaceAll('-', ' ');

  String _orderLabel(Map<dynamic, dynamic> order) {
    if (order['method'] != 'rsvp') {
      return '${_sentence(order['status'] as String? ?? '')} · ${_money(order['total'])}';
    }
    return 'RSVP · ${switch (order['rsvpStatus']) {
      'pending' => 'Awaiting approval',
      'approved' => 'Approved',
      'declined' => 'Declined',
      'withdrawn' => 'Withdrawn',
      _ => 'Status unavailable',
    }}';
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _orderId = widget.uri.queryParameters['order'];
    _planId = widget.uri.queryParameters['plan'];
    _lastAccount = FirebaseAuth.instance.currentUser?.uid;
    _authSubscription = FirebaseAuth.instance.authStateChanges().listen((_) {
      final uid = FirebaseAuth.instance.currentUser?.uid;
      if (_lastAccount == uid) return;
      if (_lastAccount != null && _lastAccount != uid)
        _cache.clear('account-$_lastAccount');
      _lastAccount = uid;
      if (mounted) setState(() => _data = null);
      if (!_busy) {
        _refresh();
      } else {
        _refreshAfterAuthChange = true;
      }
    });
    _openLink();
  }

  @override
  void didUpdateWidget(TicketsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.uri != widget.uri) {
      if (oldWidget.uri.queryParameters['order'] ==
              widget.uri.queryParameters['order'] &&
          oldWidget.uri.queryParameters['plan'] ==
              widget.uri.queryParameters['plan'] &&
          oldWidget.uri.fragment == widget.uri.fragment) {
        setState(() {});
        return;
      }
      _orderId = widget.uri.queryParameters['order'];
      _planId = widget.uri.queryParameters['plan'];
      _holderToken = null;
      _transferToken = null;
      _data = null;
      _openLink();
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted)
        setState(
            () => _error = error.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) setState(() => _busy = false);
      if (mounted && _refreshAfterAuthChange) {
        _refreshAfterAuthChange = false;
        _refresh();
      }
    }
  }

  Future<void> _openLink() => _run(() async {
        final Map<String, String> fragments =
            Uri.splitQueryString(widget.uri.fragment);
        if (fragments['recovery'] != null) {
          final Map<String, dynamic> result = await _repository.request(
              'recover/accept',
              <String, dynamic>{'token': fragments['recovery']});
          _orderId = result['orderId'] as String;
          await ticketAccessWrite(
              'pluto-order-$_orderId', result['accessKey'] as String);
          if (mounted) context.replace('/tickets?order=$_orderId');
        }
        if (fragments['transfer'] != null) {
          _transferToken = fragments['transfer'];
          try {
            // Accepted links work on a second device as well as this browser.
            await _repository
                .request('holder', <String, dynamic>{'token': _transferToken});
            _holderToken = _transferToken;
            await ticketAccessWrite(
                'pluto-holder-$_holderToken', _holderToken!);
            _transferToken = null;
          } catch (error) {
            if (!error.toString().contains('not found')) rethrow;
          }
        }
        if (_planId != null) await _returnFromPlanCheckout(_planId!);
        await _load();
      });

  /// Stripe sends buyers back here after a deposit, payment or card change.
  /// Refreshing verifies the session now instead of waiting for the webhook.
  Future<void> _returnFromPlanCheckout(String planId) async {
    _planId = null;
    if (FirebaseAuth.instance.currentUser == null) {
      _notice = 'Sign in to see your payment plan.';
      return;
    }
    try {
      final Map<String, dynamic> plan = await _repository.request('plan/view',
          <String, dynamic>{'planId': planId, 'refresh': true});
      _notice = switch (plan['status']) {
        'active' =>
          'You’re on the plan for ${plan['eventTitle']}. We’ll email a reminder before each payment.',
        'past-due' =>
          'Your plan for ${plan['eventTitle']} still has a payment due.',
        'paying-off' || 'paid' =>
          'Your plan for ${plan['eventTitle']} is paid off. Your tickets are on the way.',
        'open' || 'provisioning' =>
          'Your payment is still processing. Refresh in a moment.',
        _ => null,
      };
    } catch (_) {
      _notice = 'Your payment plan is updating. Refresh in a moment.';
    }
    if (mounted) context.replace('/tickets');
  }

  Future<void> _planAction(Map<String, dynamic> plan, String action) =>
      _run(() async {
        final Map<String, dynamic> result =
            await _repository.request('plan/action', <String, dynamic>{
          'planId': plan['planId'],
          'action': action,
          'nativeApp': !kIsWeb,
        });
        final String url = result['url'] as String;
        if (kIsWeb) {
          await htmlNavigateTo(url);
        } else {
          await launchUrlString(url, mode: LaunchMode.externalApplication);
        }
      });

  Future<void> _cancelPlan(Map<String, dynamic> plan) async {
    // refundOnCancel already excludes the plan fee; older servers send only 'paid'.
    final num refund = plan['refundOnCancel'] as num? ?? plan['paid'] as num? ?? 0;
    final num credit = plan['creditApplied'] as num? ?? 0;
    final bool? confirmed = await showDialog<bool>(
        context: context,
        builder: (BuildContext context) => Theme(
            data: _walletTheme,
            child: AlertDialog(
              title: const Text('Cancel payment plan?'),
              content: Text(
                  'Your spot for ${plan['eventTitle']} goes back on sale. '
                  '${refund > 0 ? '${planMoney(refund)} is refunded to your card. ' : ''}'
                  '${credit > 0 ? 'The ${planMoney(credit)} of ticket credit you used goes back on your account. ' : ''}'
                  'The ${planMoney(plan['feeAmount'])} plan fee isn’t refundable.'),
              actions: <Widget>[
                TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('Keep my plan')),
                FilledButton(
                    style: FilledButton.styleFrom(
                        backgroundColor: const Color(0xFFFFB4AB),
                        foregroundColor: const Color(0xFF3A0A0A)),
                    onPressed: () => Navigator.pop(context, true),
                    child: const Text('Cancel plan')),
              ],
            )));
    if (confirmed != true || !mounted) return;
    await _run(() async {
      await _repository.request(
          'plan/cancel', <String, dynamic>{'planId': plan['planId']});
      _notice = 'Your plan was cancelled. Your refund is on its way.';
      await _load();
    });
  }

  Future<void> _load() async {
    // Provider setup is optional and must not prevent access to in-app tickets.
    if (_showAddToWallet) {
      try {
        _digitalWallets = await _repository.request('wallet/options');
      } catch (_) {
        _digitalWallets = <String, dynamic>{};
      }
    }
    if (_holderToken != null)
      _data = await _cachedRequest(
          'holder', <String, dynamic>{'token': _holderToken});
    else if (_orderId != null)
      _data = await _cachedRequest('order', <String, dynamic>{
        'orderId': _orderId,
        if (!kIsWeb && FirebaseAuth.instance.currentUser?.emailVerified == true)
          'claimPurchases': true,
        'accessKey': ticketAccessRead('pluto-order-$_orderId')
      });
    else
      _data = await _wallet();
    _scheduleLocationRefresh();
    if (mounted) setState(() {});
  }

  void _scheduleLocationRefresh() {
    _locationRevealTimer?.cancel();
    final venues = <dynamic>[
      _data?['venue'],
      ...((_data?['tickets'] as List?) ?? <dynamic>[])
          .map((dynamic t) => (t as Map)['venue'])
    ];
    final times = venues
        .whereType<Map>()
        .where((v) => v['available'] == false)
        .map((v) => DateTime.tryParse(v['revealAt'] as String? ?? ''))
        .whereType<DateTime>()
        .toList()
      ..sort();
    if (times.isEmpty) return;
    final seconds =
        (times.first.difference(DateTime.now()).inSeconds + 2).clamp(5, 43200);
    _locationRevealTimer =
        Timer(Duration(seconds: seconds), _refreshRevealedLocation);
  }

  void _refreshRevealedLocation() {
    if (!mounted) return;
    if (_busy) {
      _locationRevealTimer =
          Timer(const Duration(seconds: 5), _refreshRevealedLocation);
      return;
    }
    _refresh();
  }

  Future<Map<String, dynamic>> _wallet() => loadTicketWallet(
      request: _cachedRequest,
      signedIn: FirebaseAuth.instance.currentUser != null,
      claimPurchases:
          !kIsWeb && FirebaseAuth.instance.currentUser?.emailVerified == true,
      savedKeys: ticketAccessKeys(),
      readAccess: ticketAccessRead,
      removeAccess: ticketAccessRemove);

  Future<Map<String, dynamic>> _cachedRequest(
      String path, Map<String, dynamic> body) async {
    final uid = FirebaseAuth.instance.currentUser?.uid;
    final scope = uid == null ? 'guest' : 'account-$uid';
    final Map<String, dynamic> result;
    try {
      result = await _cache.request(path, body, scope, _repository.request);
    } catch (_) {
      if (mounted) setState(() => _data = null);
      rethrow;
    }
    if (FirebaseAuth.instance.currentUser?.uid != uid) {
      await _cache.clear(scope);
      throw const TicketingException(
          401, 'Your account changed. Refresh your tickets.');
    }
    for (final key in completedCheckoutKeys(result, ticketAccessRead)) {
      await ticketAccessRemove(key);
    }
    return result;
  }

  Future<void> _refresh() => _run(_load);
  Future<void> _addToWallet(Map<String, dynamic> ticket) async {
    final platform = await showDialog<String>(
        context: context,
        builder: (context) => Theme(
            data: _walletTheme,
            child: AlertDialog(
              title: const Text('Add to Wallet'),
              content:
                  Column(mainAxisSize: MainAxisSize.min, children: <Widget>[
                const Text(
                    'Keep your admission pass handy on your phone. Your ticket also stays here in the app.'),
                const SizedBox(height: 16),
                OutlinedButton.icon(
                    onPressed: _digitalWallets['apple'] == true
                        ? () => Navigator.pop(context, 'apple')
                        : null,
                    icon: const Icon(Icons.phone_iphone),
                    label: const Text('Add to Apple Wallet')),
                OutlinedButton.icon(
                    onPressed: _digitalWallets['google'] == true
                        ? () => Navigator.pop(context, 'google')
                        : null,
                    icon: const Icon(Icons.account_balance_wallet_outlined),
                    label: const Text('Add to Google Wallet')),
                if (_digitalWallets['apple'] != true &&
                    _digitalWallets['google'] != true)
                  const Padding(
                      padding: EdgeInsets.only(top: 12),
                      child: Text(
                          'Digital wallet passes are coming soon. Show your in-app QR at the door.')),
              ]),
              actions: <Widget>[
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Close'))
              ],
            )));
    if (platform == null || !mounted) return;
    await _run(() async {
      final result =
          await _repository.request('wallet/$platform', <String, dynamic>{
        'ticketId': ticket['id'],
        'accessKey':
            ticketAccessRead('pluto-order-${_orderId ?? ticket['orderId']}'),
        'holderToken': _holderToken ?? ticket['holderToken'],
      });
      // Navigation in the current browser avoids popup blocking after the API call.
      await htmlNavigateTo(result['url'] as String);
    });
  }

  Future<void> _transfer(Map<String, dynamic> ticket) async {
    final TextEditingController recipient = TextEditingController();
    final String? target = await showDialog<String>(
        context: context,
        builder: (BuildContext context) => Theme(
            data: _walletTheme,
            child: AlertDialog(
                title: const Text('Transfer ticket'),
                content:
                    Column(mainAxisSize: MainAxisSize.min, children: <Widget>[
                  const Text(
                      'The recipient must accept before first admission. Once accepted, your previous QR will stop working. Your payment receipt stays with you.'),
                  TextField(
                      controller: recipient,
                      keyboardType: TextInputType.emailAddress,
                      decoration:
                          const InputDecoration(labelText: 'Recipient email')),
                ]),
                actions: <Widget>[
                  TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('Cancel')),
                  FilledButton(
                      onPressed: () => Navigator.pop(context, recipient.text),
                      child: const Text('Send invitation'))
                ])));
    recipient.dispose();
    if (target == null || !mounted) return;
    await _run(() async {
      await _repository.request('transfer', <String, dynamic>{
        'orderId': _orderId ?? ticket['orderId'],
        'accessKey':
            ticketAccessRead('pluto-order-${_orderId ?? ticket['orderId']}'),
        'holderToken': _holderToken ?? ticket['holderToken'],
        'ticketId': ticket['id'],
        'email': target
      });
      setState(() => _notice =
          'Transfer invitation queued. Your ticket remains yours until the recipient accepts.');
    });
  }

  static const Color _muted = Color(0xFFBDB0CB);
  static const Color _accent = Color(0xFFD49CFF);

  ThemeData get _walletTheme => CustomTheme.darkTheme;

  Widget _panel(
          {required List<Widget> children,
          Color border = Colors.white12,
          bool ticketPass = false}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 18),
        child: PlutoSurface(
          orbit: ticketPass,
          borderColor: border,
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.start, children: children),
        ),
      );

  Widget _title(String text) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Text(text,
            style: const TextStyle(
                fontSize: 21, height: 1.25, fontWeight: FontWeight.w700)),
      );
  Widget _body(String text) => Text(text,
      style: const TextStyle(color: _muted, height: 1.6, fontSize: 14));

  Future<void> _startAccount(String route) async {
    final Map<String, dynamic>? data = _data;
    final List<dynamic> orders =
        data?['orders'] as List<dynamic>? ?? <dynamic>[];
    final Map? contact = _orderId != null
        ? data
        : orders.isNotEmpty
            ? orders.first as Map
            : null;
    await ticketAccessWrite(
        'pluto-account-email', contact?['email'] as String? ?? '');
    await ticketAccessWrite(
        'pluto-account-name', contact?['name'] as String? ?? '');
    if (!mounted) return;
    final String returnTo = Uri(
        path: '/tickets',
        queryParameters: <String, String>{
          if (_orderId != null) 'order': _orderId!
        }).toString();
    context.go(Uri(
        path: route,
        queryParameters: <String, String>{'returnTo': returnTo}).toString());
  }

  Future<void> _claim() => _run(() async {
        await FirebaseAuth.instance.currentUser?.reload();
        final User? user = FirebaseAuth.instance.currentUser;
        if (user?.emailVerified != true) {
          throw const TicketingException(403,
              'Your email is not verified yet. Open the verification email, then try again.');
        }
        await user!.getIdToken(true);
        await _repository.request('claim');
        await _load();
        if (mounted)
          setState(() => _notice =
              'Your purchases are linked to your Pluto account. You can find them here on any device.');
      });

  Widget _accountPrompt() {
    final User? user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      return _panel(border: _accent.withValues(alpha: .45), children: <Widget>[
        const Icon(Icons.auto_awesome_outlined, color: _accent, size: 28),
        const SizedBox(height: 14),
        _title('Finish your Pluto account'),
        _body(_data?['method'] == 'rsvp'
            ? 'Keep your tickets and RSVPs together across devices. Your RSVP status and any available pass are shown below.'
            : 'Keep your tickets together across devices, earn Pluto Points and get ready for the next event. Your ticket is ready to use below.'),
        const SizedBox(height: 18),
        Wrap(spacing: 12, runSpacing: 10, children: <Widget>[
          FilledButton.icon(
              onPressed: () => _startAccount('/sign-up'),
              icon: const Icon(Icons.person_add_alt_1),
              label: const Text('Create my account')),
          TextButton(
              onPressed: () => _startAccount('/sign-on'),
              child: const Text('Already a member? Sign in')),
        ]),
      ]);
    }
    if (user.emailVerified) return const SizedBox.shrink();
    return _panel(border: _accent.withValues(alpha: .45), children: <Widget>[
      _title('One more step: verify your email'),
      _body(_data?['method'] == 'rsvp'
          ? 'Verify ${user.email ?? 'your email'} to link this RSVP to your account. Your request status remains available in this browser while you finish.'
          : 'Verify ${user.email ?? 'your email'} to link purchases to your account. Your tickets in this browser remain available while you finish.'),
      const SizedBox(height: 16),
      Wrap(spacing: 12, runSpacing: 10, children: <Widget>[
        FilledButton(
            onPressed: _busy
                ? null
                : () => _run(() async {
                      await requestEmailVerification(user);
                      if (mounted)
                        setState(() => _notice =
                            'Verification email sent. Open the link, then select “I’ve verified my email” here.');
                    }),
            child: const Text('Send verification email')),
        OutlinedButton(
            onPressed: _busy ? null : _claim,
            child: const Text('I’ve verified my email')),
      ]),
    ]);
  }

  Future<void> _addToCalendar(Map<String, dynamic> ticket) async {
    final dynamic links = ticket['calendarLinks'];
    if (links is Map && links['google'] is String && links['apple'] is String) {
      await showCalendarPicker(context,
          google: links['google'] as String,
          apple: links['apple'] as String,
          theme: _walletTheme);
    } else {
      // Older offline ticket snapshots only have the original calendar URL.
      await htmlOpenLink(calendarPickerUrl(ticket['calendarUrl'] as String));
    }
  }

  Widget _ticket(Map<String, dynamic> ticket) =>
      _panel(ticketPass: true, children: <Widget>[
        const Row(children: [
          Icon(Icons.sailing_outlined, size: 16, color: PlutoColors.orange),
          SizedBox(width: 8),
          Text('Your passage',
              style: TextStyle(
                  color: PlutoColors.orange,
                  fontSize: 13,
                  fontWeight: FontWeight.w600)),
        ]),
        const SizedBox(height: 16),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
          const Padding(
              padding: EdgeInsets.only(right: 14, top: 3),
              child: Icon(Icons.confirmation_number_outlined,
                  color: _accent, size: 30)),
          Expanded(
              child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                Text(
                    ticket['eventTitle'] as String? ??
                        _data?['eventTitle'] as String? ??
                        'Pluto event',
                    style: const TextStyle(
                        color: _accent,
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        height: 1.5)),
                const SizedBox(height: 4),
                _title(ticket['name'] as String? ?? 'Ticket'),
                _body(ticket['holderName'] as String? ?? ''),
              ])),
        ]),
        const SizedBox(height: 16),
        Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
                color: _accent.withValues(alpha: .12),
                borderRadius: BorderRadius.circular(30)),
            child: Text(_sentence(ticket['status'] as String? ?? 'valid'),
                semanticsLabel:
                    'Status: ${_sentence(ticket['status'] as String? ?? 'valid')}',
                style: const TextStyle(
                    color: _accent,
                    fontSize: 12,
                    fontWeight: FontWeight.w700))),
        if (ticket['admission'] != null) ...<Widget>[
          const SizedBox(height: 14),
          _body(
              'First admission recorded. Use your wristband for festival re-entry.'),
        ],
        const Padding(
            padding: EdgeInsets.symmetric(vertical: 14),
            child: PlutoTicketDivider()),
        if (ticket['qr'] != null) ...<Widget>[
          ZoomableTicketQr(
              data: ticket['qr'] as String,
              label: 'Admission QR for ${ticket['name']}'),
          const SizedBox(height: 16),
          Center(
              child: Text(
                  ticket['demo'] == true
                      ? 'Sample QR · Not valid for admission · Tap to enlarge'
                      : 'Show this code at the door · Tap to enlarge',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: _muted, fontSize: 13))),
        ] else
          _body(
              'This admission credential is unavailable here. It may have been transferred, refunded or revoked.'),
        if ((ticket['calendarUrl'] as String? ?? '').isNotEmpty) ...<Widget>[
          const SizedBox(height: 16),
          SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                  onPressed: _busy ? null : () => _addToCalendar(ticket),
                  icon: const Icon(Icons.event_outlined, size: 18),
                  label: const Text('Add to Calendar'))),
        ],
        if (_showAddToWallet &&
            ticket['qr'] != null &&
            ticket['admission'] == null) ...<Widget>[
          const SizedBox(height: 16),
          SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                  onPressed: _busy ? null : () => _addToWallet(ticket),
                  icon: const Icon(Icons.account_balance_wallet_outlined,
                      size: 18),
                  label: const Text('Add to Wallet'))),
        ],
        if (ticket['transferable'] == true) ...<Widget>[
          const SizedBox(height: 16),
          SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                  onPressed: _busy ? null : () => _transfer(ticket),
                  icon: const Icon(Icons.send_outlined, size: 18),
                  label: const Text('Transfer ticket'))),
        ],
        if (_orderId == null &&
            _holderToken == null &&
            ticket['venue'] != null) ...<Widget>[
          const SizedBox(height: 18),
          _venue(ticket['venue'] as Map?),
        ],
      ]);

  Widget _venue(Map? venue) => venue == null
      ? const SizedBox.shrink()
      : _panel(children: <Widget>[
          const Icon(Icons.location_on_outlined, color: _accent),
          const SizedBox(height: 12),
          _title('Getting here'),
          if (venue['available'] == false) ...<Widget>[
            _body(
                'The exact venue and directions are being kept private until the location reveal.'),
            const SizedBox(height: 8),
            if (DateTime.tryParse(venue['revealAt'] as String? ?? '')
                case final DateTime revealAt)
              _body(
                  'Reveals ${DateFormat.yMMMEd().add_jm().format(revealAt.toLocal())} (your time).'),
            const SizedBox(height: 8),
            _body(
                'This page will refresh when it is time. You can also use Refresh to check.'),
          ] else ...<Widget>[
            Text(venue['name'] as String? ?? '',
                style: const TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 8),
            SelectableText(venue['address'] as String? ?? '',
                style: const TextStyle(color: _muted, height: 1.6)),
            if ((venue['directions'] as String? ?? '').isNotEmpty) ...<Widget>[
              const SizedBox(height: 8),
              _body(venue['directions'] as String)
            ],
          ],
        ]);

  void _allTickets() {
    _orderId = null;
    _holderToken = null;
    context.replace('/tickets');
    _refresh();
  }

  Widget _orderSummary(Map<String, dynamic> data) => _panel(children: <Widget>[
        _title(data['eventTitle'] as String? ?? 'Your order'),
        _body(data['method'] == 'rsvp'
            ? _orderLabel(data)
            : '${_sentence(data['status'] as String? ?? '')} · Total ${_money(data['total'])}'
                '${(data['refundedAmount'] as num? ?? 0) > 0 ? ' · Refunded ${_money(data['refundedAmount'])}' : ''}'),
        if (data['rsvpStatus'] == 'pending')
          _body(
              'Your RSVP is awaiting organizer approval. This request does not grant admission. Your QR and private venue details will appear here after approval. Refresh to check your status.'),
        if (data['rsvpStatus'] == 'declined')
          _body('Your RSVP was declined. No admission QR has been issued.'),
        if (data['rsvpStatus'] == 'withdrawn')
          _body('Your RSVP was withdrawn. Any previous QR is no longer valid.'),
        if (data['rsvpStatus'] == 'approved')
          _body(
              'Your RSVP is confirmed. This pass is for the named attendee and cannot be transferred. Bring a photo ID.'),
        if ((data['decisionNote'] as String? ?? '').isNotEmpty)
          _body('Organizer note: ${data['decisionNote']}'),
        if (data['eventStatus'] == 'cancelled')
          _body(data['method'] == 'rsvp'
              ? 'This event has been cancelled. Your RSVP no longer grants admission.'
              : 'This event has been cancelled. Contact Pluto about your order and refund approval.'),
        if (data['issuanceWithheld'] == true)
          _body(data['financialBlocked'] == true
              ? 'Payment was received after checkout closed. No tickets were issued. Contact Pluto about this payment.'
              : 'No tickets were issued for this payment. Your refund is shown below.'),
        if ((data['discount'] as num? ?? 0) > 0)
          _body('Discounts: ${_money(data['discount'])}'),
        if ((data['taxAmount'] as num? ?? 0) > 0)
          _body('Applicable tax included: ${_money(data['taxAmount'])}'),
        if ((data['externalRefundAmount'] as num? ?? 0) > 0)
          _body(data['issuanceWithheld'] == true
              ? 'Stripe refund: ${_money(data['externalRefundAmount'])}'
              : 'An additional ${_money(data['externalRefundAmount'])} refund is awaiting ticket review.'),
        const SizedBox(height: 10),
        Wrap(spacing: 12, runSpacing: 8, children: <Widget>[
          if (data['status'] == 'paid' &&
              data['demo'] != true &&
              data['issuanceWithheld'] != true)
            TextButton(
                onPressed: _busy || data['offline'] == true
                    ? null
                    : () => _run(() async {
                          await _repository.request('resend', <String, dynamic>{
                            'orderId': _orderId,
                            'accessKey':
                                ticketAccessRead('pluto-order-$_orderId')
                          });
                          if (mounted)
                            setState(() => _notice =
                                'Confirmation email queued. Your tickets stay in the app.');
                        }),
                child: const Text('Resend confirmation')),
          if (data['demo'] != true &&
              data['method'] == 'rsvp' &&
              <String>['pending', 'approved'].contains(data['rsvpStatus']))
            TextButton(
                onPressed: _busy || data['offline'] == true
                    ? null
                    : () => _run(() async {
                          final bool? withdraw = await showDialog<bool>(
                            context: context,
                            builder: (BuildContext context) => AlertDialog(
                              title: const Text('Withdraw RSVP?'),
                              content: const Text(
                                  'This removes your admission access and frees any unused capacity. Your existing RSVP remains in your history.'),
                              actions: <Widget>[
                                TextButton(
                                    onPressed: () =>
                                        Navigator.pop(context, false),
                                    child: const Text('Keep RSVP')),
                                TextButton(
                                    onPressed: () =>
                                        Navigator.pop(context, true),
                                    child: const Text('Withdraw RSVP')),
                              ],
                            ),
                          );
                          if (withdraw != true) return;
                          await _repository.request('cancel', <String, dynamic>{
                            'orderId': _orderId,
                            'accessKey':
                                ticketAccessRead('pluto-order-$_orderId'),
                          });
                          await _load();
                        }),
                child: const Text('Withdraw RSVP')),
          if ((data['receiptUrl'] as String? ?? '').isNotEmpty)
            TextButton(
                onPressed: () => htmlOpenLink(data['receiptUrl'] as String),
                child: const Text('Payment receipt')),
          if ((data['upgradeUrl'] as String? ?? '').isNotEmpty)
            TextButton(
                onPressed: data['offline'] == true
                    ? null
                    : () => htmlOpenLink(data['upgradeUrl'] as String),
                child: const Text('Browse VIP upgrades')),
          TextButton(
              onPressed: _allTickets, child: const Text('All my tickets')),
        ]),
      ]);

  Widget _recovery() => _panel(children: <Widget>[
        _title('Recover a purchase'),
        _body(
            'Use the email from checkout to receive a secure link back to your tickets.'),
        const SizedBox(height: 16),
        TextField(
            controller: _email,
            keyboardType: TextInputType.emailAddress,
            autofillHints: const <String>[AutofillHints.email],
            decoration: const InputDecoration(labelText: 'Purchase email')),
        const SizedBox(height: 16),
        FilledButton(
            onPressed: _busy
                ? null
                : () => _run(() async {
                      final Map<String, dynamic> response = await _repository
                          .request('recover',
                              <String, dynamic>{'email': _email.text});
                      if (mounted)
                        setState(() => _notice = response['message'] as String);
                    }),
            child: const Text('Email me a secure app link')),
      ]);

  void _showWalletView({bool orders = false, String? eventId}) {
    context.go(Uri(path: '/tickets', queryParameters: <String, String>{
      if (orders) 'view': 'orders',
      if (eventId != null) 'event': eventId,
    }).toString());
  }

  Future<void> _acceptTransfer() => _run(() async {
        _data = await _repository.request(
            'transfer/accept', <String, dynamic>{'token': _transferToken});
        _holderToken = _transferToken;
        await ticketAccessWrite('pluto-holder-$_holderToken', _holderToken!);
        _transferToken = null;
        if (mounted) setState(() {});
      });

  Widget _orderRow(Map<String, dynamic> order) => Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
          color: PlutoColors.surface,
          borderRadius: BorderRadius.circular(16),
          child: ListTile(
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
            leading: const Icon(Icons.receipt_long_outlined, color: _accent),
            title: Text(order['eventTitle'] as String? ?? 'Pluto event'),
            subtitle:
                Text(_orderLabel(order), style: const TextStyle(color: _muted)),
            trailing: const Icon(Icons.chevron_right, color: _accent),
            onTap: () => context
                .go(Uri(path: '/tickets', queryParameters: <String, String>{
              'view': 'orders',
              'order': order['orderId'] as String,
            }).toString()),
          )));

  @override
  Widget build(BuildContext context) {
    final data = _data;
    final orders = data?['orders'] as List<dynamic>? ?? <dynamic>[];
    final tickets = _holderToken != null && data != null
        ? <dynamic>[data]
        : data?['tickets'] as List<dynamic>? ?? <dynamic>[];
    final wallet =
        _orderId == null && _holderToken == null && _transferToken == null;
    final showOrders = widget.uri.queryParameters['view'] == 'orders';
    // Live plans sit with tickets; ended plans (paid off, cancelled,
    // refunded) move to Orders, where they stay for 30 days.
    const List<String> livePlanStatuses = <String>['active', 'past-due', 'paying-off'];
    final plans = wallet
        ? (data?['plans'] as List? ?? <dynamic>[])
            .map((dynamic p) => Map<String, dynamic>.from(p as Map))
            .where((Map<String, dynamic> p) =>
                livePlanStatuses.contains(p['status']) != showOrders)
            .toList()
        : <Map<String, dynamic>>[];
    final Map<String, dynamic>? credit = wallet &&
            ((data?['credit'] as Map?)?['available'] as num? ?? 0) > 0
        ? Map<String, dynamic>.from(data!['credit'] as Map)
        : null;
    final hasTickets = tickets.isNotEmpty ||
        (_orderId != null &&
            (data?['status'] == 'paid' || data?['method'] == 'rsvp'));
    final header = <Widget>[
      const SizedBox(height: 12),
      Row(children: <Widget>[
        Expanded(
            child: Text(showOrders ? 'Orders' : 'My tickets',
                style: const TextStyle(
                    fontSize: 28, fontWeight: FontWeight.w700, height: 1.15))),
        IconButton(
            onPressed: _busy ? null : _refresh,
            tooltip: 'Refresh tickets',
            icon: const Icon(Icons.refresh)),
      ]),
      const SizedBox(height: 10),
      _body(showOrders
          ? 'Your purchases, receipts and RSVP requests.'
          : 'Your admission tickets and RSVPs stay here in the Pluto app.'),
      const SizedBox(height: 18),
      SizedBox(
          width: double.infinity,
          child: SegmentedButton<bool>(
            segments: const [
              ButtonSegment(
                  value: false,
                  icon: Icon(Icons.confirmation_number_outlined),
                  label: Text('Tickets')),
              ButtonSegment(
                  value: true,
                  icon: Icon(Icons.receipt_long_outlined),
                  label: Text('Orders')),
            ],
            selected: {showOrders},
            showSelectedIcon: false,
            onSelectionChanged: (selection) =>
                _showWalletView(orders: selection.single),
          )),
      Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
              onPressed: () => htmlNavigateTo('/events'),
              icon: const Icon(Icons.explore_outlined),
              label: const Text('Explore events'))),
      const SizedBox(height: 24),
      if (_busy)
        const Padding(
            padding: EdgeInsets.only(bottom: 18),
            child: LinearProgressIndicator()),
      if (_error != null)
        _panel(border: const Color(0xFFFFB4AB), children: <Widget>[
          Text(_error!,
              style: const TextStyle(color: Color(0xFFFFB4AB), height: 1.6)),
        ]),
      if (_notice != null)
        _panel(children: <Widget>[
          Text(_notice!, style: const TextStyle(color: _accent, height: 1.6))
        ]),
      if (data?['offline'] == true)
        _panel(children: <Widget>[
          _title('Saved tickets · Offline'),
          _body(
              'Last synced ${DateFormat.yMMMd().add_jm().format(DateTime.fromMillisecondsSinceEpoch(data!['savedAt'] as int))}. Admission status and venue details may have changed. Reconnect to refresh before arrival.'),
        ]),
      for (final warning in data?['warnings'] as List? ?? <dynamic>[])
        _panel(children: <Widget>[_body(warning as String)]),
      if (hasTickets) _accountPrompt(),
      if (_transferToken != null)
        _panel(children: <Widget>[
          _title('A ticket is waiting for you'),
          _body(
              'Accepting moves its admission credential to you and invalidates the previous QR.'),
          const SizedBox(height: 16),
          FilledButton(
              onPressed: _busy ? null : _acceptTransfer,
              child: const Text('Accept ticket')),
        ]),
      if (_orderId != null && data != null) ...<Widget>[
        if (showOrders)
          _orderSummary(data)
        else ...<Widget>[
          _title(data['eventTitle'] as String? ?? 'Your tickets'),
          if (data['method'] == 'rsvp') _body(_orderLabel(data)),
          if ((data['upgradeUrl'] as String? ?? '').isNotEmpty)
            TextButton(
                onPressed: data['offline'] == true
                    ? null
                    : () => htmlOpenLink(data['upgradeUrl'] as String),
                child: const Text('Browse VIP upgrades')),
          if (tickets.isEmpty)
            _body(data['rsvpStatus'] == 'pending'
                ? 'Your RSVP is awaiting organizer approval. Admission tickets appear after approval.'
                : 'No admission tickets are available for this order. Open Orders for its current status.'),
        ],
      ],
      if (credit != null)
        TicketCreditCard(
            credit: credit, onBrowse: () => htmlNavigateTo('/events')),
      for (final plan in plans)
        PaymentPlanCard(
            plan: plan,
            busy: _busy || data?['offline'] == true,
            onAction: _planAction,
            onCancel: _cancelPlan),
      if (wallet && showOrders && orders.isEmpty && plans.isEmpty && !_busy)
        _panel(children: <Widget>[_title('No orders yet')]),
      if (wallet &&
          !showOrders &&
          tickets.isEmpty &&
          orders.isEmpty &&
          plans.isEmpty &&
          !_busy)
        _panel(children: <Widget>[
          const Icon(Icons.confirmation_number_outlined,
              color: _accent, size: 38),
          const SizedBox(height: 16),
          _title('Something to look forward to.'),
          _body(
              'No tickets are linked here yet. Explore the next event, open your secure confirmation link or recover a purchase below.'),
          if (FirebaseAuth.instance.currentUser == null)
            TextButton(
                onPressed: () => _startAccount('/sign-on'),
                child: const Text('Sign in to see linked tickets')),
        ]),
    ];
    final footer = <Widget>[
      if (_orderId != null && !showOrders && data?['venue'] != null)
        _venue(data!['venue'] as Map?),
      if (_holderToken != null)
        TextButton(onPressed: _allTickets, child: const Text('All my tickets')),
      if (wallet && data?['demo'] != true) _recovery(),
      if (data?['demo'] != true &&
          FirebaseAuth.instance.currentUser?.emailVerified == true)
        Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: TextButton.icon(
                onPressed: _busy || data?['offline'] == true ? null : _claim,
                icon: const Icon(Icons.sync),
                label: const Text('Link purchases with my verified email'))),
      const Padding(
          padding: EdgeInsets.symmetric(vertical: 12),
          child: Text('Music brings us together.',
              style:
                  TextStyle(color: _muted, fontSize: 13))),
    ];
    return Theme(
        data: _walletTheme,
        child: Material(
            color: Colors.transparent,
            child: SafeArea(
                top: false,
                // The shell's floating nav reports its height as bottom
                // padding; the wallet pads its own scroll view instead.
                bottom: false,
                child: TicketWalletBrowser(
                  header: header,
                  footer: footer,
                  tickets: tickets,
                  orders: orders,
                  wallet: wallet,
                  showOrders: showOrders,
                  eventId: widget.uri.queryParameters['event'],
                  ticketBuilder: _ticket,
                  orderBuilder: _orderRow,
                  onEvent: (id) => _showWalletView(eventId: id),
                ))));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _locationRevealTimer?.cancel();
    _authSubscription?.cancel();
    _repository.dispose();
    _email.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!kIsWeb && state == AppLifecycleState.resumed && !_busy) _refresh();
  }
}
