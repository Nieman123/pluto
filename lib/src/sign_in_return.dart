import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';

import 'html_open_link.dart';
import 'ticket_account_flow.dart';

/// Sends a newly signed-in user where they came from. Website event pages live
/// outside the Flutter app, so the web build leaves the app to reach them.
void goAfterSignIn(BuildContext context, String? returnTo) {
  final String destination = signedInDestination(returnTo);
  if (eventPageReturn(destination) != null) {
    if (kIsWeb) {
      htmlNavigateTo(destination);
    } else {
      context.go('/');
    }
    return;
  }
  context.go(destination);
}
