import 'package:firebase_auth/firebase_auth.dart';

import 'apple_auth.dart';

const Set<String> _rejectedSignInCodes = <String>{
  'invalid-credential',
  'invalid-login-credentials',
  'wrong-password',
  'user-not-found',
};

/// Firebase hides which part was wrong, so an unknown email, a wrong password
/// and an account that only uses Google or Apple all look the same here.
bool isRejectedSignIn(Object error) =>
    error is FirebaseAuthException &&
    _rejectedSignInCodes.contains(error.code.toLowerCase());

const String rejectedSignInTitle = 'That email and password don’t match';

String get rejectedSignInMessage {
  final String providers =
      offersAppleSignIn ? 'Google or Apple' : 'Google';
  return 'Check both for typos, or reset your password. '
      'If you joined with $providers, use that button below.';
}

/// Closing the Google or Apple window is a choice, not a failure.
bool isCancelledSignIn(Object error) =>
    error is FirebaseAuthException &&
    const <String>{
      'popup-closed-by-user',
      'cancelled-popup-request',
      'canceled',
      'web-context-canceled',
      'web-context-cancelled',
    }.contains(error.code);

/// Plain wording for Firebase errors, which are written for developers.
/// [fallback] says what did not finish when the code isn't one we know.
String authErrorMessage(Object error,
    {String fallback = 'Sign-in didn’t go through. Please try again.'}) {
  if (error is! FirebaseAuthException) return fallback;
  if (isCancelledSignIn(error)) {
    return 'Sign-in was closed before it finished.';
  }
  return switch (error.code) {
    'invalid-email' => 'Enter a valid email address, like you@example.com.',
    'too-many-requests' =>
      'Too many tries in a row. Wait a few minutes, then try again.',
    'network-request-failed' =>
      'We couldn’t reach Pluto. Check your connection and try again.',
    'user-disabled' =>
      'This account is turned off. Email contact@pluto.events for help.',
    'popup-blocked' =>
      'Your browser blocked the sign-in window. Allow pop-ups for Pluto, then try again.',
    'account-exists-with-different-credential' =>
      'This email already signs in another way. Use the option you joined with.',
    // Raised by our own Google sign-in, already in plain words.
    'google-sign-in-failed' ||
    'google-sign-in-incomplete' ||
    'missing-google-token' =>
      error.message ?? fallback,
    // The code lets us help someone who sends a screenshot.
    _ => '$fallback (${error.code})',
  };
}
