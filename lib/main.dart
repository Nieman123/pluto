import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_analytics/firebase_analytics.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_storage/firebase_storage.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'admin_page.dart' deferred as admin_page hide AdminSectionX;
import 'app.dart';
import 'delete_account_page.dart' deferred as delete_account_page;
import 'edit_profile_page.dart' deferred as edit_profile_page;
import 'event_qr_scan_page.dart' deferred as event_qr_scan_page;
import 'festival_hub_page.dart' deferred as festival_hub_page;
import 'firebase_options.dart';
import 'item_shop_page.dart' deferred as item_shop_page;
import 'profile_page.dart' deferred as profile_page;
import 'push_notifications.dart' deferred as push_notifications;
import 'sign_on_page.dart' deferred as sign_on_page;
import 'sign_up_page.dart' deferred as sign_up_page;
import 'src/app_check.dart';
import 'src/configure_firebase_emulators.dart';
import 'src/configure_web.dart';
import 'src/deferred_widget.dart';
import 'src/native_back_scope.dart';
import 'src/native_environment.dart';
import 'src/native_links.dart';
import 'src/scanner/scanner_pin_entry.dart';
import 'src/signed_in/signed_in_app_shell.dart';
import 'src/theme/config.dart';
import 'src/theme/custom_theme.dart';
import 'src/ticket_access_store.dart';
import 'ticket_scanner_page.dart' deferred as ticket_scanner_page;
import 'tickets_page.dart' deferred as tickets_page;

Future<void> main() async {
  //setUrlStrategy(PathUrlStrategy());
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await ticketAccessInitialize();
  } catch (_) {
    debugPrint('Persistent ticket storage is unavailable on this device.');
  }
  configureApp();
  if (!kIsWeb) {
    ticketingBaseUri(); // Fail closed before initializing native services.
    await nativeLinks.capture();
  }
  const String emulatorHost = String.fromEnvironment('FIREBASE_EMULATOR_HOST');
  const String emulatorProject = String.fromEnvironment(
      'FIREBASE_EMULATOR_PROJECT',
      defaultValue: 'demo-pluto-ticketing');
  if (emulatorHost.isNotEmpty &&
      (!<String>['localhost', '127.0.0.1'].contains(emulatorHost) ||
          !emulatorProject.startsWith('demo-'))) {
    throw StateError(
        'Local previews require a loopback host and a demo Firebase project.');
  }
  final FirebaseOptions options = emulatorHost.isEmpty
      ? DefaultFirebaseOptions.currentPlatform
      : const FirebaseOptions(
          apiKey: 'demo-preview-key',
          appId: kIsWeb ? '1:123:web:preview' : '1:123:android:abcdef',
          messagingSenderId: '123',
          projectId: emulatorProject,
          authDomain: '$emulatorProject.firebaseapp.com',
          storageBucket: '$emulatorProject.appspot.com');
  await configureFirebaseEmulators(emulatorHost, options.asMap);
  await Firebase.initializeApp(options: options);
  if (emulatorHost.isEmpty) await activateAppCheck();
  if (emulatorHost.isNotEmpty) {
    await FirebaseAuth.instance.useAuthEmulator(emulatorHost, 9095);
    FirebaseFirestore.instance.useFirestoreEmulator(emulatorHost, 8185);
    await FirebaseStorage.instance.useStorageEmulator(emulatorHost, 9295);
  }
  if (emulatorHost.isNotEmpty ||
      const String.fromEnvironment('PLUTO_ENVIRONMENT') == 'staging') {
    await FirebaseAnalytics.instance.setAnalyticsCollectionEnabled(false);
  }
  runApp(const MyApp());
}

class MyApp extends StatefulWidget {
  const MyApp({Key? key}) : super(key: key);

  @override
  _MyAppState createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  late final GoRouter _router;
  bool _notificationsSupported = false;
  bool _isCheckingNotificationSupport = true;
  bool _isRequestingNotificationPermission = false;
  bool _notificationPromptDismissed = false;
  bool _hasNotificationPermission = false;
  bool _isNotificationDenied = false;
  bool _pushNotificationLibraryLoaded = false;
  String? _lastTrackedAnalyticsPath;

  bool get _shouldShowNotificationPrompt {
    return !_isCheckingNotificationSupport &&
        !<String>['/tickets', '/sign-up', '/sign-on', '/ticket-scanner']
            .contains(_router.routeInformationProvider.value.uri.path) &&
        _notificationsSupported &&
        !_hasNotificationPermission &&
        !_notificationPromptDismissed;
  }

