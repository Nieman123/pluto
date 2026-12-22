/// Auth may return to the ticket wallet, without forwarding credential fragments.
String signedInDestination(String? returnTo) =>
    ticketAccountReturn(returnTo) ?? '/';

final RegExp _eventPagePath = RegExp(r'^/events/[a-z0-9][a-z0-9-]{0,119}$');

/// An event page on the website (outside the app), so checkout can resume
/// there after sign-in. Only the bare path is kept.
String? eventPageReturn(String? value) {
  final Uri? uri = value == null ? null : Uri.tryParse(value);
  if (uri == null || uri.hasScheme || uri.hasAuthority) return null;
  return _eventPagePath.hasMatch(uri.path) ? uri.path : null;
}

String? ticketAccountReturn(String? value) {
  final String? eventPage = eventPageReturn(value);
  if (eventPage != null) return eventPage;
  final Uri? uri = value == null ? null : Uri.tryParse(value);
  if (uri == null ||
      uri.hasScheme ||
      uri.hasAuthority ||
      !['/tickets', '/delete-account'].contains(uri.path)) {
    return null;
  }
  if (uri.path == '/delete-account') return '/delete-account';
  final String? order = uri.queryParameters['order'];
  return Uri(
          path: '/tickets',
          queryParameters:
              order == null ? null : <String, String>{'order': order})
      .toString();
}
