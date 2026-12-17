import 'package:flutter/widgets.dart';

import 'festival_image_cache_stub.dart'
    if (dart.library.io) 'festival_image_cache_io.dart'
    as platform;

/// Festival images (hero art, site map, artist photos) are kept on disk on
/// Android and iOS, so the hub still shows them with weak signal at the
/// venue. On the web the browser's own HTTP cache does this job.
ImageProvider festivalImage(String url) => platform.cachedImage(url);

/// Downloads any images not yet saved on this device. Failures are ignored:
/// the image simply loads from the network later.
Future<void> prefetchFestivalImages(Iterable<String> urls) =>
    platform.prefetch(urls.where((String url) => url.isNotEmpty).toSet());

/// Stable 64-bit FNV-1a hash, used as the cache file name for a URL.
String festivalImageCacheKey(String url) {
  BigInt hash = BigInt.parse('cbf29ce484222325', radix: 16);
  final BigInt prime = BigInt.parse('100000001b3', radix: 16);
  final BigInt mask = (BigInt.one << 64) - BigInt.one;
  for (final int unit in url.codeUnits) {
    hash = ((hash ^ BigInt.from(unit)) * prime) & mask;
  }
  return hash.toRadixString(16).padLeft(16, '0');
}