  Page<void> _buildTabPage({
    required GoRouterState state,
    required Widget child,
  }) {
    return CustomTransitionPage<void>(
      key: state.pageKey,
      child: child,
      transitionDuration: const Duration(milliseconds: 180),
      reverseTransitionDuration: const Duration(milliseconds: 140),
      transitionsBuilder: (
        BuildContext context,
        Animation<double> animation,
        Animation<double> secondaryAnimation,
        Widget child,
      ) {
        if (MediaQuery.disableAnimationsOf(context)) return child;
        final CurvedAnimation curvedAnimation = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        );
        return FadeTransition(
          opacity: curvedAnimation,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.985, end: 1).animate(
              curvedAnimation,
            ),
            child: child,
          ),
        );
      },
    );
  }

  Widget _buildDeferredPage({
    required Future<void> Function() loadLibrary,
    required WidgetBuilder builder,
  }) {
    return NativeBackScope(
      child: DeferredWidget(loadLibrary: loadLibrary, builder: builder),
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      nativeLinks.bind(_router);
      Future<void>.delayed(const Duration(milliseconds: 1500), () {
        if (mounted) {
          _initializeNotifications();
        }
      });
    });
    currentTheme.addListener(() {
      setState(() {});
    });

    _router = GoRouter(routes: [
      ShellRoute(
        builder: (
          BuildContext context,
          GoRouterState state,
          Widget child,
        ) {
          return AuthAwareSignedInAppShell(
            currentPath: state.uri.path,
            child: child,
          );
        },
        routes: <RouteBase>[
          GoRoute(
            path: '/tickets',
            pageBuilder: (BuildContext context, GoRouterState state) =>
                _buildTabPage(
              state: state,
              child: _buildDeferredPage(
                  loadLibrary: tickets_page.loadLibrary,
                  builder: (BuildContext context) =>
                      tickets_page.TicketsPage(uri: state.uri)),
            ),
          ),
          GoRoute(
            path: '/',
            redirect: (BuildContext context, GoRouterState state) {
              return FirebaseAuth.instance.currentUser == null
                  ? '/sign-on'
                  : null;
            },
            pageBuilder: (BuildContext context, GoRouterState state) {
              return _buildTabPage(
                state: state,
                child: const NativeBackScope(child: App()),
              );
            },
          ),
          GoRoute(
            path: '/profile',
            pageBuilder: (BuildContext context, GoRouterState state) {
              return _buildTabPage(
                state: state,
                child: _buildDeferredPage(
                  loadLibrary: profile_page.loadLibrary,
                  builder: (BuildContext context) => profile_page.ProfilePage(),
                ),
              );
            },
            routes: [
              GoRoute(
                  path: 'edit',
                  builder: (context, state) => _buildDeferredPage(
                      loadLibrary: edit_profile_page.loadLibrary,
                      builder: (_) => edit_profile_page.EditProfilePage()))
            ],
          ),
          GoRoute(
              path: '/delete-account',
              builder: (context, state) => _buildDeferredPage(
                  loadLibrary: delete_account_page.loadLibrary,
                  builder: (_) => delete_account_page.DeleteAccountPage())),
          GoRoute(
            path: '/shop',
            pageBuilder: (BuildContext context, GoRouterState state) {
              return _buildTabPage(
                state: state,
                child: _buildDeferredPage(
                  loadLibrary: item_shop_page.loadLibrary,
                  builder: (BuildContext context) =>
                      item_shop_page.ItemShopPage(),
                ),
              );
            },
          ),
          GoRoute(
            path: '/festival',
            pageBuilder: (BuildContext context, GoRouterState state) {
              return _buildTabPage(
                state: state,
                child: _buildDeferredPage(
                  loadLibrary: festival_hub_page.loadLibrary,
                  builder: (BuildContext context) =>
                      festival_hub_page.FestivalHubPage(),
                ),
              );
            },
            routes: <RouteBase>[
              GoRoute(
                path: ':slug',
                pageBuilder: (BuildContext context, GoRouterState state) {
                  final String slug = state.pathParameters['slug']!;
                  return _buildTabPage(
                    state: state,
                    child: _buildDeferredPage(
                      loadLibrary: festival_hub_page.loadLibrary,
                      builder: (BuildContext context) =>
                          festival_hub_page.FestivalHubPage(
                        slug: slug,
                        section: state.uri.queryParameters['section'],
                      ),
                    ),
                  );
                },
              ),
            ],
          ),
        ],
      ),
      // The 2026 single-festival pages now live in the festival hub.
      for (final String legacy in <String>['/manafest', '/camping', '/schedule'])
        GoRoute(path: legacy, redirect: (_, __) => '/festival'),
      GoRoute(
        path: '/sign-on',
        builder: (BuildContext context, GoRouterState state) {
          return _buildDeferredPage(
            loadLibrary: sign_on_page.loadLibrary,
            builder: (BuildContext context) => sign_on_page.SignOnPage(
                returnTo: state.uri.queryParameters['returnTo']),
          );
        },
      ),
      GoRoute(
        path: '/sign-up',
        builder: (BuildContext context, GoRouterState state) {
          return _buildDeferredPage(
            loadLibrary: sign_up_page.loadLibrary,
            builder: (BuildContext context) => sign_up_page.SignUpPage(
                returnTo: state.uri.queryParameters['returnTo'],
                initialEmail:
                    state.extra is String ? state.extra! as String : ''),
          );
        },
      ),
      GoRoute(
        path: '/admin',
        builder: (BuildContext context, GoRouterState state) {
          return _buildDeferredPage(
            loadLibrary: admin_page.loadLibrary,
            builder: (BuildContext context) => admin_page.AdminPage(),
          );
        },
      ),
      GoRoute(
        path: '/admin/festivals',
        builder: (BuildContext context, GoRouterState state) {
          return _buildDeferredPage(
            loadLibrary: admin_page.loadLibrary,
            builder: (BuildContext context) => admin_page.AdminPage(
              section: admin_page.AdminSection.festivals,
            ),
          );
        },
      ),
      GoRoute(
          path: '/admin/manafest', redirect: (_, __) => '/admin/festivals'),
      GoRoute(
        path: '/admin/events',
        builder: (BuildContext context, GoRouterState state) {
          return _buildDeferredPage(
            loadLibrary: admin_page.loadLibrary,
            builder: (BuildContext context) => admin_page.AdminPage(
              section: admin_page.AdminSection.events,
            ),
          );
        },
      ),
      GoRoute(
        path: '/admin/rewards',
        builder: (BuildContext context, GoRouterState state) {
          return _buildDeferredPage(
            loadLibrary: admin_page.loadLibrary,
            builder: (BuildContext context) => admin_page.AdminPage(
              section: admin_page.AdminSection.rewards,
            ),
          );
        },
      ),
      GoRoute(
        path: '/admin/links',
        builder: (BuildContext context, GoRouterState state) {
          return _buildDeferredPage(
            loadLibrary: admin_page.loadLibrary,
            builder: (BuildContext context) => admin_page.AdminPage(
              section: admin_page.AdminSection.links,
            ),
          );
        },
      ),
      GoRoute(
        path: '/ticket-scanner',
        redirect: (context, state) =>
            nativeTicketScanningSupported ? null : '/sign-on',
        builder: (context, state) => _buildDeferredPage(
            loadLibrary: ticket_scanner_page.loadLibrary,
            builder: (_) => ticket_scanner_page.TicketScannerPage(
                initialPin: state.extra is String ? state.extra as String : null)),
      ),
      GoRoute(
        path: '/scan-qr',
        builder: (BuildContext context, GoRouterState state) {
          return _buildDeferredPage(
            loadLibrary: event_qr_scan_page.loadLibrary,
            builder: (BuildContext context) =>
                event_qr_scan_page.EventQrScanPage(),
          );
        },
      ),
      GoRoute(
        path: '/admin/rentals',
        builder: (BuildContext context, GoRouterState state) {
          return _buildDeferredPage(
            loadLibrary: admin_page.loadLibrary,
            builder: (BuildContext context) => admin_page.AdminPage(
              section: admin_page.AdminSection.rentals,
            ),
          );
        },
      ),
    ]);
    _router.routeInformationProvider.addListener(_trackCurrentRoute);
    WidgetsBinding.instance.addPostFrameCallback((_) => _trackCurrentRoute());
  }

  void _trackCurrentRoute() {
    final String path = _router.routeInformationProvider.value.uri.path;
    if (path == '/tickets') return;
    final String analyticsPath = path == '/' ? '/app/' : '/app$path';
    if (_lastTrackedAnalyticsPath == analyticsPath) {
      return;
    }
    _lastTrackedAnalyticsPath = analyticsPath;
    FirebaseAnalytics.instance.logScreenView(
      screenName: analyticsPath,
      screenClass: 'PlutoWebApp',
    );
  }

  @override
  void dispose() {
    nativeLinks.dispose();
    _router.routeInformationProvider.removeListener(_trackCurrentRoute);
    _router.dispose();
    super.dispose();
  }

  Future<void> _initializeNotifications() async {
    if (_pushNotificationLibraryLoaded) {
      return;
    }

    try {
      await push_notifications.loadLibrary();
      _pushNotificationLibraryLoaded = true;
      push_notifications.listenForForegroundPushNotifications(
        _showForegroundNotification,
      );
      if (!kIsWeb) {
        unawaited(push_notifications.listenForPushOpens(_router.go));
      }
      final Map<String, bool> status =
          await push_notifications.initializePushNotifications();
      if (!mounted) {
        return;
      }
      _applyNotificationStatus(status);
    } catch (_) {
      if (!mounted) {
        return;
      }
      setState(() {
        _notificationsSupported = false;
        _isCheckingNotificationSupport = false;
      });
    }
  }

  Future<void> _requestPermissionFromUserAction() async {
    if (_isRequestingNotificationPermission) {
      return;
    }
    setState(() {
      _isRequestingNotificationPermission = true;
    });

    try {
      await push_notifications.loadLibrary();
      _pushNotificationLibraryLoaded = true;
      final Map<String, bool> status =
          await push_notifications.requestPushNotificationPermission();
      if (!mounted) {
        return;
      }
      _applyNotificationStatus(status);
    } finally {
      if (mounted) {
        setState(() {
          _isRequestingNotificationPermission = false;
        });
      }
    }
  }

  void _applyNotificationStatus(Map<String, bool> status) {
    setState(() {
      _notificationsSupported = status['supported'] ?? false;
      _hasNotificationPermission = status['hasPermission'] ?? false;
      _isNotificationDenied = status['denied'] ?? false;
      _isCheckingNotificationSupport = false;
      if (_hasNotificationPermission) {
        _notificationPromptDismissed = true;
      }
    });
  }

  void _showForegroundNotification(String? title, String? body) {
    if (!mounted) {
      return;
    }
    showDialog(
      context: context,
      builder: (BuildContext context) {
        return DynamicDialog(title: title, body: body);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp.router(
      debugShowCheckedModeBanner: false,
      routerDelegate: _router.routerDelegate,
      routeInformationParser: _router.routeInformationParser,
      routeInformationProvider: _router.routeInformationProvider,
      theme: CustomTheme.darkTheme,
      darkTheme: CustomTheme.darkTheme,
      themeMode: currentTheme.currentTheme,
      builder: (BuildContext context, Widget? child) {
        final Widget content = child ?? const SizedBox.shrink();
        if (!_shouldShowNotificationPrompt) {
          return content;
        }

        return Stack(
          children: <Widget>[
            content,
            Align(
              alignment: Alignment.bottomCenter,
              child: SafeArea(
                // Keep the floating opt-in above the app's bottom navigation.
                minimum: const EdgeInsets.fromLTRB(14, 14, 14, 104),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: Card(
                    color: Colors.black.withValues(alpha: 0.92),
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            _isNotificationDenied
                                ? 'Notifications are currently blocked'
                                : 'Enable Pluto notifications',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            _isNotificationDenied
                                ? 'Allow notifications in browser settings, then tap Enable again. On iPhone/iPad, use the Home Screen app.'
                                : 'Get event drops and reward updates. On iPhone/iPad, install Pluto to Home Screen and open it there.',
                            style: const TextStyle(color: Colors.white70),
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 10,
                            runSpacing: 10,
                            children: <Widget>[
                              ElevatedButton(
                                onPressed: _isRequestingNotificationPermission
                                    ? null
                                    : _requestPermissionFromUserAction,
                                child: Text(
                                  _isRequestingNotificationPermission
                                      ? 'Enabling...'
                                      : 'Enable Notifications',
                                ),
                              ),
                              OutlinedButton(
                                onPressed: () {
                                  setState(() {
                                    _notificationPromptDismissed = true;
                                  });
                                },
                                child: const Text('Not Now'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

//push notification dialog for foreground
class DynamicDialog extends StatefulWidget {
  const DynamicDialog({super.key, this.title, this.body});
  final title;
  final body;
  @override
  _DynamicDialogState createState() => _DynamicDialogState();
}

class _DynamicDialogState extends State<DynamicDialog> {
  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title.toString()),
      actions: <Widget>[
        OutlinedButton.icon(
            label: const Text('Close'),
            onPressed: () {
              Navigator.pop(context);
            },
            icon: const Icon(Icons.close))
      ],
      content: Text(widget.body.toString()),
    );
  }
}
