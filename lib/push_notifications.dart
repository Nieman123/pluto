import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';

import 'src/sign_out_hooks.dart';

const String _webVapidKey =
    'BBwgiNd7-lSc0iqFjrIprkGQDgiV8Z67WprIVKqc3-hVFpanH9xOAnrHQKZ45h4JaMIp9nljQONhdqzBvpuJINE';
// The web VAPID key belongs to production, so staging web stays off; the
// staging Android app uses its own Firebase project and can test pushes.
const bool _previewNotificationsDisabled =
    (kIsWeb && String.fromEnvironment('PLUTO_ENVIRONMENT') == 'staging') ||
        String.fromEnvironment('FIREBASE_EMULATOR_HOST') != '';

Future<Map<String, bool>> initializePushNotifications() async {
  if (_previewNotificationsDisabled)
    return _statusMap(supported: false);
  final FirebaseMessaging messaging = FirebaseMessaging.instance;
  final bool supported = await messaging.isSupported();
  if (!supported) {
    return _statusMap(supported: false);
  }

  final NotificationSettings settings =
      await messaging.getNotificationSettings();
  await _refreshMessagingTokenIfAllowed(settings);
  return _statusMap(supported: true, settings: settings);
}

Future<Map<String, bool>> requestPushNotificationPermission() async {
  if (_previewNotificationsDisabled)
    return _statusMap(supported: false);
  final FirebaseMessaging messaging = FirebaseMessaging.instance;
  final bool supported = await messaging.isSupported();
  if (!supported) {
    return _statusMap(supported: false);
  }

  final NotificationSettings settings = await messaging.requestPermission();
  await _refreshMessagingTokenIfAllowed(settings);
  return _statusMap(supported: true, settings: settings);
}

void listenForForegroundPushNotifications(
  void Function(String? title, String? body) onMessage,
) {
  FirebaseMessaging.onMessage.listen((RemoteMessage message) {
    final RemoteNotification? notification = message.notification;
    if (notification == null) {
      return;
    }
    onMessage(notification.title, notification.body);
  });
}

Future<void> _refreshMessagingTokenIfAllowed(
  NotificationSettings settings,
) async {
  if (!_hasPermission(settings.authorizationStatus)) {
    return;
  }

  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.iOS) {
    // On iOS, FCM needs Apple's APNs device token first. It can arrive a
    // moment after permission is granted; if it never does (simulator, no
    // network), try again on the next launch.
    if (!await _waitForApnsToken()) return;
  }
  final String? token = await FirebaseMessaging.instance.getToken(
    vapidKey: kIsWeb ? _webVapidKey : null,
  );
  _token = token;
  _startTokenSync();
  await _saveToken();
}

Future<bool> _waitForApnsToken() async {
  for (int attempt = 0; attempt < 10; attempt++) {
    try {
      if (await FirebaseMessaging.instance.getAPNSToken() != null) return true;
    } catch (_) {}
    await Future<void>.delayed(const Duration(milliseconds: 500));
  }
  return false;
}

String? _token;
bool _syncing = false;

/// Keeps pushTokens/{device} pointing at whoever is signed in, so festival
/// updates and set reminders reach this phone.
void _startTokenSync() {
  if (_syncing) return;
  _syncing = true;
  addBeforeSignOut(forgetPushTokenForSignOut);
  FirebaseMessaging.instance.onTokenRefresh.listen((String token) {
    final String? old = _token;
    _token = token;
    if (old != null && old != token) unawaited(_deleteToken(old));
    unawaited(_saveToken());
  });
  FirebaseAuth.instance.authStateChanges().skip(1).listen((User? user) {
    unawaited(_saveToken());
  });
}

String pushTokenKey(String token) {
  // FNV-1a 64, hex: stable across runs and short enough for a doc id.
  BigInt hash = BigInt.parse('cbf29ce484222325', radix: 16);
  final BigInt prime = BigInt.parse('100000001b3', radix: 16);
  final BigInt mask = (BigInt.one << 64) - BigInt.one;
  for (final int unit in token.codeUnits) {
    hash = ((hash ^ BigInt.from(unit)) * prime) & mask;
  }
  return 'd${hash.toRadixString(16).padLeft(16, '0')}';
}

String get _platform => kIsWeb
    ? 'web'
    : defaultTargetPlatform == TargetPlatform.iOS
        ? 'ios'
        : 'android';

Future<void> _saveToken() async {
  final String? token = _token;
  final User? user = FirebaseAuth.instance.currentUser;
  if (token == null || user == null) return;
  try {
    await FirebaseFirestore.instance
        .collection('pushTokens')
        .doc(pushTokenKey(token))
        .set(<String, dynamic>{
      'uid': user.uid,
      'token': token,
      'platform': _platform,
      'updatedAt': FieldValue.serverTimestamp(),
    });
  } catch (_) {
    // Saved again on the next launch or sign-in.
  }
}

Future<void> _deleteToken(String token) async {
  try {
    await FirebaseFirestore.instance
        .collection('pushTokens')
        .doc(pushTokenKey(token))
        .delete();
  } catch (_) {}
}

/// Call before signing out so this device stops getting that account's
/// festival pushes.
Future<void> forgetPushTokenForSignOut() async {
  final String? token = _token;
  if (token != null) await _deleteToken(token);
}

/// Opens the screen a push points at (data.route), when it is tapped.
Future<void> listenForPushOpens(void Function(String route) open) async {
  void handle(RemoteMessage? message) {
    final Object? route = message?.data['route'];
    if (route is String && route.startsWith('/')) open(route);
  }

  FirebaseMessaging.onMessageOpenedApp.listen(handle);
  try {
    handle(await FirebaseMessaging.instance.getInitialMessage());
  } catch (_) {}
}

Map<String, bool> _statusMap({
  required bool supported,
  NotificationSettings? settings,
}) {
  final AuthorizationStatus? authorizationStatus =
      settings?.authorizationStatus;
  return <String, bool>{
    'supported': supported,
    'hasPermission':
        authorizationStatus != null && _hasPermission(authorizationStatus),
    'denied': authorizationStatus == AuthorizationStatus.denied,
  };
}

bool _hasPermission(AuthorizationStatus status) {
  return status == AuthorizationStatus.authorized ||
      status == AuthorizationStatus.provisional;
}
