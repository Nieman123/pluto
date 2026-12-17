/// Work that must run while the user is still signed in, just before sign-out.
///
/// Kept tiny so deferred libraries (such as push notifications) can register
/// without the sign-out code importing them.
final List<Future<void> Function()> _beforeSignOut =
    <Future<void> Function()>[];

void addBeforeSignOut(Future<void> Function() hook) {
  if (!_beforeSignOut.contains(hook)) _beforeSignOut.add(hook);
}

Future<void> runBeforeSignOut() async {
  for (final Future<void> Function() hook in List<Future<void> Function()>.of(
    _beforeSignOut,
  )) {
    try {
      await hook().timeout(const Duration(seconds: 3));
    } catch (_) {
      // Sign-out must never be blocked by cleanup.
    }
  }
}
