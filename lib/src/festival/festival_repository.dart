import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';

import 'festival_models.dart';

/// Firestore access for festival hubs.
///
/// Layout:
///   festivals/{id}                    festival settings (public once live)
///   festivals/{id}/{artists|stages|sets|info|updates|mapPins}
///   festivalAccess/{id}_{uid}         ticket or manual unlock (server-managed)
///   festivalFollows/{id}_{uid}        previewers who pinned the tab
///   festivalFavorites/{id}_{uid}      "My schedule" stars
class FestivalRepository {
  FestivalRepository({FirebaseFirestore? firestore})
    : _firestore = firestore ?? FirebaseFirestore.instance;

  final FirebaseFirestore _firestore;

  CollectionReference<Map<String, dynamic>> get _festivals =>
      _firestore.collection('festivals');

  CollectionReference<Map<String, dynamic>> _content(
    String festivalId,
    String name,
  ) => _festivals.doc(festivalId).collection(name);

  static String memberDocId(String festivalId, String uid) =>
      '${festivalId}_$uid';

  // ---------------------------------------------------------------------------
  // Festivals

  Stream<List<Festival>> watchLiveFestivals() => _festivals
      .where('status', isEqualTo: FestivalStatus.live.name)
      .snapshots()
      .map(_festivalList);

  /// Admins see drafts and archived festivals too.
  Stream<List<Festival>> watchAllFestivals() =>
      _festivals.snapshots().map(_festivalList);

  Stream<Festival?> watchFestival(String festivalId) => _festivals
      .doc(festivalId)
      .snapshots()
      .map(
        (DocumentSnapshot<Map<String, dynamic>> doc) =>
            doc.exists ? Festival.fromSnapshot(doc) : null,
      );

  List<Festival> _festivalList(QuerySnapshot<Map<String, dynamic>> snap) {
    final List<Festival> list = snap.docs.map(Festival.fromSnapshot).toList();
    list.sort((Festival a, Festival b) {
      final DateTime far = DateTime(9999);
      return (a.startAt ?? far).compareTo(b.startAt ?? far);
    });
    return list;
  }

  Future<String> createFestival({required String name}) async {
    final String slug = slugify(name);
    final DocumentReference<Map<String, dynamic>> ref = _festivals.doc(slug);
    final DocumentSnapshot<Map<String, dynamic>> existing = await ref.get();
    final DocumentReference<Map<String, dynamic>> target = existing.exists
        ? _festivals.doc()
        : ref;
    await target.set(<String, dynamic>{
      'name': name.trim(),
      'shortName': name.trim().split(' ').first,
      'slug': existing.exists ? target.id : slug,
      'tagline': '',
      'status': FestivalStatus.draft.name,
      'eventIds': <String>[],
      'locationLabel': '',
      'ticketUrl': '',
      'accentColor': '#FFB45C',
      'heroImageUrl': '',
      'mapImageUrl': '',
      'satelliteImageUrl': '',
      'directionsUrl': '',
      'features': <String, dynamic>{
        for (final FestivalFeature f in FestivalFeature.values)
          f.name: f.defaultSettings.toJson(),
      },
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
    });
    return target.id;
  }

  Future<void> saveFestival(String festivalId, Map<String, dynamic> fields) {
    final Map<String, dynamic> payload = Map<String, dynamic>.of(fields);
    final dynamic endAt = payload['endAt'];
    if (endAt is DateTime) {
      payload['archiveAt'] = Timestamp.fromDate(
        endAt.add(festivalArchiveDelay),
      );
    }
    payload.updateAll(
      (String key, dynamic value) =>
          value is DateTime ? Timestamp.fromDate(value) : value,
    );
    payload['updatedAt'] = FieldValue.serverTimestamp();
    return _festivals.doc(festivalId).set(payload, SetOptions(merge: true));
  }

  Future<void> saveFeature(
    String festivalId,
    FestivalFeature feature,
    FestivalFeatureSettings settings,
  ) => _festivals.doc(festivalId).update(<String, dynamic>{
    'features.${feature.name}': settings.toJson(),
    'updatedAt': FieldValue.serverTimestamp(),
  });

  // ---------------------------------------------------------------------------
  // Membership

  Stream<Set<String>> watchAccessFestivalIds(String uid) => _firestore
      .collection('festivalAccess')
      .where('uid', isEqualTo: uid)
      .snapshots()
      .map(
        (QuerySnapshot<Map<String, dynamic>> snap) => snap.docs
            .map((doc) => doc.data()['festivalId'])
            .whereType<String>()
            .toSet(),
      );

  Stream<Set<String>> watchFollowedFestivalIds(String uid) => _firestore
      .collection('festivalFollows')
      .where('uid', isEqualTo: uid)
      .snapshots()
      .map(
        (QuerySnapshot<Map<String, dynamic>> snap) => snap.docs
            .map((doc) => doc.data()['festivalId'])
            .whereType<String>()
            .toSet(),
      );

