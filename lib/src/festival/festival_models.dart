import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

/// Each festival hub area can be published and shown either to everyone
/// (preview mode) or only to ticket holders.
enum FestivalFeature {
  lineup('Lineup'),
  schedule('Schedule'),
  info('Info'),
  updates('Updates'),
  map('Map'),
  vendors('Food & vendors');

  const FestivalFeature(this.label);
  final String label;

  /// Defaults agreed for Manafest 2027: plan-your-weekend content is public,
  /// day-of updates stay with ticket holders.
  FestivalFeatureSettings get defaultSettings => FestivalFeatureSettings(
    published: false,
    holdersOnly: this == FestivalFeature.updates,
  );
}

class FestivalFeatureSettings {
  const FestivalFeatureSettings({
    required this.published,
    required this.holdersOnly,
  });

  factory FestivalFeatureSettings.fromJson(
    dynamic value,
    FestivalFeature feature,
  ) {
    if (value is! Map) {
      return feature.defaultSettings;
    }
    return FestivalFeatureSettings(
      published: value['published'] == true,
      holdersOnly: value['visibility'] != 'public',
    );
  }

  final bool published;
  final bool holdersOnly;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'published': published,
    'visibility': holdersOnly ? 'holders' : 'public',
  };

  FestivalFeatureSettings copyWith({bool? published, bool? holdersOnly}) =>
      FestivalFeatureSettings(
        published: published ?? this.published,
        holdersOnly: holdersOnly ?? this.holdersOnly,
      );
}

enum FestivalStatus {
  /// Only admins can see it while content is being prepared.
  draft,

  /// Visible to holders, followers and previewers until [Festival.archiveAt].
  live,

  /// Hidden for everyone but admins.
  archived;

  static FestivalStatus parse(dynamic value) => FestivalStatus.values
      .firstWhere((s) => s.name == value, orElse: () => FestivalStatus.draft);
}

/// How long the festival tab stays after the last night.
const Duration festivalArchiveDelay = Duration(days: 14);

class Festival {
  const Festival({
    required this.id,
    required this.name,
    required this.shortName,
    required this.slug,
    required this.tagline,
    required this.status,
    required this.eventIds,
    required this.startAt,
    required this.endAt,
    required this.archiveAt,
    required this.locationLabel,
    required this.ticketUrl,
    required this.accentColor,
    required this.heroImageUrl,
    this.mapImageUrl = '',
    this.satelliteImageUrl = '',
    this.mapAspect = 0,
    this.directionsUrl = '',
    this.mapBounds,
    required this.features,
  });

  factory Festival.fromSnapshot(DocumentSnapshot<Map<String, dynamic>> doc) =>
      Festival.fromJson(doc.id, doc.data() ?? <String, dynamic>{});

  factory Festival.fromJson(String id, Map<String, dynamic> data) {
    final Map<dynamic, dynamic> rawFeatures = data['features'] is Map
        ? data['features'] as Map
        : const {};
    final DateTime? endAt = parseFestivalTime(data['endAt']);
    return Festival(
      id: id,
      name: _string(data['name'], fallback: 'Festival'),
      shortName: _string(
        data['shortName'],
        fallback: _string(data['name'], fallback: 'Fest'),
      ),
      slug: _string(data['slug'], fallback: id),
      tagline: _string(data['tagline']),
      status: FestivalStatus.parse(data['status']),
      eventIds: (data['eventIds'] is List ? data['eventIds'] as List : const [])
          .whereType<String>()
          .toList(growable: false),
      startAt: parseFestivalTime(data['startAt']),
      endAt: endAt,
      archiveAt:
          parseFestivalTime(data['archiveAt']) ??
          endAt?.add(festivalArchiveDelay),
      locationLabel: _string(data['locationLabel']),
      ticketUrl: _string(data['ticketUrl']),
      accentColor: parseFestivalColor(data['accentColor']),
      heroImageUrl: _string(data['heroImageUrl']),
      mapImageUrl: _string(data['mapImageUrl']),
      satelliteImageUrl: _string(data['satelliteImageUrl']),
      mapAspect: data['mapAspect'] is num
          ? (data['mapAspect'] as num).toDouble()
          : 0,
      directionsUrl: _string(data['directionsUrl']),
      mapBounds: FestivalMapBounds.fromJson(data['mapBounds']),
      features: <FestivalFeature, FestivalFeatureSettings>{
        for (final FestivalFeature f in FestivalFeature.values)
          f: FestivalFeatureSettings.fromJson(rawFeatures[f.name], f),
      },
    );
  }

