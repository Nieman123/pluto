import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'src/apple_auth.dart';
import 'src/auth_keyboard.dart';
import 'src/background/pluto_background.dart';
import 'src/email_verification.dart';
import 'src/google_auth.dart';
import 'src/nav_bar/nav_bar.dart';
import 'src/password_auth.dart';
import 'src/scanner/scanner_pin_entry.dart';
import 'src/sign_in_form.dart';
import 'src/sign_in_return.dart';
import 'src/theme/pluto_ui.dart';
import 'src/ticket_access_store.dart';
import 'src/ticket_account_flow.dart';

class _AdminOnly extends StatelessWidget {
  const _AdminOnly({
    required this.builder,
  });

  final WidgetBuilder builder;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<User?>(
      stream: FirebaseAuth.instance.authStateChanges(),
      builder: (BuildContext context, AsyncSnapshot<User?> authSnapshot) {
        final User? user = authSnapshot.data;
        if (user == null) {
          return const SizedBox.shrink();
        }

        return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
          stream: FirebaseFirestore.instance
              .collection('adminUsers')
              .doc(user.uid)
              .snapshots(),
          builder: (BuildContext context,
              AsyncSnapshot<DocumentSnapshot<Map<String, dynamic>>>
                  adminSnapshot) {
            final bool isAdmin = adminSnapshot.data?.exists ?? false;
            if (!isAdmin) {
              return const SizedBox.shrink();
            }

            return builder(context);
          },
        );
      },
    );
  }
}

class SignOnPage extends StatefulWidget {
  const SignOnPage({Key? key, this.returnTo}) : super(key: key);
  final String? returnTo;

  @override
  State<SignOnPage> createState() => _SignOnPageState();
}

class _SignOnPageState extends State<SignOnPage> {
  late final String _savedEmail =
      ticketAccountReturn(widget.returnTo) == null
          ? ''
          : ticketAccessRead('pluto-account-email') ?? '';

  /// Keeps the form up until we leave, instead of flashing the account panel.
  bool _signingIn = false;
  bool _signingOut = false;

  Future<void> _signInWith(Future<void> Function() signIn) async {
    _signingIn = true;
    try {
      await signIn();
    } catch (_) {
      _signingIn = false;
      rethrow;
    }
    dismissAuthKeyboard();
    if (!mounted) return;
    ticketAccessRemove('pluto-account-email');
    ticketAccessRemove('pluto-account-name');
    goAfterSignIn(context, widget.returnTo);
  }

  void _createAccount(String email) {
    final String? returnTo = ticketAccountReturn(widget.returnTo);
    context.go(
        Uri(path: '/sign-up', queryParameters: <String, String>{
          if (returnTo != null) 'returnTo': returnTo,
        }).toString(),
        extra: email);
  }

  Future<void> _signOut() async {
    if (_signingOut) return;
    setState(() => _signingOut = true);
    try {
      await signOutOfPluto();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Sign-out didn’t finish. Please try again.')));
      }
    } finally {
      if (mounted) setState(() => _signingOut = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: const NavBar(isDarkModeBtnVisible: true),
      body: Stack(
        children: <Widget>[
          const PlutoBackground(),
          SafeArea(
            top: false,
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 20, 20, 28),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 430),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      const _OrbitLogo(),
                      const SizedBox(height: 16),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.fromLTRB(22, 26, 22, 14),
                        decoration: BoxDecoration(
                          color: PlutoColors.surface,
                          borderRadius: BorderRadius.circular(26),
                          border: Border.all(color: const Color(0x33D4B2FF)),
                        ),
                        child: StreamBuilder<User?>(
                          stream: FirebaseAuth.instance.userChanges(),
                          initialData: FirebaseAuth.instance.currentUser,
                          builder: (BuildContext context,
                              AsyncSnapshot<User?> snapshot) {
                            final User? user = snapshot.data;
                            if (user != null && !_signingIn) {
                              return _signedIn(user);
                            }
                            return SignInForm(
                              initialEmail: _savedEmail,
                              onSignIn: (String email, String password) =>
                                  _signInWith(() =>
                                      signInWithPassword(email, password)),
                              onGoogle: () =>
                                  _signInWith(signInToPlutoWithGoogle),
                              onApple: () =>
                                  _signInWith(signInToPlutoWithApple),
                              onResetPassword: requestPasswordReset,
                              onCreateAccount: _createAccount,
                            );
                          },
                        ),
                      ),
                      if (nativeTicketScanningSupported) ...<Widget>[
                        const SizedBox(height: 10),
                        const ScannerPinEntry(),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _signedIn(User user) => Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          const Icon(
            Icons.verified_user_rounded,
            size: 42,
            color: PlutoColors.lilac,
          ),
          const SizedBox(height: 10),
          const Text(
            'You’re signed in',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 12),
          Text(
            user.email ?? 'No email on this account',
            textAlign: TextAlign.center,
            style: const TextStyle(color: PlutoColors.muted),
          ),
          Text(
            'Account ID: ${user.uid}',
            textAlign: TextAlign.center,
            style: const TextStyle(color: PlutoColors.muted),
          ),
          EmailVerificationPanel(key: ValueKey(user.uid), user: user),
          const SizedBox(height: 16),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 12,
            runSpacing: 12,
            children: <Widget>[
              ElevatedButton(
                onPressed: _signingOut ? null : _signOut,
                child: const Text('Sign out'),
              ),
              _AdminOnly(
                builder: (BuildContext context) {
                  return ElevatedButton(
                    onPressed: () => context.go('/admin'),
                    child: const Text('Open admin'),
                  );
                },
              ),
              ElevatedButton(
                onPressed: () => context.go('/scan-qr'),
                child: const Text('Open scanner'),
              ),
              ElevatedButton(
                onPressed: () => context.go('/shop'),
                child: const Text('Open rewards shop'),
              ),
            ],
          ),
          const SizedBox(height: 12),
        ],
      );
}

/// Pluto's mark inside two quiet orbits, matching the app's other artwork.
class _OrbitLogo extends StatelessWidget {
  const _OrbitLogo();

  @override
  Widget build(BuildContext context) => SizedBox(
        width: 240,
        height: 112,
        child: CustomPaint(
          painter: const _OrbitLogoPainter(),
          child: Center(
            child: Image.asset(
              'assets/experience/pluto-logo-small.webp',
              width: 92,
              height: 92,
              fit: BoxFit.contain,
              excludeFromSemantics: true,
            ),
          ),
        ),
      );
}

class _OrbitLogoPainter extends CustomPainter {
  const _OrbitLogoPainter();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.translate(size.width / 2, size.height / 2);
    canvas.rotate(-.22);
    final Paint paint = Paint()
      ..style = PaintingStyle.stroke
      ..color = PlutoColors.lilac.withValues(alpha: .24);
    canvas.drawOval(
        Rect.fromCenter(center: Offset.zero, width: 168, height: 74), paint);
    canvas.drawOval(
        Rect.fromCenter(center: Offset.zero, width: 226, height: 104),
        paint..color = PlutoColors.lilac.withValues(alpha: .13));
    paint
      ..style = PaintingStyle.fill
      ..color = PlutoColors.orange;
    canvas.drawCircle(const Offset(84, 0), 4, paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_OrbitLogoPainter oldDelegate) => false;
}
