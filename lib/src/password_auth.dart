import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';

import 'auth_messages.dart';

typedef PasswordSignIn = Future<void> Function(String email, String password);

Future<void> _firebaseSignIn(String email, String password) =>
    FirebaseAuth.instance
        .signInWithEmailAndPassword(email: email, password: password);

/// Signs in with the password exactly as typed. Sign-up keeps outer spaces, but
/// sign-in used to drop them, so a password padded by a keyboard or a paste is
/// tried once more without them.
Future<void> signInWithPassword(String email, String password,
    {PasswordSignIn signIn = _firebaseSignIn}) async {
  try {
    await signIn(email, password);
  } on FirebaseAuthException catch (error) {
    final String trimmed = password.trim();
    if (!isRejectedSignIn(error) || trimmed == password || trimmed.isEmpty) {
      rethrow;
    }
    await signIn(email, trimmed);
  }
}

/// Asks Firebase to email a reset link. An unknown email is not an error, so
/// this never reveals who has an account.
Future<void> requestPasswordReset(String email) async {
  try {
    await FirebaseAuth.instance.sendPasswordResetEmail(
        email: email,
        actionCodeSettings: kIsWeb
            ? ActionCodeSettings(url: '${Uri.base.origin}/app/sign-on')
            : null);
  } on FirebaseAuthException catch (error) {
    if (error.code != 'user-not-found') rethrow;
  }
}