  Future<void> setFollowing(String festivalId, String uid, bool follow) {
    final DocumentReference<Map<String, dynamic>> ref = _firestore
        .collection('festivalFollows')
        .doc(memberDocId(festivalId, uid));
    if (!follow) return ref.delete();
    return ref.set(<String, dynamic>{
      'uid': uid,
      'festivalId': festivalId,
      'createdAt': FieldValue.serverTimestamp(),
    });
  }

  Stream<Set<String>> watchFavoriteSetIds(String festivalId, String uid) =>
      _firestore
          .collection('festivalFavorites')
          .doc(memberDocId(festivalId, uid))
          .snapshots()
          .map(
            (DocumentSnapshot<Map<String, dynamic>> doc) =>
                ((doc.data()?['setIds'] as List?) ?? const <dynamic>[])
                    .whereType<String>()
                    .toSet(),
          );

  Future<void> saveFavoriteSetIds(
    String festivalId,
    String uid,
    Set<String> setIds,
  ) {
    return _firestore
        .collection('festivalFavorites')
        .doc(memberDocId(festivalId, uid))
        .set(<String, dynamic>{
          'uid': uid,
          'festivalId': festivalId,
          'setIds': setIds.take(300).toList(),
          'updatedAt': FieldValue.serverTimestamp(),
        });
  }

  /// Admin: unlock the hub for crew, artists and volunteers without a ticket.
  Future<void> grantManualAccess(String festivalId, String uid) async {
    final DocumentReference<Map<String, dynamic>> ref = _firestore
        .collection('festivalAccess')
        .doc(memberDocId(festivalId, uid));
    await _firestore.runTransaction((Transaction tx) async {
      final Map<String, dynamic> sources = Map<String, dynamic>.of(
        ((await tx.get(ref)).data()?['sources'] as Map?)
                ?.cast<String, dynamic>() ??
            <String, dynamic>{},
      );
      sources['manual'] = true;
      tx.set(ref, <String, dynamic>{
        'uid': uid,
        'festivalId': festivalId,
        'sources': sources,
        'updatedAt': FieldValue.serverTimestamp(),
      });
    });
  }

  Future<void> revokeManualAccess(String festivalId, String uid) async {
    final DocumentReference<Map<String, dynamic>> ref = _firestore
        .collection('festivalAccess')
        .doc(memberDocId(festivalId, uid));
    await _firestore.runTransaction((Transaction tx) async {
      final Map<String, dynamic>? data = (await tx.get(ref)).data();
      if (data == null) return;
      final Map<String, dynamic> sources = Map<String, dynamic>.of(
        (data['sources'] as Map?)?.cast<String, dynamic>() ??
            <String, dynamic>{},
      )..remove('manual');
      if (sources.values.any((dynamic v) => v == true)) {
        tx.update(ref, <String, dynamic>{
          'sources': sources,
          'updatedAt': FieldValue.serverTimestamp(),
        });
      } else {
        tx.delete(ref);
      }
    });
  }

  Stream<List<String>> watchManualAccessUids(String festivalId) => _firestore
      .collection('festivalAccess')
      .where('festivalId', isEqualTo: festivalId)
      .where('sources.manual', isEqualTo: true)
      .snapshots()
      .map(
        (snap) => snap.docs
            .map((doc) => doc.data()['uid'])
            .whereType<String>()
            .toList(),
      );

  // ---------------------------------------------------------------------------
  // Content. Non-admin queries must carry the same filters the rules check.

  Query<Map<String, dynamic>> _published(
    String festivalId,
    String name, {
    required bool includeDrafts,
  }) {
    final CollectionReference<Map<String, dynamic>> ref = _content(
      festivalId,
      name,
    );
    return includeDrafts ? ref : ref.where('isPublished', isEqualTo: true);
  }

  Stream<List<FestivalStage>> watchStages(String festivalId) =>
      _content(festivalId, 'stages').snapshots().map((snap) {
        final List<FestivalStage> list = snap.docs
            .map(FestivalStage.fromSnapshot)
            .toList();
        list.sort(
          (a, b) => a.sortOrder != b.sortOrder
              ? a.sortOrder.compareTo(b.sortOrder)
              : a.name.compareTo(b.name),
        );
        return list;
      });

  Stream<List<FestivalArtist>> watchArtists(
    String festivalId, {
    required bool includeDrafts,
  }) => _published(festivalId, 'artists', includeDrafts: includeDrafts)
      .snapshots()
      .map((snap) {
        final List<FestivalArtist> list = snap.docs
            .map(FestivalArtist.fromSnapshot)
            .toList();
        list.sort(
          (a, b) => a.sortOrder != b.sortOrder
              ? a.sortOrder.compareTo(b.sortOrder)
              : a.name.toLowerCase().compareTo(b.name.toLowerCase()),
        );
        return list;
      });

