import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'apple_auth.dart';
import 'auth_keyboard.dart';
import 'auth_messages.dart';
import 'auth_notice.dart';
import 'google_auth.dart';
import 'theme/pluto_ui.dart';

enum _SignInView { signIn, reset, resetSent }

/// Email, Google and Apple sign-in, plus the password reset steps. The page
/// supplies the account calls and decides where a signed-in person goes next.
class SignInForm extends StatefulWidget {
  const SignInForm({
    super.key,
    required this.onSignIn,
    required this.onGoogle,
    required this.onApple,
    required this.onResetPassword,
    required this.onCreateAccount,
    this.initialEmail = '',
  });

  final Future<void> Function(String email, String password) onSignIn;
  final Future<void> Function() onGoogle;
  final Future<void> Function() onApple;
  final Future<void> Function(String email) onResetPassword;
  final ValueChanged<String> onCreateAccount;
  final String initialEmail;

  @override
  State<SignInForm> createState() => _SignInFormState();
}

class _SignInFormState extends State<SignInForm> {
  late final TextEditingController _email =
      TextEditingController(text: widget.initialEmail);
  final TextEditingController _password = TextEditingController();
  final FocusNode _emailFocus = FocusNode();
  final FocusNode _passwordFocus = FocusNode();

  _SignInView _view = _SignInView.signIn;
  bool _busy = false;
  bool _hidePassword = true;
  bool _rejected = false;
  String? _emailError;
  String? _passwordError;
  AuthNotice? _notice;

  String get _typedEmail => _email.text.trim();

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _emailFocus.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  void _clearFeedback() {
    _rejected = false;
    _emailError = null;
    _passwordError = null;
    _notice = null;
  }

  void _edited(String _) {
    if (!_rejected &&
        _emailError == null &&
        _passwordError == null &&
        _notice == null) {
      return;
    }
    setState(_clearFeedback);
  }

  void _show(_SignInView view) => setState(() {
        _clearFeedback();
        _view = view;
      });

