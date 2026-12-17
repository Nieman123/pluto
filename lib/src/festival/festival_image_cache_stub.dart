import 'package:flutter/widgets.dart';

// If the bucket doesn't send CORS headers, show the image with an <img>
// element instead of failing to a placeholder.
ImageProvider cachedImage(String url) =>
    NetworkImage(url, webHtmlElementStrategy: WebHtmlElementStrategy.fallback);

Future<void> prefetch(Set<String> urls) async {}
