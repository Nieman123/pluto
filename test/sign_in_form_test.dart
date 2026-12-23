import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pluto/src/auth_messages.dart';
import 'package:pluto/src/auth_notice.dart';
import 'package:pluto/src/password_auth.dart';
import 'package:pluto/src/sign_in_form.dart';
import 'package:pluto/src/theme/custom_theme.dart';

FirebaseAuthException failure(String code) => FirebaseAuthException(
    code: code,
    message: 'The supplied auth credential is malformed or has expired.');

void main() {
  late List<String> signIns, resets, created;
  FirebaseAuthException? signInError, resetError, googleError;

  setUp(() {
    signIns = <String>[];
    resets = <String>[];
    created = <String>[];
    signInError = resetError = googleError = null;
  });

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: CustomTheme.darkTheme,
      home: Scaffold(
        body: SingleChildScrollView(
          child: SignInForm(
            onSignIn: (email, password) async {
              signIns.add('$email|$password');
              if (signInError != null) throw signInError!;
            },
            onGoogle: () async {
              if (googleError != null) throw googleError!;
            },
            onApple: () async {},
            onResetPassword: (email) async {
              resets.add(email);
              if (resetError != null) throw resetError!;
            },
            onCreateAccount: created.add,
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Finder field(String label) => find.widgetWithText(TextField, label);

  Future<void> tap(WidgetTester tester, String label) async {
    await tester.ensureVisible(find.text(label));
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  Future<void> trySignIn(WidgetTester tester) async {
    await tester.enterText(field('Email'), ' mel@example.com ');
    await tester.enterText(field('Password'), 'hunter22');
    await tap(tester, 'Sign in');
  }

  AuthNotice notice(WidgetTester tester) =>
      tester.widget<AuthNotice>(find.byType(AuthNotice));

  Color? outline(WidgetTester tester, String label) => tester
      .widget<TextField>(field(label))
      .decoration!
      .enabledBorder
      ?.borderSide
      .color;

  testWidgets('a rejected sign-in is red, plain and clears when typing',
      (tester) async {
    signInError = failure('invalid-credential');
    await pump(tester);
    await trySignIn(tester);

    expect(signIns, ['mel@example.com|hunter22']);
    expect(find.text(rejectedSignInTitle), findsOneWidget);
    expect(find.textContaining('malformed'), findsNothing);
    expect(notice(tester).isError, isTrue);
    expect(outline(tester, 'Email'), authErrorColor);
    expect(outline(tester, 'Password'), authErrorColor);

    await tester.enterText(field('Password'), 'hunter23');
    await tester.pump();
    expect(find.byType(AuthNotice), findsNothing);
    expect(outline(tester, 'Password'), isNull);
  });

  testWidgets('empty fields are named without calling Firebase',
      (tester) async {
    await pump(tester);
    await tap(tester, 'Sign in');
    expect(find.text('Enter your email.'), findsOneWidget);
    expect(find.text('Enter your password.'), findsOneWidget);
    expect(signIns, isEmpty);
  });

  testWidgets('forgot password keeps the email, confirms and can resend',
      (tester) async {
    await pump(tester);
    await tester.enterText(field('Email'), 'mel@example.com');
    await tap(tester, 'Forgot password?');
    expect(find.text('Reset your password'), findsOneWidget);
    expect(field('Password'), findsNothing);
    expect(find.text('mel@example.com'), findsOneWidget);

    await tap(tester, 'Send reset link');
    expect(resets, ['mel@example.com']);
    expect(find.text('Check your email'), findsOneWidget);
    expect(find.textContaining('If mel@example.com has a Pluto account'),
        findsOneWidget);

    await tap(tester, 'Send it again');
    expect(resets, hasLength(2));
    expect(notice(tester).isError, isFalse);

    resetError = failure('too-many-requests');
    await tap(tester, 'Send it again');
    expect(notice(tester).isError, isTrue);
    expect(find.textContaining('Too many tries'), findsOneWidget);

    await tap(tester, 'Back to sign in');
    expect(find.text('Welcome back'), findsOneWidget);
    expect(find.byType(AuthNotice), findsNothing);
  });

  testWidgets('a failed reset stays on the reset step in red', (tester) async {
    resetError = failure('network-request-failed');
    await pump(tester);
    await tap(tester, 'Forgot password?');
    await tap(tester, 'Send reset link');
    expect(find.text('Enter your email.'), findsOneWidget);
    expect(resets, isEmpty);

    await tester.enterText(field('Email'), 'mel@example.com');
    await tap(tester, 'Send reset link');
    expect(find.text('Reset your password'), findsOneWidget);
    expect(notice(tester).isError, isTrue);
    expect(find.textContaining('Check your connection'), findsOneWidget);
  });

  testWidgets('system back leaves the reset step instead of the app',
      (tester) async {
    await pump(tester);
    await tap(tester, 'Forgot password?');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Welcome back'), findsOneWidget);
  });

  testWidgets('Google problems never blame the typed password',
      (tester) async {
    await pump(tester);
    googleError = failure('invalid-credential');
    await tap(tester, 'Continue with Google');
    expect(find.text('Google sign-in didn’t go through. Please try again.'),
        findsOneWidget);
    expect(find.text(rejectedSignInTitle), findsNothing);
    expect(outline(tester, 'Password'), isNull);

    googleError = failure('popup-closed-by-user');
    await tap(tester, 'Continue with Google');
    expect(notice(tester).isError, isFalse);
  });

  testWidgets('create account carries the typed email over', (tester) async {
    await pump(tester);
    await tester.enterText(field('Email'), 'new@example.com');
    await tap(tester, 'Create account');
    expect(created, ['new@example.com']);
  });

  testWidgets('only names sign-in options this device offers', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(rejectedSignInMessage, isNot(contains('Apple')));
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    expect(rejectedSignInMessage, contains('Google or Apple'));
    debugDefaultTargetPlatformOverride = null;
  });

  test('unknown errors never show Firebase wording but keep the code', () {
    final String message = authErrorMessage(failure('internal-error'));
    expect(message, contains('(internal-error)'));
    expect(message, isNot(contains('malformed')));
    expect(authErrorMessage(Exception('boom')), isNot(contains('boom')));
  });

  group('passwords', () {
    late List<String> attempts;
    setUp(() => attempts = <String>[]);
    PasswordSignIn accepting(String correct, {String code = 'wrong-password'}) =>
        (email, password) async {
          attempts.add(password);
          if (password != correct) throw failure(code);
        };

    test('are tried exactly as typed first', () async {
      await signInWithPassword('a@b.c', 'secret ', signIn: accepting('secret '));
      expect(attempts, ['secret ']);
    });
    test('with stray outer spaces still work', () async {
      await signInWithPassword('a@b.c', 'secret ', signIn: accepting('secret'));
      expect(attempts, ['secret ', 'secret']);
    });
    test('are not retried when it cannot help', () async {
      await expectLater(
          signInWithPassword('a@b.c', 'nope', signIn: accepting('secret')),
          throwsA(isA<FirebaseAuthException>()));
      await expectLater(
          signInWithPassword('a@b.c', 'nope ',
              signIn: accepting('secret', code: 'too-many-requests')),
          throwsA(isA<FirebaseAuthException>()));
      expect(attempts, ['nope', 'nope ']);
    });
  });
}
