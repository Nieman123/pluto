import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'sign_out_hooks.dart';
import 'ticket_access_store.dart';
import 'ticket_session_cleanup.dart';

Future<void>? _googleInitialization;

FirebaseAuthException googleSignInFailure(GoogleSignInExceptionCode code,
    {required bool nativeAndroid}) {
  if (code == GoogleSignInExceptionCode.canceled) {
    // Android Credential Manager also uses "canceled" for OAuth configuration
    // failures after account selection; it cannot distinguish them from dismissal.
    return FirebaseAuthException(
        code: nativeAndroid
            ? 'google-sign-in-incomplete'
            : 'popup-closed-by-user',
        message: nativeAndroid
            ? 'Google sign-in did not finish. Try again or use email sign-in.'
            : 'Google sign-in was cancelled.');
  }
  return FirebaseAuthException(
      code: 'google-sign-in-failed',
      message: 'Google sign-in is unavailable. Try email sign-in.');
}

Future<UserCredential> signInToPlutoWithGoogle(
    {User? reauthenticateUser}) async {
  final auth = FirebaseAuth.instance;
  if (kIsWeb)
    return reauthenticateUser != null
        ? reauthenticateUser.reauthenticateWithPopup(GoogleAuthProvider())
        : auth.signInWithPopup(GoogleAuthProvider());
  const serverClientId =
      String.fromEnvironment('PLUTO_GOOGLE_SERVER_CLIENT_ID');
  const iosClientId = String.fromEnvironment('PLUTO_GOOGLE_IOS_CLIENT_ID');
  try {
    final initialization = _googleInitialization ??= GoogleSignIn.instance
        .initialize(
            clientId: defaultTargetPlatform == TargetPlatform.iOS &&
                    iosClientId.isNotEmpty
                ? iosClientId
                : null,
            serverClientId: serverClientId.isEmpty ? null : serverClientId);
    try {
      await initialization;
    } catch (_) {
      if (identical(_googleInitialization, initialization))
        _googleInitialization = null;
      rethrow;
    }
    final account = await GoogleSignIn.instance.authenticate();
    final idToken = account.authentication.idToken;
    if (idToken == null)
      throw FirebaseAuthException(
          code: 'missing-google-token',
          message: 'Google sign-in could not be confirmed.');
    final credential = GoogleAuthProvider.credential(idToken: idToken);
    return reauthenticateUser != null
        ? await reauthenticateUser.reauthenticateWithCredential(credential)
        : await auth.signInWithCredential(credential);
  } on GoogleSignInException catch (error) {
    throw googleSignInFailure(error.code,
        nativeAndroid: defaultTargetPlatform == TargetPlatform.android);
  }
}

Future<void> signOutOfPluto() async {
  await runBeforeSignOut();
  await FirebaseAuth.instance.signOut();
  if (!kIsWeb) {
    for (final key in attendeeKeysToRemoveOnSignOut(ticketAccessKeys())) {
      await ticketAccessRemove(key);
    }
  }
  if (!kIsWeb && _googleInitialization != null) {
    try {
      await GoogleSignIn.instance.signOut();
    } catch (_) {/* Already signed out of Pluto. */}
  }
}

/// White button with Google's mark, bundled so it also shows offline.
class GoogleSignInButton extends StatelessWidget {
  const GoogleSignInButton(
      {super.key, required this.label, required this.onPressed});

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: double.infinity,
        height: 50,
        child: OutlinedButton.icon(
          onPressed: onPressed,
          style: OutlinedButton.styleFrom(
              backgroundColor: Colors.white,
              foregroundColor: const Color(0xFF202124),
              side: BorderSide.none),
          icon: Image.asset('assets/experience/google-g.png',
              width: 20, height: 20, excludeFromSemantics: true),
          label: Text(label),
        ),
      );
}
