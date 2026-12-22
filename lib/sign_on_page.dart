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
import 'src/scanner/scanner_pin_entry.dart';
import 'src/sign_in_return.dart';
import 'src/theme/pluto_ui.dart';
import 'src/ticket_access_store.dart';
import 'src/ticket_account_flow.dart';

enum _CredentialAction {
  signIn,
  createAccount,
}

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
  final TextEditingController _emailController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  final FocusNode _emailFocusNode = FocusNode();
  final FocusNode _passwordFocusNode = FocusNode();

  bool _isBusy = false;
  bool _showPasswordStep = false;
  _CredentialAction _credentialAction = _CredentialAction.signIn;
  String _statusMessage = '';

  @override
  void initState() {
    super.initState();
    if (ticketAccountReturn(widget.returnTo) != null) {
      _emailController.text = ticketAccessRead('pluto-account-email') ?? '';
    }
  }

  @override
  void dispose() {
    _emailController.dispose();
    _passwordController.dispose();
    _emailFocusNode.dispose();
    _passwordFocusNode.dispose();
    super.dispose();
  }

  void _openPasswordStep(_CredentialAction action) {
    final String email = _emailController.text.trim();
    if (email.isEmpty) {
      setState(() {
        _statusMessage = 'Enter your email to continue.';
      });
      _emailFocusNode.requestFocus();
      return;
    }

    setState(() {
      _showPasswordStep = true;
      _credentialAction = action;
      _statusMessage = '';
    });

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _passwordFocusNode.requestFocus();
      }
    });
  }

  void _backToEmailStep() {
    setState(() {
      _showPasswordStep = false;
      _passwordController.clear();
      _statusMessage = '';
    });
    _emailFocusNode.requestFocus();
  }

  Future<void> _submitPasswordStep() async {
    if (_credentialAction == _CredentialAction.createAccount) {
      await _createAccount();
      return;
    }
    await _signInWithEmail();
  }

  Future<void> _runAuthAction(Future<void> Function() action,
      {bool verifyCreatedAccount = false}) async {
    if (_isBusy) {
      return;
    }

    dismissAuthKeyboard();
    setState(() {
      _isBusy = true;
      _statusMessage = '';
    });

    try {
      await action();
      dismissAuthKeyboard();
      final User? user = FirebaseAuth.instance.currentUser;
      final String successMessage = verifyCreatedAccount && user != null
          ? await requestSignupVerification(user)
          : 'Success.';
      if (!mounted) {
        return;
      }
      if (FirebaseAuth.instance.currentUser != null) {
        if (verifyCreatedAccount) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
              content: Text(successMessage),
              duration: const Duration(seconds: 10)));
        }
        ticketAccessRemove('pluto-account-email');
        ticketAccessRemove('pluto-account-name');
        goAfterSignIn(context, widget.returnTo);
        return;
      }
      setState(() {
        _statusMessage = successMessage;
      });
    } on FirebaseAuthException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _statusMessage = error.message ?? 'Authentication error: ${error.code}';
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _statusMessage = error.toString();
      });
    } finally {
      if (mounted) {
        setState(() {
          _isBusy = false;
        });
      }
    }
  }

  Future<void> _signInWithEmail() async {
    await _runAuthAction(() async {
      final String email = _emailController.text.trim();
      final String password = _passwordController.text.trim();
      if (email.isEmpty || password.isEmpty) {
        throw FirebaseAuthException(
          code: 'missing-credentials',
          message: 'Email and password are required.',
        );
      }

      await FirebaseAuth.instance.signInWithEmailAndPassword(
        email: email,
        password: password,
      );
    });
  }

  Future<void> _createAccount() async {
    await _runAuthAction(() async {
      final String email = _emailController.text.trim();
      final String password = _passwordController.text.trim();
      if (email.isEmpty || password.isEmpty) {
        throw FirebaseAuthException(
          code: 'missing-credentials',
          message: 'Email and password are required.',
        );
      }

      await FirebaseAuth.instance.createUserWithEmailAndPassword(
        email: email,
        password: password,
      );
    }, verifyCreatedAccount: true);
  }

  Future<void> _signInWithGoogle() async {
    await _runAuthAction(() async {
      await signInToPlutoWithGoogle();
    });
  }

  Future<void> _signInWithApple() async {
    await _runAuthAction(() async {
      await signInToPlutoWithApple();
    });
  }

  Future<void> _signOut() async {
    await _runAuthAction(() async {
      await signOutOfPluto();
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: const NavBar(isDarkModeBtnVisible: true),
      body: Stack(
        children: <Widget>[
          const PlutoBackground(),
          Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    SizedBox(
                      width: 96,
                      height: 96,
                      child: Image.asset(
                        'assets/experience/pluto-logo-small.webp',
                        fit: BoxFit.contain,
                      ),
                    ),
                    const SizedBox(height: 14),
                    Card(
                      color: PlutoColors.surface,
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(26),
                        side: const BorderSide(color: Color(0x33D4B2FF)),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: StreamBuilder<User?>(
                          stream: FirebaseAuth.instance.userChanges(),
                          builder: (BuildContext context,
                              AsyncSnapshot<User?> snapshot) {
                            final User? user = snapshot.data;

                            if (user != null) {
                              return Column(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  const Icon(
                                    Icons.verified_user_rounded,
                                    size: 42,
                                    color: Colors.white,
                                  ),
                                  const SizedBox(height: 10),
                                  const Text(
                                    'You’re signed in',
                                    textAlign: TextAlign.center,
                                    style: TextStyle(
                                      fontSize: 24,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.white,
                                    ),
                                  ),
                                  const SizedBox(height: 12),
                                  Text(
                                    user.email ?? 'No email on this account',
                                    textAlign: TextAlign.center,
                                    style:
                                        const TextStyle(color: Colors.white70),
                                  ),
                                  Text(
                                    'Account ID: ${user.uid}',
                                    textAlign: TextAlign.center,
                                    style:
                                        const TextStyle(color: Colors.white70),
                                  ),
                                  EmailVerificationPanel(
                                      key: ValueKey(user.uid), user: user),
                                  const SizedBox(height: 16),
                                  Wrap(
                                    alignment: WrapAlignment.center,
                                    spacing: 12,
                                    runSpacing: 12,
                                    children: <Widget>[
                                      ElevatedButton(
                                        onPressed: _isBusy ? null : _signOut,
                                        child: const Text('Sign out'),
                                      ),
                                      _AdminOnly(
                                        builder: (BuildContext context) {
                                          return ElevatedButton(
                                            onPressed: () =>
                                                context.go('/admin'),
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
                                ],
                              );
                            }

                            final bool createAccountFlow = _credentialAction ==
                                _CredentialAction.createAccount;

                            return Column(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Text(
                                  _showPasswordStep
                                      ? createAccountFlow
                                          ? 'Create your account'
                                          : 'Enter your password'
                                      : 'Sign in',
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                    fontSize: 24,
                                    fontWeight: FontWeight.bold,
                                    color: Colors.white,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  _showPasswordStep
                                      ? _emailController.text.trim()
                                      : 'Your tickets, points and festivals in one place.',
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(color: Colors.white70),
                                ),
                                const SizedBox(height: 16),
                                if (!_showPasswordStep) ...<Widget>[
                                  TextField(
                                    controller: _emailController,
                                    focusNode: _emailFocusNode,
                                    autofocus: true,
                                    keyboardType: TextInputType.emailAddress,
                                    textInputAction: TextInputAction.next,
                                    onSubmitted: (_) => _openPasswordStep(
                                        _CredentialAction.signIn),
                                    decoration: const InputDecoration(
                                      labelText: 'Email',
                                      hintText: 'you@example.com',
                                    ),
                                  ),
                                  const SizedBox(height: 12),
                                  SizedBox(
                                    width: double.infinity,
                                    child: FilledButton(
                                      onPressed: _isBusy
                                          ? null
                                          : () => _openPasswordStep(
                                              _CredentialAction.signIn),
                                      child: const Text('Continue'),
                                    ),
                                  ),
                                  const SizedBox(height: 16),
                                  const Row(
                                    children: <Widget>[
                                      Expanded(
                                        child: Divider(
                                          color: Colors.white24,
                                          thickness: 1,
                                        ),
                                      ),
                                      Padding(
                                        padding: EdgeInsets.symmetric(
                                            horizontal: 10),
                                        child: Text(
                                          'or',
                                          style: TextStyle(
                                            color: Colors.white70,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                      Expanded(
                                        child: Divider(
                                          color: Colors.white24,
                                          thickness: 1,
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 16),
                                  GoogleSignInButton(
                                    label: 'Continue with Google',
                                    onPressed:
                                        _isBusy ? null : _signInWithGoogle,
                                  ),
                                  if (offersAppleSignIn) ...[
                                    const SizedBox(height: 12),
                                    AppleSignInButton(
                                        onPressed:
                                            _isBusy ? null : _signInWithApple),
                                  ],
                                  const SizedBox(height: 20),
                                  const Text(
                                    'New to Pluto?',
                                    style: TextStyle(color: PlutoColors.muted),
                                  ),
                                  const SizedBox(height: 8),
                                  SizedBox(
                                    width: double.infinity,
                                    child: OutlinedButton(
                                      onPressed: _isBusy
                                          ? null
                                          : () => _openPasswordStep(
                                              _CredentialAction.createAccount),
                                      child: const Text('Create account'),
                                    ),
                                  ),
                                ] else ...<Widget>[
                                  SizedBox(
                                    width: double.infinity,
                                    child: TextField(
                                      controller: _passwordController,
                                      focusNode: _passwordFocusNode,
                                      obscureText: true,
                                      textInputAction: TextInputAction.done,
                                      onSubmitted: (_) => _submitPasswordStep(),
                                      decoration: const InputDecoration(
                                          labelText: 'Password'),
                                    ),
                                  ),
                                  const SizedBox(height: 14),
                                  SizedBox(
                                    width: double.infinity,
                                    child: ElevatedButton(
                                      onPressed:
                                          _isBusy ? null : _submitPasswordStep,
                                      child: Text(
                                        createAccountFlow
                                            ? 'Create Account'
                                            : 'Sign In',
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  Wrap(
                                    alignment: WrapAlignment.center,
                                    spacing: 4,
                                    children: <Widget>[
                                      TextButton(
                                        onPressed:
                                            _isBusy ? null : _backToEmailStep,
                                        style: TextButton.styleFrom(
                                          foregroundColor: Colors.white70,
                                        ),
                                        child: const Text('Back'),
                                      ),
                                      if (createAccountFlow)
                                        TextButton(
                                          onPressed: _isBusy
                                              ? null
                                              : () {
                                                  setState(() {
                                                    _credentialAction =
                                                        _CredentialAction
                                                            .signIn;
                                                  });
                                                },
                                          style: TextButton.styleFrom(
                                            foregroundColor: Colors.white70,
                                          ),
                                          child:
                                              const Text('Use sign in instead'),
                                        ),
                                    ],
                                  ),
                                ],
                                if (nativeTicketScanningSupported) ...[
                                  const SizedBox(height: 20),
                                  const ScannerPinEntry(),
                                ],
                              ],
                            );
                          },
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          if (_isBusy)
            Container(
              color: Colors.black45,
              child: const Center(child: CircularProgressIndicator()),
            ),
          if (_statusMessage.isNotEmpty)
            Align(
              alignment: Alignment.bottomCenter,
              child: Container(
                margin: const EdgeInsets.all(24),
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: const Color(0xFF3A2850),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Text(
                  _statusMessage,
                  style: const TextStyle(color: Colors.white),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
