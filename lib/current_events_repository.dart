import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:http/http.dart' as http;
import 'src/native_environment.dart';

class CurrentEvent {
  CurrentEvent({
    required this.id,
    required this.title,
    required this.details,
    required this.ticketUrl,
    required this.flyerDataUrl,
    this.flyerImageUrl = '',
    this.flyerStoragePath = '',
    this.registrationMode = 'tickets',
    this.doorPrice = 0,
    this.admissionNotes = '',
    this.demo = false,
    this.startAt,
    this.endAt,
    required this.isActive,
    required this.sortOrder,
    required this.createdAt,
    required this.updatedAt,
  });

  factory CurrentEvent.fromSnapshot(
    DocumentSnapshot<Map<String, dynamic>> snapshot,
  ) {
    return CurrentEvent.fromData(
        snapshot.id, snapshot.data() ?? <String, dynamic>{});
  }

  factory CurrentEvent.fromData(String id, Map<String, dynamic> data) {
    return CurrentEvent(
      id: id,
      title: (data['title'] as String? ?? '').trim(),
      details: (data['details'] as String? ?? '').trim(),
      ticketUrl: (data['ticketUrl'] as String? ?? '').trim(),
      flyerDataUrl: (data['flyerDataUrl'] as String? ?? '').trim(),
      flyerImageUrl: (data['flyerImageUrl'] as String? ?? '').trim(),
      flyerStoragePath: (data['flyerStoragePath'] as String? ?? '').trim(),
      registrationMode: data['registrationMode'] as String? ?? 'tickets',
      doorPrice: _parseInt(data['doorPrice']),
      admissionNotes: (data['admissionNotes'] as String? ?? '').trim(),
      demo: data['demo'] == true,
      startAt: _parseTimestamp(data['startAt']),
      endAt: _parseTimestamp(data['endAt']),
      isActive: data['isActive'] as bool? ?? true,
      sortOrder: _parseInt(data['sortOrder']),
      createdAt: _parseTimestamp(data['createdAt']),
      updatedAt: _parseTimestamp(data['updatedAt']),
    );
  }

  final String id;
  final String title;
  final String details;
  final String ticketUrl;
  final String flyerDataUrl;
  final String flyerImageUrl;
  final String flyerStoragePath;
  final String registrationMode;
  final int doorPrice;
  final String admissionNotes;
  final bool demo;
  final DateTime? startAt;
  final DateTime? endAt;
  final bool isActive;
  final int sortOrder;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  Uint8List? get flyerBytes => decodeFlyerDataUrl(flyerDataUrl);

  bool get isFree => registrationMode == 'free';
  bool get isDoor => registrationMode == 'door';
  bool get isWalkIn => isFree || isDoor;
  String get admissionLabel => isDoor
      ? '\$${(doorPrice / 100).toStringAsFixed(doorPrice % 100 == 0 ? 0 : 2)} at the door · No online sales'
      : isFree
          ? 'Free entry · No RSVP required'
          : '';
  bool isCurrentAt(DateTime now) =>
      isActive && (endAt == null || endAt!.isAfter(now));
  bool get isRsvp =>
      registrationMode == 'rsvp' || registrationMode == 'rsvp-approval';
  String get actionLabel => isWalkIn
      ? 'View event'
      : isRsvp
          ? 'RSVP'
          : 'Tickets';

  static int _parseInt(dynamic value) {
    if (value is int) {
      return value;
    }
    if (value is num) {
      return value.toInt();
    }
    if (value is String) {
      return int.tryParse(value) ?? 0;
    }
    return 0;
  }

  static DateTime? _parseTimestamp(dynamic value) {
    if (value is Timestamp) {
      return value.toDate();
    }
    if (value is String) return DateTime.tryParse(value);
    return null;
  }
}

extension CurrentEventX on CurrentEvent {
  bool get isLegacyManaFest => isManaFest && !id.startsWith('native-');

  bool get isManaFest {
    final String normalizedTitle =
        title.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');
    return normalizedTitle.startsWith('manafest');
  }
}

Uint8List? decodeFlyerDataUrl(String dataUrl) {
  if (dataUrl.isEmpty) {
    return null;
  }

  final int commaIndex = dataUrl.indexOf(',');
  final String encoded =
      commaIndex >= 0 ? dataUrl.substring(commaIndex + 1) : dataUrl;

  try {
    return base64Decode(encoded);
  } catch (_) {
    return null;
  }
}

class CurrentEventsRepository {
  CurrentEventsRepository({
    FirebaseFirestore? firestore,
    http.Client? client,
    this._baseUri,
    DateTime Function()? now,
    this._tokenProvider,
    this._reviewEnrollment,
    this.refreshInterval = const Duration(minutes: 1),
  }) : _providedFirestore = firestore,
       _get = client?.get ?? http.get,
       _now = now ?? DateTime.now;