  final String id;
  final String name;
  final String shortName;
  final String slug;
  final String tagline;
  final FestivalStatus status;
  final List<String> eventIds;
  final DateTime? startAt;
  final DateTime? endAt;
  final DateTime? archiveAt;
  final String locationLabel;
  final String ticketUrl;
  final Color accentColor;
  final String heroImageUrl;

  /// Illustrated site map. Empty shows the built-in placeholder art.
  final String mapImageUrl;

  /// Satellite photo of the site, the map's default base layer. The drawn
  /// map ([mapImageUrl]) can be toggled over it, so both must cover the
  /// same area.
  final String satelliteImageUrl;

  /// Width / height of the map's base image, saved at upload (0 = unknown).
  /// The web can show cross-origin images without reading their pixels, so
  /// the shape can't always be measured in the browser.
  final double mapAspect;

  /// Google Maps (or similar) link for getting to the venue.
  final String directionsUrl;

  /// Where the satellite photo's corners sit on Earth, for "you are here".
  final FestivalMapBounds? mapBounds;
  final Map<FestivalFeature, FestivalFeatureSettings> features;

  FestivalFeatureSettings feature(FestivalFeature f) =>
      features[f] ?? f.defaultSettings;

  /// Live and not yet past its archive date.
  bool isVisibleAt(DateTime now) =>
      status == FestivalStatus.live &&
      (archiveAt == null || now.isBefore(archiveAt!));

  bool isHappeningAt(DateTime now) =>
      startAt != null &&
      endAt != null &&
      !now.isBefore(startAt!) &&
      now.isBefore(endAt!);

  bool hasEndedAt(DateTime now) => endAt != null && !now.isBefore(endAt!);

  /// Links a Pluto event (as shown on the home screen) to this festival.
  bool coversEvent(String eventId) {
    final String bare = eventId.startsWith('native-')
        ? eventId.substring('native-'.length)
        : eventId;
    return eventIds.contains(bare) || eventIds.contains(eventId);
  }
}

/// What a person can do with a festival hub.
enum FestivalAccessLevel {
  /// Browses public features; sees "Get tickets".
  preview,

  /// Holds a ticket or was granted access by an admin.
  holder,

  /// Sees drafts and unpublished content.
  admin;

  bool get isHolder => this != FestivalAccessLevel.preview;
}

class FestivalStage {
  const FestivalStage({
    required this.id,
    required this.name,
    required this.color,
    required this.sortOrder,
  });

  factory FestivalStage.fromSnapshot(
    DocumentSnapshot<Map<String, dynamic>> doc,
  ) {
    final Map<String, dynamic> data = doc.data() ?? <String, dynamic>{};
    return FestivalStage(
      id: doc.id,
      name: _string(data['name'], fallback: 'Stage'),
      color: parseFestivalColor(data['color']),
      sortOrder: _int(data['sortOrder']),
    );
  }

  final String id;
  final String name;
  final Color color;
  final int sortOrder;
}

class FestivalArtist {
  const FestivalArtist({
    required this.id,
    required this.name,
    required this.genres,
    required this.bio,
    required this.imageUrl,
    required this.links,
    required this.isPublished,
    required this.sortOrder,
  });

