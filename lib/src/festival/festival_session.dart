import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

import 'festival_models.dart';
import 'festival_repository.dart';

/// One festival as the signed-in person relates to it.
class FestivalEntry {
  const FestivalEntry({
    required this.festival,
    required this.access,
    required this.isFollowing,
  });

  final Festival festival;
  final FestivalAccessLevel access;
  final bool isFollowing;

  /// Ticket holders get the tab automatically; previewers pin it by following.
  bool get pinnedToNav => access.isHolder || isFollowing;
}

class FestivalSessionState {
  const FestivalSessionState({
    required this.uid,
    required this.entries,
    required this.isLoaded,
  });

  static const FestivalSessionState empty = FestivalSessionState(
    uid: null,
    entries: <FestivalEntry>[],
    isLoaded: false,
  );

  final String? uid;
  final List<FestivalEntry> entries;
  final bool isLoaded;

  List<FestivalEntry> get navEntries =>
      entries.where((FestivalEntry e) => e.pinnedToNav).toList(growable: false);

  FestivalEntry? bySlug(String slug) {
    for (final FestivalEntry entry in entries) {
      if (entry.festival.slug == slug || entry.festival.id == slug) {
        return entry;
      }
    }
    return null;
  }

  FestivalEntry? forEvent(String eventId) {
    for (final FestivalEntry entry in entries) {
      if (entry.festival.coversEvent(eventId)) return entry;
    }
    return null;
  }
}

/// App-wide festival state: which festivals are live, which ones the person
/// holds tickets to or follows, and whether they are an admin.
class FestivalSession extends ValueNotifier<FestivalSessionState> {
  FestivalSession._() : super(FestivalSessionState.empty) {
    // Widget tests run without Firebase; stay empty instead of crashing.
    if (Firebase.apps.isEmpty) return;
    _authSubscription = FirebaseAuth.instance.authStateChanges().listen(
      _bindUser,
    );
  }

  static FestivalSession? _instance;
  static FestivalSession get instance => _instance ??= FestivalSession._();

  late final FestivalRepository _repository = FestivalRepository();
  StreamSubscription<User?>? _authSubscription;
  final List<StreamSubscription<dynamic>> _subscriptions =
      <StreamSubscription<dynamic>>[];

  List<Festival> _festivals = const <Festival>[];
  Set<String> _accessIds = const <String>{};
  Set<String> _followIds = const <String>{};
  bool _isAdmin = false;
  bool _festivalsLoaded = false;
  String? _uid;

  FestivalRepository get repository => _repository;

  void _bindUser(User? user) {
    for (final StreamSubscription<dynamic> s in _subscriptions) {
      s.cancel();
    }
    _subscriptions.clear();
    _uid = user?.uid;
    _accessIds = const <String>{};
    _followIds = const <String>{};
    _isAdmin = false;
    _festivalsLoaded = false;
    _festivalSubscription?.cancel();
    _festivalSubscription = null;
    _festivalStreamIsAdmin = null;

    if (user == null) {
      _listenToFestivals(admin: false);
      _publish();
      return;
    }
    _subscriptions.add(
      FirebaseFirestore.instance
          .collection('adminUsers')
          .doc(user.uid)
          .snapshots()
          .listen(
            (DocumentSnapshot<Map<String, dynamic>> doc) {
              _isAdmin = doc.exists;
              _listenToFestivals(admin: _isAdmin);
            },
            onError: (_) {
              _isAdmin = false;
              _listenToFestivals(admin: false);
            },
          ),
    );
    _subscriptions.add(
      _repository.watchAccessFestivalIds(user.uid).listen((Set<String> ids) {
        _accessIds = ids;
        _publish();
      }, onError: (_) {}),
    );
    _subscriptions.add(
      _repository.watchFollowedFestivalIds(user.uid).listen((Set<String> ids) {
        _followIds = ids;
        _publish();
      }, onError: (_) {}),
    );
  }

  StreamSubscription<List<Festival>>? _festivalSubscription;
  bool? _festivalStreamIsAdmin;

  void _listenToFestivals({required bool admin}) {
    if (_festivalSubscription != null && _festivalStreamIsAdmin == admin) {
      _publish();
      return;
    }
    _festivalStreamIsAdmin = admin;
    _festivalSubscription?.cancel();
    final Stream<List<Festival>> stream = admin
        ? _repository.watchAllFestivals()
        : _repository.watchLiveFestivals();
    _festivalSubscription = stream.listen(
      (List<Festival> festivals) {
        _festivals = festivals;
        _festivalsLoaded = true;
        _publish();
      },
      onError: (_) {
        _festivalsLoaded = true;
        _publish();
      },
    );
  }

  void _publish() {
    final DateTime now = DateTime.now();
    final List<FestivalEntry> entries = <FestivalEntry>[];
    for (final Festival festival in _festivals) {
      final FestivalAccessLevel access;
      if (_isAdmin) {
        if (festival.status == FestivalStatus.archived) continue;
        access = FestivalAccessLevel.admin;
      } else {
        if (!festival.isVisibleAt(now)) continue;
        access = _accessIds.contains(festival.id)
            ? FestivalAccessLevel.holder
            : FestivalAccessLevel.preview;
      }
      entries.add(
        FestivalEntry(
          festival: festival,
          access: access,
          isFollowing: _followIds.contains(festival.id),
        ),
      );
    }
    value = FestivalSessionState(
      uid: _uid,
      entries: entries,
      isLoaded: _festivalsLoaded,
    );
  }

  Future<void> setFollowing(Festival festival, bool follow) async {
    final String? uid = _uid;
    if (uid == null) return;
    await _repository.setFollowing(festival.id, uid, follow);
  }

  @override
  void dispose() {
    _authSubscription?.cancel();
    _festivalSubscription?.cancel();
    for (final StreamSubscription<dynamic> s in _subscriptions) {
      s.cancel();
    }
    super.dispose();
  }
}