  Future<void> _run(Future<void> Function() action,
      {required String fallback}) async {
    if (_busy) return;
    dismissAuthKeyboard();
    setState(() {
      _clearFeedback();
      _busy = true;
    });
    try {
      await action();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _rejected = _view == _SignInView.signIn && isRejectedSignIn(error);
        _notice = _rejected
            ? AuthNotice(
                title: rejectedSignInTitle, message: rejectedSignInMessage)
            : AuthNotice(
                message: authErrorMessage(error, fallback: fallback),
                isError: !isCancelledSignIn(error));
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _signIn() async {
    final String email = _typedEmail, password = _password.text;
    if (email.isEmpty || password.isEmpty) {
      setState(() {
        _clearFeedback();
        if (email.isEmpty) _emailError = 'Enter your email.';
        if (password.isEmpty) _passwordError = 'Enter your password.';
      });
      (email.isEmpty ? _emailFocus : _passwordFocus).requestFocus();
      return;
    }
    await _run(() async {
      await widget.onSignIn(email, password);
      // Lets the phone or browser offer to save a password that worked.
      TextInput.finishAutofillContext();
    }, fallback: 'Sign-in didn’t go through. Please try again.');
  }

  Future<void> _provider(Future<void> Function() signIn, String name) => _run(
        () async {
          try {
            await signIn();
          } catch (error) {
            // A provider never rejects a typed password, so don't blame one.
            if (isRejectedSignIn(error)) {
              throw StateError('$name rejected the sign-in.');
            }
            rethrow;
          }
        },
        fallback: '$name sign-in didn’t go through. Please try again.',
      );

  Future<void> _sendReset() async {
    if (_typedEmail.isEmpty) {
      setState(() {
        _clearFeedback();
        _emailError = 'Enter your email.';
      });
      _emailFocus.requestFocus();
      return;
    }
    final bool resend = _view == _SignInView.resetSent;
    await _run(() async {
      await widget.onResetPassword(_typedEmail);
      if (!mounted) return;
      setState(() {
        _view = _SignInView.resetSent;
        if (resend) {
          _notice = const AuthNotice(
              message: 'Sent again. Use the newest email, older links stop working.',
              isError: false);
        }
      });
    }, fallback: 'The reset email didn’t send. Please try again.');
  }

  @override
  Widget build(BuildContext context) {
    final Widget view = switch (_view) {
      _SignInView.signIn => _signInView(),
      _SignInView.reset => _resetView(),
      _SignInView.resetSent => _resetSentView(),
    };
    return PopScope<Object?>(
      // Back leaves the reset steps before it leaves the app.
      canPop: _view == _SignInView.signIn,
      onPopInvokedWithResult: (bool didPop, _) {
        if (!didPop && !_busy) _show(_SignInView.signIn);
      },
      child: PlutoEntrance(
        key: ValueKey<_SignInView>(_view),
        offset: 10,
        child: view,
      ),
    );
  }

  Widget _signInView() => _column(<Widget>[
        const _FormHeading(
            title: 'Welcome back',
            body: 'Your tickets, points and festivals in one place.'),
        AutofillGroup(
          child: _column(<Widget>[
            _emailField(
                action: TextInputAction.next,
                onSubmitted: (_) => _passwordFocus.requestFocus()),
            const SizedBox(height: 12),
            _passwordField(),
          ]),
        ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton(
            onPressed: _busy ? null : () => _show(_SignInView.reset),
            child: const Text('Forgot password?'),
          ),
        ),
        ..._noticeBlock(gapAbove: 2),
        const SizedBox(height: 4),
        _submit('Sign in', _signIn),
        const SizedBox(height: 18),
        const _OrDivider(),
        const SizedBox(height: 18),
        GoogleSignInButton(
          label: 'Continue with Google',
          onPressed: _busy ? null : () => _provider(widget.onGoogle, 'Google'),
        ),
        if (offersAppleSignIn) ...<Widget>[
          const SizedBox(height: 12),
          AppleSignInButton(
              onPressed:
                  _busy ? null : () => _provider(widget.onApple, 'Apple')),
        ],
        const SizedBox(height: 14),
        Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            const Text('New to Pluto?',
                style: TextStyle(color: PlutoColors.muted)),
            TextButton(
              onPressed:
                  _busy ? null : () => widget.onCreateAccount(_typedEmail),
              child: const Text('Create account'),
            ),
          ],
        ),
      ]);

  Widget _resetView() => _column(<Widget>[
        const _FormHeading(
            title: 'Reset your password',
            body:
                'Enter your account email and we’ll send you a link to choose a new one.'),
        _emailField(
            action: TextInputAction.send, onSubmitted: (_) => _sendReset()),
        ..._noticeBlock(gapAbove: 14),
        const SizedBox(height: 16),
        _submit('Send reset link', _sendReset),
        const SizedBox(height: 6),
        _backToSignIn(),
      ]);

  Widget _resetSentView() => _column(<Widget>[
        const Icon(Icons.mark_email_read_outlined,
            color: PlutoColors.mint, size: 46),
        const SizedBox(height: 14),
        _FormHeading(
            title: 'Check your email',
            body: 'If $_typedEmail has a Pluto account, a reset link is on its '
                'way. Give it a few minutes and look in spam too.'),
        ..._noticeBlock(gapBelow: 14),
        SizedBox(
          width: double.infinity,
          child: FilledButton(
            onPressed: _busy ? null : () => _show(_SignInView.signIn),
            child: const Text('Back to sign in'),
          ),
        ),
        const SizedBox(height: 6),
        TextButton(
          onPressed: _busy ? null : _sendReset,
          child: Text(_busy ? 'Sending…' : 'Send it again'),
        ),
      ]);

  Widget _column(List<Widget> children) =>
      Column(mainAxisSize: MainAxisSize.min, children: children);

  Widget _backToSignIn() => TextButton(
        onPressed: _busy ? null : () => _show(_SignInView.signIn),
        style: TextButton.styleFrom(foregroundColor: PlutoColors.muted),
        child: const Text('Back to sign in'),
      );