  factory FestivalArtist.fromSnapshot(
    DocumentSnapshot<Map<String, dynamic>> doc,
  ) {
    final Map<String, dynamic> data = doc.data() ?? <String, dynamic>{};
    return FestivalArtist(
      id: doc.id,
      name: _string(data['name'], fallback: 'Artist'),
      genres: _string(data['genres']),
      bio: _string(data['bio']),
      imageUrl: _string(data['imageUrl']),
      links: _links(data['links']),
      isPublished: data['isPublished'] == true,
      sortOrder: _int(data['sortOrder']),
    );
  }

  final String id;
  final String name;
  final String genres;
  final String bio;
  final String imageUrl;
  final List<FestivalLink> links;
  final bool isPublished;
  final int sortOrder;
}

class FestivalLink {
  const FestivalLink({required this.label, required this.url});
  final String label;
  final String url;

  Map<String, String> toJson() => <String, String>{'label': label, 'url': url};
}

class FestivalSet {
  const FestivalSet({
    required this.id,
    required this.title,
    required this.artistIds,
    required this.stageId,
    required this.startAt,
    required this.endAt,
    required this.notes,
    required this.isPublished,
  });

  factory FestivalSet.fromSnapshot(DocumentSnapshot<Map<String, dynamic>> doc) {
    final Map<String, dynamic> data = doc.data() ?? <String, dynamic>{};
    return FestivalSet(
      id: doc.id,
      title: _string(data['title']),
      artistIds: (data['artistIds'] is List ? data['artistIds'] as List : [])
          .whereType<String>()
          .toList(growable: false),
      stageId: _string(data['stageId']),
      startAt: parseFestivalTime(data['startAt']),
      endAt: parseFestivalTime(data['endAt']),
      notes: _string(data['notes']),
      isPublished: data['isPublished'] == true,
    );
  }

  final String id;
  final String title;
  final List<String> artistIds;
  final String stageId;
  final DateTime? startAt;
  final DateTime? endAt;
  final String notes;
  final bool isPublished;
}

enum FestivalInfoCategory {
  essentials('Essentials', Icons.info_outline),
  gettingThere('Getting there', Icons.navigation_outlined),
  camping('Camping', Icons.cabin_outlined),
  rules('Rules', Icons.rule),
  principles('Principles', Icons.handshake_outlined),
  experiences('Things to do', Icons.auto_awesome_outlined),
  safety('Safety and care', Icons.health_and_safety_outlined),
  faq('FAQ', Icons.help_outline);

  const FestivalInfoCategory(this.label, this.icon);
  final String label;
  final IconData icon;

  static FestivalInfoCategory parse(dynamic value) =>
      FestivalInfoCategory.values.firstWhere(
        (c) => c.name == value,
        orElse: () => FestivalInfoCategory.essentials,
      );
}

class FestivalInfoSection {
  const FestivalInfoSection({
    required this.id,
    required this.title,
    required this.body,
    required this.category,
    required this.holdersOnly,
    required this.isPublished,
    required this.sortOrder,
  });

  factory FestivalInfoSection.fromSnapshot(
    DocumentSnapshot<Map<String, dynamic>> doc,
  ) {
    final Map<String, dynamic> data = doc.data() ?? <String, dynamic>{};
    return FestivalInfoSection(
      id: doc.id,
      title: _string(data['title'], fallback: 'Untitled'),
      body: _string(data['body']),
      category: FestivalInfoCategory.parse(data['category']),
      holdersOnly: data['holdersOnly'] == true,
      isPublished: data['isPublished'] == true,
      sortOrder: _int(data['sortOrder']),
    );
  }

  final String id;
  final String title;
  final String body;
  final FestivalInfoCategory category;
  final bool holdersOnly;
  final bool isPublished;
  final int sortOrder;

  bool matches(String query) {
    final String q = query.trim().toLowerCase();
    return q.isEmpty ||
        title.toLowerCase().contains(q) ||
        body.toLowerCase().contains(q) ||
        category.label.toLowerCase().contains(q);
  }
}