  Stream<List<FestivalSet>> watchSets(
    String festivalId, {
    required bool includeDrafts,
  }) => _published(festivalId, 'sets', includeDrafts: includeDrafts)
      .snapshots()
      .map((snap) {
        final List<FestivalSet> list = snap.docs
            .map(FestivalSet.fromSnapshot)
            .toList();
        final DateTime far = DateTime(9999);
        list.sort((a, b) => (a.startAt ?? far).compareTo(b.startAt ?? far));
        return list;
      });

  /// Previewers only query public sections; holders and admins see all.
  Stream<List<FestivalInfoSection>> watchInfo(
    String festivalId, {
    required FestivalAccessLevel access,
  }) {
    Query<Map<String, dynamic>> query = _published(
      festivalId,
      'info',
      includeDrafts: access == FestivalAccessLevel.admin,
    );
    if (access == FestivalAccessLevel.preview) {
      query = query.where('holdersOnly', isEqualTo: false);
    }
    return query.snapshots().map((snap) {
      final List<FestivalInfoSection> list = snap.docs
          .map(FestivalInfoSection.fromSnapshot)
          .toList();
      list.sort(
        (a, b) => a.category.index != b.category.index
            ? a.category.index.compareTo(b.category.index)
            : a.sortOrder.compareTo(b.sortOrder),
      );
      return list;
    });
  }

  Stream<List<FestivalUpdate>> watchUpdates(
    String festivalId, {
    required bool includeDrafts,
  }) => _published(festivalId, 'updates', includeDrafts: includeDrafts)
      .snapshots()
      .map(
        (snap) =>
            snap.docs.map(FestivalUpdate.fromSnapshot).toList()
              ..sort(FestivalUpdate.compare),
      );

  Stream<List<FestivalMapPin>> watchMapPins(
    String festivalId, {
    required bool includeDrafts,
  }) => _published(festivalId, 'mapPins', includeDrafts: includeDrafts)
      .snapshots()
      .map(
        (snap) =>
            snap.docs.map(FestivalMapPin.fromSnapshot).toList()
              ..sort(FestivalMapPin.compare),
      );

  Stream<List<FestivalVendor>> watchVendors(
    String festivalId, {
    required bool includeDrafts,
  }) => _published(festivalId, 'vendors', includeDrafts: includeDrafts)
      .snapshots()
      .map(
        (snap) =>
            snap.docs.map(FestivalVendor.fromSnapshot).toList()
              ..sort(FestivalVendor.compare),
      );

  Future<String> saveContent(
    String festivalId,
    String collection,
    String? id,
    Map<String, dynamic> fields,
  ) async {
    final CollectionReference<Map<String, dynamic>> ref = _content(
      festivalId,
      collection,
    );
    final DocumentReference<Map<String, dynamic>> doc = id == null || id.isEmpty
        ? ref.doc()
        : ref.doc(id);
    final Map<String, dynamic> payload = fields.map(
      (String key, dynamic value) => MapEntry<String, dynamic>(
        key,
        value is DateTime ? Timestamp.fromDate(value) : value,
      ),
    );
    payload['updatedAt'] = FieldValue.serverTimestamp();
    if (id == null || id.isEmpty) {
      payload['createdAt'] = FieldValue.serverTimestamp();
    }
    await doc.set(payload, SetOptions(merge: true));
    return doc.id;
  }

  Future<void> deleteContent(String festivalId, String collection, String id) =>
      _content(festivalId, collection).doc(id).delete();

  /// Adds content in one batch (used by the starter-content import).
  Future<void> addContentBatch(
    String festivalId,
    String collection,
    List<Map<String, dynamic>> items,
  ) async {
    final WriteBatch batch = _firestore.batch();
    for (final Map<String, dynamic> item in items) {
      batch.set(_content(festivalId, collection).doc(), <String, dynamic>{
        ...item,
        'createdAt': FieldValue.serverTimestamp(),
        'updatedAt': FieldValue.serverTimestamp(),
      });
    }
    await batch.commit();
  }

  /// Reads the pre-2027 single-festival artist list so admins can carry it over.
  Future<List<Map<String, dynamic>>> legacyManaFestArtists() async {
    final QuerySnapshot<Map<String, dynamic>> snap = await _firestore
        .collection('manaFestArtists')
        .get();
    return snap.docs.map((doc) => doc.data()).toList();
  }
}

String slugify(String value) {
  final String slug = value
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9]+'), '-')
      .replaceAll(RegExp(r'^-+|-+$'), '');
  return slug.isEmpty ? 'festival' : slug;
}