  final Future<String?> Function()? _tokenProvider;
  final Future<bool> Function()? _reviewEnrollment;
  bool? _enrolled;

  final FirebaseFirestore? _providedFirestore;
  FirebaseFirestore get _firestore =>
      _providedFirestore ?? FirebaseFirestore.instance;
  final Future<http.Response> Function(Uri, {Map<String, String>? headers})
      _get;
  final Uri? _baseUri;
  final DateTime Function() _now;
  final Duration refreshInterval;

  /// The raw event list from the last successful feed load, so the home
  /// screen can save it and show it instantly next launch.
  List<Map<String, dynamic>>? lastFeed;

  /// Rebuilds events from a saved feed, dropping any that have ended.
  List<CurrentEvent> eventsFromFeed(List<dynamic> feed) {
    final events = feed
        .map((raw) {
          final value = Map<String, dynamic>.from(raw as Map);
          return CurrentEvent.fromData(value['id'] as String, value);
        })
        .where((event) => event.isCurrentAt(_now()))
        .toList();
    events.sort(_sortEvents);
    return events;
  }

  Future<List<CurrentEvent>> loadActiveEvents() async {
    final tokenProvider = _tokenProvider;
    final privateFeed = tokenProvider != null &&
        (_enrolled ??= await _reviewEnrollment?.call() ?? true);
    final token = privateFeed ? await tokenProvider() : null;
    if (privateFeed && token == null) {
      throw StateError('Sign in again to load upcoming events.');
    }
    final base = _baseUri ?? ticketingBaseUri();
    final legacyFeed = base.resolve('/tickets/api/public/events');
    const timeout = Duration(seconds: 20);
    var response = await _get(
            privateFeed
                ? legacyFeed
                : base.resolve('/tickets/api/public/event-feed'),
            headers: token == null ? null : {'Authorization': 'Bearer $token'})
        .timeout(timeout);
    if (!privateFeed && [404, 405].contains(response.statusCode)) {
      response = await _get(legacyFeed).timeout(timeout);
    }
    if (response.statusCode != 200)
      throw StateError('Upcoming events could not be loaded.');
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    lastFeed = (data['events'] as List)
        .map((raw) => Map<String, dynamic>.from(raw as Map))
        .toList();
    final events = (data['events'] as List)
        .map((raw) {
          final value = Map<String, dynamic>.from(raw as Map);
          return CurrentEvent.fromData(value['id'] as String, value);
        })
        .where((event) => event.isCurrentAt(_now()))
        .toList();
    events.sort(_sortEvents);
    return events;
  }

  Stream<List<CurrentEvent>> _watchActiveEvents() {
    return Stream<List<CurrentEvent>>.multi((controller) {
      var active = true, loading = false;
      Future<void> refresh() async {
        if (!active || loading) return;
        loading = true;
        try {
          final events = await loadActiveEvents();
          if (active) controller.add(events);
        } catch (error, stack) {
          if (active) controller.addError(error, stack);
        } finally {
          loading = false;
        }
      }

      final timer = Timer.periodic(refreshInterval, (_) => refresh());
      controller.onCancel = () {
        active = false;
        timer.cancel();
      };
      unawaited(refresh());
    });
  }

  CollectionReference<Map<String, dynamic>> get _currentEventsCollection =>
      _firestore.collection('currentEvents');

  Stream<List<CurrentEvent>> watchEvents({required bool onlyActive}) {
    if (onlyActive) return _watchActiveEvents();
    return _currentEventsCollection
        .snapshots()
        .map((QuerySnapshot<Map<String, dynamic>> snapshot) {
      final List<CurrentEvent> allEvents =
          snapshot.docs.map(CurrentEvent.fromSnapshot).toList();
      allEvents.sort(_sortEvents);
      return allEvents;
    });
  }

  Future<bool> isAdminUser(String uid) async {
    final DocumentSnapshot<Map<String, dynamic>> snapshot =
        await _firestore.collection('adminUsers').doc(uid).get();
    return snapshot.exists;
  }

  static int _sortEvents(CurrentEvent a, CurrentEvent b) {
    final int bySortOrder = a.sortOrder.compareTo(b.sortOrder);
    if (bySortOrder != 0) {
      return bySortOrder;
    }
    if (a.startAt != null && b.startAt == null) return -1;
    if (a.startAt == null && b.startAt != null) return 1;
    if (a.startAt != null && b.startAt != null)
      return a.startAt!.compareTo(b.startAt!);

    final DateTime aDate =
        a.updatedAt ?? a.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
    final DateTime bDate =
        b.updatedAt ?? b.createdAt ?? DateTime.fromMillisecondsSinceEpoch(0);
    return bDate.compareTo(aDate);
  }
}
