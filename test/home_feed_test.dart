import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pluto/src/home_feed.dart';
import 'package:pluto/src/ticket_session_cleanup.dart';
import 'package:pluto/user_profile_repository.dart';

UserProfile _profile(String name, int points) => UserProfile(
      uid: 'u1',
      displayName: name,
      homeCity: 'Asheville',
      favoriteGenre: '',
      bio: 'long bio',
      profileImageDataUrl: 'data:image/png;base64,AAAA',
      pointsBalance: points,
      lifetimePoints: points + 50,
      eventsAttended: 3,
      createdAt: null,
      updatedAt: null,
    );

void main() {
  test('saved home profile keeps name and points, not the photo', () {
    final UserProfile? restored = homeProfileFromCache(
        'u1', '{"displayName":"Nieman","pointsBalance":120,"lifetimePoints":300,"eventsAttended":2}');
    expect(restored!.displayName, 'Nieman');
    expect(restored.pointsBalance, 120);
    expect(restored.lifetimePoints, 300);
    expect(homeProfileToCache(_profile('A', 5)).containsKey('profileImageDataUrl'), isFalse);
    expect(homeProfileFromCache('u1', 'not json'), isNull);
  });

  test('cached value shows first, then live values replace it', () async {
    final List<int> saved = <int>[];
    final List<int> seen = await cachedThenLive<int>(
            1, () => Stream<int>.fromIterable(<int>[2, 3]), saved.add)
        .toList();
    expect(seen, <int>[1, 2, 3]);
    expect(saved, <int>[2, 3]);
  });

  test('a failed refresh keeps what is on screen; with nothing shown it errors', () async {
    final List<int> seen = await cachedThenLive<int>(
            1, () => Stream<int>.error(StateError('offline')), (_) {})
        .toList();
    expect(seen, <int>[1]);
    await expectLater(
        cachedThenLive<int>(null, () => Stream<int>.error(StateError('offline')), (_) {}),
        emitsError(isA<StateError>()));
  });

  test('signing out clears the saved home data', () {
    expect(
        attendeeKeysToRemoveOnSignOut(<String>[
          homeProfileCacheKey('u1'),
          homeEventsCacheKey('u1'),
          homeHeroCacheKey('f1'),
        ]).length,
        3);
  });
}
