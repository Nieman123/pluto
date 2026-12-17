import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'festival_image_cache.dart';

/// Caps a single cached image; anything larger is shown but not saved.
const int _maxImageBytes = 12 * 1024 * 1024;

Future<Directory>? _directory;

Future<Directory> _cacheDirectory() => _directory ??= () async {
  final Directory base = await getApplicationSupportDirectory();
  final Directory dir = Directory('${base.path}/festival_images');
  await dir.create(recursive: true);
  return dir;
}();

Future<File> _fileFor(String url) async =>
    File('${(await _cacheDirectory()).path}/${festivalImageCacheKey(url)}');

/// Reads the saved copy, or downloads and saves it.
Future<Uint8List> _bytes(String url) async {
  final File file = await _fileFor(url);
  if (file.existsSync()) {
    final Uint8List saved = await file.readAsBytes();
    if (saved.isNotEmpty) return saved;
  }
  final http.Response response = await http
      .get(Uri.parse(url))
      .timeout(const Duration(seconds: 30));
  if (response.statusCode != 200 || response.bodyBytes.isEmpty) {
    throw NetworkImageLoadException(
      statusCode: response.statusCode,
      uri: Uri.parse(url),
    );
  }
  if (response.bodyBytes.length <= _maxImageBytes) {
    // Write to a temp name first so a dropped connection never leaves a
    // half-written image behind.
    final File temp = File('${file.path}.part');
    await temp.writeAsBytes(response.bodyBytes, flush: true);
    await temp.rename(file.path);
  }
  return response.bodyBytes;
}

ImageProvider cachedImage(String url) => _CachedFestivalImage(url);

Future<void> prefetch(Set<String> urls) async {
  for (final String url in urls) {
    try {
      final File file = await _fileFor(url);
      if (!file.existsSync()) await _bytes(url);
    } catch (_) {
      // Offline or a bad link; the image loads normally later.
    }
  }
}

@immutable
class _CachedFestivalImage extends ImageProvider<_CachedFestivalImage> {
  const _CachedFestivalImage(this.url);

  final String url;

  @override
  Future<_CachedFestivalImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<_CachedFestivalImage>(this);

  @override
  ImageStreamCompleter loadImage(
    _CachedFestivalImage key,
    ImageDecoderCallback decode,
  ) => MultiFrameImageStreamCompleter(
    codec: _load(decode),
    scale: 1,
    debugLabel: url,
  );

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    final Uint8List bytes = await _bytes(url);
    return decode(await ui.ImmutableBuffer.fromUint8List(bytes));
  }

  @override
  bool operator ==(Object other) =>
      other is _CachedFestivalImage && other.url == url;

  @override
  int get hashCode => url.hashCode;
}
