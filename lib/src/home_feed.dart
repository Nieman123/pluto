import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';

import '../current_events_repository.dart';
import '../user_profile_repository.dart';
import 'app_review_access.dart';
import 'festival/replay_stream.dart';
import 'ticket_access_store.dart';

/// Saved home data. The `pluto-account-` prefix means sign-out clears it.
String homeProfileCacheKey(String uid) => 'pluto-account-home-profile-v1:$uid';
String homeEventsCacheKey(String uid) => 'pluto-account-home-events-v1:$uid';
String homeHeroCacheKey(String festivalId) =>
    'pluto-account-home-hero-v1:$festivalId';

String? _read(String key) {
  try {
    return ticketAccessRead(key);
  } catch (_) {
    return null;
  }
}

void _write(String key, String value) {
  try {
    if (_read(key) == value) return;
    ticketAccessWrite(key, value).catchError((Object _) {});
  } catch (_) {/* A lost cache only costs a slower first paint. */}
}

/// The parts of a profile the home screen shows. The photo is left out to
/// keep the saved copy small.
Map<String, Object?> homeProfileToCache(UserProfile p) => <String, Object?>{
      'displayName': p.displayName,
      'pointsBalance': p.pointsBalance,
      'lifetimePoints': p.lifetimePoints,
      'eventsAttended': p.eventsAttended,
    };

UserProfile? homeProfileFromCache(String uid, String? raw) {
  if (raw == null || raw.isEmpty) return null;
  try {
    final Map<String, dynamic> data = jsonDecode(raw) as Map<String, dynamic>;
    int n(Object? v) => v is num ? v.toInt() : 0;
    return UserProfile(
      uid: uid,
      displayName: (data['displayName'] as String? ?? '').trim(),
      homeCity: '',
      favoriteGenre: '',
      bio: '',
      profileImageDataUrl: '',
      pointsBalance: n(data['pointsBalance']),
      lifetimePoints: n(data['lifetimePoints']),
      eventsAttended: n(data['eventsAttended']),
      createdAt: null,
      updatedAt: null,
    );
  } catch (_) {
    return null;
  }
}

/// Emits [cached] first (if any), then live values. Once something is on
/// screen, a failed refresh keeps it there instead of showing an error.
Stream<T> cachedThenLive<T>(T? cached, Stream<T> Function() live,
    void Function(T value) save) async* {
  var shown = cached != null;
  if (cached != null) yield cached;
  try {
    await for (final T value in live()) {
      save(value);
      shown = true;
      yield value;
    }
  } catch (error) {
    if (!shown) rethrow;
  }
}

/// Home screen data for the signed-in person, kept for the whole session so
/// returning to Home never starts from a skeleton, and saved on the device
/// so the next launch paints the last known values right away. Live updates
/// replace them as they arrive.
class HomeFeed {
  HomeFeed._(this.user);

  static HomeFeed? _current;

  static HomeFeed of(User user) {
    final HomeFeed? current = _current;
    if (current != null && current.user.uid == user.uid) return current;
    current?._close();
    return _current = HomeFeed._(user);
  }

  final User user;
  final UserProfileRepository _profiles = UserProfileRepository();
  late final CurrentEventsRepository _events = CurrentEventsRepository(
    tokenProvider: () => user.getIdToken(),
    reviewEnrollment: () =>
        AppReviewAccess(FirebaseFirestore.instance).isEnrolled(user.uid),
  );

  String get fallbackName {
    final String explicit = (user.displayName ?? '').trim();
    if (explicit.isNotEmpty) return explicit;
    final String email = (user.email ?? '').trim();
    final String local = email.contains('@') ? email.split('@').first.trim() : '';
    return local.isEmpty ? 'Member' : local;
  }

  late final ReplayStream<UserProfile?> profile = ReplayStream<UserProfile?>(
    cachedThenLive<UserProfile?>(
      homeProfileFromCache(user.uid, _read(homeProfileCacheKey(user.uid))),
      () async* {
        await _profiles.ensureProfileForUser(user);
        yield* _profiles.watchProfile(
            uid: user.uid, fallbackDisplayName: fallbackName);
      },
      (UserProfile? p) {
        if (p != null) {
          _write(homeProfileCacheKey(user.uid), jsonEncode(homeProfileToCache(p)));
        }
      },
    ),
  );

  late final ReplayStream<List<CurrentEvent>> events =
      ReplayStream<List<CurrentEvent>>(
    cachedThenLive<List<CurrentEvent>>(
      _cachedEvents(),
      () => _events.watchEvents(onlyActive: true),
      (_) {
        final List<Map<String, dynamic>>? feed = _events.lastFeed;
        if (feed != null) _write(homeEventsCacheKey(user.uid), jsonEncode(feed));
      },
    ),
  );

  List<CurrentEvent>? _cachedEvents() {
    final String? raw = _read(homeEventsCacheKey(user.uid));
    if (raw == null || raw.isEmpty) return null;
    try {
      return _events.eventsFromFeed(jsonDecode(raw) as List<dynamic>);
    } catch (_) {
      return null;
    }
  }

  void _close() {
    profile.close();
    events.close();
  }
}

/// Last hero image URL shown for a festival on Home, so the card paints its
/// art right away while the listing is checked in the background.
String? cachedHomeHero(String festivalId) => _read(homeHeroCacheKey(festivalId));
void rememberHomeHero(String festivalId, String url) =>
    _write(homeHeroCacheKey(festivalId), url);