class FestivalUpdate {
  const FestivalUpdate({
    required this.id,
    required this.title,
    required this.body,
    required this.isUrgent,
    required this.isPinned,
    required this.isPublished,
    required this.publishedAt,
    this.sendPush = false,
    this.pushSentAt,
    this.pushRecipients,
  });

  factory FestivalUpdate.fromSnapshot(
    DocumentSnapshot<Map<String, dynamic>> doc,
  ) {
    final Map<String, dynamic> data = doc.data() ?? <String, dynamic>{};
    return FestivalUpdate(
      id: doc.id,
      title: _string(data['title'], fallback: 'Update'),
      body: _string(data['body']),
      isUrgent: data['isUrgent'] == true,
      isPinned: data['isPinned'] == true,
      isPublished: data['isPublished'] == true,
      publishedAt: parseFestivalTime(data['publishedAt']),
      sendPush: data['sendPush'] == true,
      pushSentAt: parseFestivalTime(data['pushSentAt']),
      pushRecipients: data['pushRecipients'] is num
          ? (data['pushRecipients'] as num).toInt()
          : null,
    );
  }

  final String id;
  final String title;
  final String body;
  final bool isUrgent;
  final bool isPinned;
  final bool isPublished;
  final DateTime? publishedAt;

  /// Admin asked for a push notification when this is published.
  final bool sendPush;

  /// Set by the server once the push went out (never sent twice).
  final DateTime? pushSentAt;
  final int? pushRecipients;

  /// Pinned first, then newest first.
  static int compare(FestivalUpdate a, FestivalUpdate b) {
    if (a.isPinned != b.isPinned) return a.isPinned ? -1 : 1;
    final DateTime epoch = DateTime.fromMillisecondsSinceEpoch(0);
    return (b.publishedAt ?? epoch).compareTo(a.publishedAt ?? epoch);
  }
}

DateTime? parseFestivalTime(dynamic value) {
  if (value is Timestamp) return value.toDate();
  if (value is DateTime) return value;
  if (value is String) return DateTime.tryParse(value);
  return null;
}

/// Accepts "#RRGGBB" strings; anything else falls back to Pluto orange.
Color parseFestivalColor(dynamic value) {
  if (value is String) {
    final String hex = value.trim().replaceFirst('#', '');
    if (RegExp(r'^[0-9a-fA-F]{6}$').hasMatch(hex)) {
      return Color(int.parse('FF$hex', radix: 16));
    }
  }
  return const Color(0xFFFFB45C);
}

String festivalColorHex(Color color) {
  final int rgb = color.toARGB32() & 0xFFFFFF;
  return '#${rgb.toRadixString(16).padLeft(6, '0').toUpperCase()}';
}

String _string(dynamic value, {String fallback = ''}) {
  final String text = value is String ? value.trim() : '';
  return text.isEmpty ? fallback : text;
}

int _int(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  if (value is String) return int.tryParse(value) ?? 0;
  return 0;
}

List<FestivalLink> _links(dynamic value) {
  if (value is! List) return const <FestivalLink>[];
  return value
      .whereType<Map>()
      .map(
        (m) => FestivalLink(
          label: _string(m['label'], fallback: 'Link'),
          url: _string(m['url']),
        ),
      )
      .where((l) => l.url.isNotEmpty)
      .toList(growable: false);
}

/// What a site map pin marks. Order is the legend and filter order.
enum FestivalPinType {
  stage('Stages', Icons.speaker, Color(0xFFFFB45C)),
  entrance('Entrance', Icons.login, Color(0xFFD4B2FF)),
  camping('Camping', Icons.cabin, Color(0xFF8FD694)),
  water('Water', Icons.water_drop, Color(0xFF7CC7FF)),
  bathrooms('Bathrooms', Icons.wc, Color(0xFFB7C4FF)),
  medical('Medical', Icons.medical_services, Color(0xFFFF7A85)),
  food('Food', Icons.restaurant, Color(0xFFFFD166)),
  vendors('Vendors', Icons.storefront, Color(0xFFF7A8FF)),
  art('Art and flow', Icons.local_fire_department, Color(0xFFFF9F68)),
  parking('Parking', Icons.local_parking, Color(0xFFC5B8D3)),
  info('Info', Icons.info_outline, Color(0xFFB4F4CE));

