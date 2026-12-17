import 'package:flutter/widgets.dart';

ImageProvider cachedImage(String url) => NetworkImage(url);

Future<void> prefetch(Set<String> urls) async {}