  List<Widget> _noticeBlock({double gapAbove = 0, double gapBelow = 10}) =>
      <Widget>[
        if (_notice != null) ...<Widget>[
          SizedBox(height: gapAbove),
          _notice!,
          SizedBox(height: gapBelow),
        ],
      ];

  Widget _emailField({
    required TextInputAction action,
    required ValueChanged<String> onSubmitted,
  }) =>
      TextField(
        controller: _email,
        focusNode: _emailFocus,
        enabled: !_busy,
        keyboardType: TextInputType.emailAddress,
        textInputAction: action,
        autocorrect: false,
        enableSuggestions: false,
        autofillHints: const <String>[
          AutofillHints.username,
          AutofillHints.email,
        ],
        onChanged: _edited,
        onSubmitted: onSubmitted,
        decoration: _decoration(
            label: 'Email', icon: Icons.alternate_email, error: _emailError),
      );

  Widget _passwordField() => TextField(
        controller: _password,
        focusNode: _passwordFocus,
        enabled: !_busy,
        obscureText: _hidePassword,
        textInputAction: TextInputAction.done,
        autocorrect: false,
        enableSuggestions: false,
        autofillHints: const <String>[AutofillHints.password],
        onChanged: _edited,
        onSubmitted: (_) => _signIn(),
        decoration: _decoration(
          label: 'Password',
          icon: Icons.lock_outline,
          error: _passwordError,
          suffix: Padding(
            padding: const EdgeInsets.only(right: 4),
            child: IconButton(
              onPressed: () => setState(() => _hidePassword = !_hidePassword),
              tooltip: _hidePassword ? 'Show password' : 'Hide password',
              icon: Icon(
                  _hidePassword
                      ? Icons.visibility_outlined
                      : Icons.visibility_off_outlined,
                  size: 21,
                  color: PlutoColors.muted),
            ),
          ),
        ),
      );

  InputDecoration _decoration({
    required String label,
    required IconData icon,
    String? error,
    Widget? suffix,
  }) {
    final OutlineInputBorder red = OutlineInputBorder(
        borderRadius: BorderRadius.circular(16),
        borderSide: const BorderSide(color: authErrorColor, width: 1.6));
    return InputDecoration(
      labelText: label,
      errorText: error,
      errorStyle: const TextStyle(color: Color(0xFFFF9C98)),
      errorBorder: red,
      focusedErrorBorder: red,
      // Both fields turn red together: Firebase won't say which one was wrong.
      enabledBorder: _rejected ? red : null,
      focusedBorder: _rejected ? red : null,
      prefixIcon: Icon(icon,
          size: 20, color: _rejected ? authErrorColor : PlutoColors.muted),
      suffixIcon: suffix,
    );
  }

  Widget _submit(String label, Future<void> Function() onPressed) => SizedBox(
        width: double.infinity,
        height: 52,
        child: FilledButton(
          onPressed: _busy ? null : onPressed,
          child: _busy
              ? Semantics(
                  label: 'Please wait',
                  child: const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2.4)))
              : Text(label),
        ),
      );
}

class _FormHeading extends StatelessWidget {
  const _FormHeading({required this.title, required this.body});

  final String title;
  final String body;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 22),
        child: Column(
          children: <Widget>[
            Semantics(
              header: true,
              child: Text(title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      color: PlutoColors.ink,
                      fontSize: 26,
                      height: 1.15,
                      fontWeight: FontWeight.w700)),
            ),
            const SizedBox(height: 8),
            Text(body,
                textAlign: TextAlign.center,
                style: const TextStyle(
                    color: PlutoColors.muted, fontSize: 14.5, height: 1.45)),
          ],
        ),
      );
}

class _OrDivider extends StatelessWidget {
  const _OrDivider();

  @override
  Widget build(BuildContext context) {
    const Widget line =
        Expanded(child: Divider(color: Color(0x33D4B2FF), thickness: 1));
    return const Row(children: <Widget>[
      line,
      Padding(
        padding: EdgeInsets.symmetric(horizontal: 12),
        child: Text('or',
            style: TextStyle(color: PlutoColors.muted, fontSize: 13.5)),
      ),
      line,
    ]);
  }
}