  const FestivalPinType(this.label, this.icon, this.color);
  final String label;
  final IconData icon;
  final Color color;

  static FestivalPinType parse(dynamic value) => FestivalPinType.values
      .firstWhere((FestivalPinType t) => t.name == value, orElse: () => info);
}

class FestivalMapPin {
  const FestivalMapPin({
    required this.id,
    required this.title,
    required this.type,
    required this.x,
    required this.y,
    required this.description,
    required this.isPublished,
    required this.sortOrder,
  });

  factory FestivalMapPin.fromSnapshot(
    DocumentSnapshot<Map<String, dynamic>> doc,
  ) {
    final Map<String, dynamic> data = doc.data() ?? <String, dynamic>{};
    return FestivalMapPin(
      id: doc.id,
      title: _string(data['title'], fallback: 'Pin'),
      type: FestivalPinType.parse(data['type']),
      x: _fraction(data['x']),
      y: _fraction(data['y']),
      description: _string(data['description']),
      isPublished: data['isPublished'] == true,
      sortOrder: _int(data['sortOrder']),
    );
  }

  final String id;
  final String title;
  final FestivalPinType type;

  /// Position on the map as a fraction of its width and height (0 to 1).
  final double x;
  final double y;
  final String description;
  final bool isPublished;
  final int sortOrder;

  static int compare(FestivalMapPin a, FestivalMapPin b) =>
      a.type.index != b.type.index
      ? a.type.index.compareTo(b.type.index)
      : a.sortOrder != b.sortOrder
      ? a.sortOrder.compareTo(b.sortOrder)
      : a.title.compareTo(b.title);
}

double _fraction(dynamic value) =>
    value is num ? value.toDouble().clamp(0.0, 1.0) : 0.5;

enum FestivalVendorCategory {
  food('Food', Icons.restaurant),
  drink('Drinks', Icons.local_cafe_outlined),
  merch('Merch', Icons.checkroom),
  art('Art & crafts', Icons.palette_outlined),
  services('Services', Icons.handyman_outlined);

  const FestivalVendorCategory(this.label, this.icon);
  final String label;
  final IconData icon;

  static FestivalVendorCategory parse(dynamic value) =>
      FestivalVendorCategory.values.firstWhere(
        (FestivalVendorCategory c) => c.name == value,
        orElse: () => FestivalVendorCategory.food,
      );
}

/// A food truck, bar, merch table or other vendor on site.
class FestivalVendor {
  const FestivalVendor({
    required this.id,
    required this.name,
    required this.category,
    required this.description,
    required this.menu,
    required this.hours,
    required this.imageUrl,
    required this.mapPinId,
    required this.isPublished,
    required this.sortOrder,
    this.dietary = const <String>[],
  });

  factory FestivalVendor.fromSnapshot(
    DocumentSnapshot<Map<String, dynamic>> doc,
  ) {
    final Map<String, dynamic> data = doc.data() ?? <String, dynamic>{};
    return FestivalVendor(
      id: doc.id,
      name: _string(data['name'], fallback: 'Vendor'),
      category: FestivalVendorCategory.parse(data['category']),
      description: _string(data['description']),
      menu: _string(data['menu']),
      hours: _string(data['hours']),
      imageUrl: _string(data['imageUrl']),
      mapPinId: _string(data['mapPinId']),
      dietary: (data['dietary'] is List ? data['dietary'] as List : const [])
          .whereType<String>()
          .toList(growable: false),
      isPublished: data['isPublished'] == true,
      sortOrder: _int(data['sortOrder']),
    );
  }

  final String id;
  final String name;
  final FestivalVendorCategory category;
  final String description;

  /// One item per line, e.g. "Veggie burrito — \$12".
  final String menu;

  /// Free text, e.g. "Fri–Sun, noon to 2 AM".
  final String hours;
  final String imageUrl;

  /// The map pin that marks this vendor, if any.
  final String mapPinId;

  /// Tags such as "Vegan" or "Gluten-free".
  final List<String> dietary;
  final bool isPublished;
  final int sortOrder;

  List<String> get menuLines => menu
      .split('\n')
      .map((String line) => line.trim())
      .where((String line) => line.isNotEmpty)
      .toList(growable: false);

  static int compare(FestivalVendor a, FestivalVendor b) =>
      a.category.index != b.category.index
      ? a.category.index.compareTo(b.category.index)
      : a.sortOrder != b.sortOrder
      ? a.sortOrder.compareTo(b.sortOrder)
      : a.name.toLowerCase().compareTo(b.name.toLowerCase());
}

/// Dietary tags admins can pick for a vendor.
const List<String> festivalDietaryTags = <String>[
  'Vegetarian',
  'Vegan',
  'Gluten-free',
  'Dairy-free',
  'Nut-free',
];

/// The real-world edges of a north-up site map photo. Two corners are enough
/// to place a GPS fix on it; over a festival site the Earth is flat enough.
class FestivalMapBounds {
  const FestivalMapBounds({
    required this.north,
    required this.west,
    required this.south,
    required this.east,
  });

  /// Null unless all four edges are valid and in the right order.
  static FestivalMapBounds? fromJson(dynamic value) {
    if (value is! Map) return null;
    double? edge(String key) =>
        value[key] is num ? (value[key] as num).toDouble() : null;
    final double? north = edge('north'), south = edge('south');
    final double? east = edge('east'), west = edge('west');
    if (north == null || south == null || east == null || west == null) {
      return null;
    }
    return FestivalMapBounds.tryCreate(
      north: north,
      west: west,
      south: south,
      east: east,
    );
  }

  static FestivalMapBounds? tryCreate({
    required double north,
    required double west,
    required double south,
    required double east,
  }) {
    final bool valid =
        north <= 90 &&
        south >= -90 &&
        north > south &&
        west >= -180 &&
        east <= 180 &&
        east > west &&
        // A site, not a country: under about 50 km across.
        north - south < .5 &&
        east - west < .5;
    return valid
        ? FestivalMapBounds(north: north, west: west, south: south, east: east)
        : null;
  }

  final double north;
  final double west;
  final double south;
  final double east;

  Map<String, double> toJson() => <String, double>{
    'north': north,
    'west': west,
    'south': south,
    'east': east,
  };

  /// A position as fractions of the map's width and height (0 to 1 inside).
  ({double x, double y}) project(double latitude, double longitude) => (
    x: (longitude - west) / (east - west),
    y: (north - latitude) / (north - south),
  );

  /// Metres per map width, for drawing the GPS accuracy circle.
  double get widthMeters {
    const double metersPerDegree = 111320;
    final double midLat = (north + south) / 2 * math.pi / 180;
    return (east - west) * metersPerDegree * math.cos(midLat);
  }
}

/// Reads "35.6012, -82.5543" (as Google Maps copies it).
({double lat, double lng})? parseLatLng(String text) {
  final RegExpMatch? m = RegExp(
    r'^\s*\(?\s*(-?\d+(?:\.\d+)?)\s*,\s*(-?\d+(?:\.\d+)?)\s*\)?\s*$',
  ).firstMatch(text);
  if (m == null) return null;
  final double lat = double.parse(m.group(1)!);
  final double lng = double.parse(m.group(2)!);
  if (lat.abs() > 90 || lng.abs() > 180) return null;
  return (lat: lat, lng: lng);
}
