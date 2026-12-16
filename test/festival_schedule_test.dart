import 'dart:ui' show Color;

import 'package:flutter_test/flutter_test.dart';
import 'package:pluto/src/festival/festival_models.dart';
import 'package:pluto/src/festival/festival_schedule.dart';

FestivalSet _set(String id, String stage, DateTime start, [DateTime? end]) =>
    FestivalSet(
      id: id,
      title: id,
      artistIds: const <String>[],
      stageId: stage,
      startAt: start,
      endAt: end,
      notes: '',
      isPublished: true,
    );

void main() {
  final DateTime fri10pm = DateTime(2027, 9, 17, 22);
  final DateTime sat1am = DateTime(2027, 9, 18, 1);
  final DateTime sat8pm = DateTime(2027, 9, 18, 20);

  test('after-midnight sets stay on the night they belong to', () {
    final List<FestivalScheduleDay> days = groupSetsByDay(<FestivalSet>[
      _set('late', 'main', sat1am, sat1am.add(const Duration(hours: 1))),
      _set('open', 'main', fri10pm, sat1am),
      _set('sat', 'main', sat8pm),
      _set('tba', 'main', DateTime(2027)).copyWithoutStart(),
    ]);
    expect(days.map((d) => d.day), <DateTime>[
      DateTime(2027, 9, 17),
      DateTime(2027, 9, 18),
    ]);
    expect(days.first.sets.map((s) => s.id), <String>['open', 'late']);
    expect(festivalWeekday(days.first.day), 'Friday');
  });

  test('on now and up next per stage', () {
    final List<FestivalSet> sets = <FestivalSet>[
      _set('main1', 'main', fri10pm, sat1am),
      _set('main2', 'main', sat1am, sat1am.add(const Duration(hours: 2))),
      _set('ren1', 'renegade', DateTime(2027, 9, 17, 23)),
      _set('ren2', 'renegade', DateTime(2027, 9, 18, 0, 30)),
    ];
    final FestivalNowPlaying at1030 = nowPlaying(
      sets,
      DateTime(2027, 9, 17, 22, 30),
    );
    expect(at1030.onNow.map((s) => s.id), <String>['main1']);
    expect(at1030.upNext.map((s) => s.id), <String>['ren1', 'main2']);
    // A set without an end time is treated as one hour long.
    expect(isSetLive(sets[2], DateTime(2027, 9, 17, 23, 59)), isTrue);
    expect(isSetOver(sets[2], DateTime(2027, 9, 18, 0, 1)), isTrue);
  });

  test('clashes between starred sets', () {
    final List<(FestivalSet, FestivalSet)> clashes = findClashes(<FestivalSet>[
      _set('a', 'main', fri10pm, sat1am),
      _set('b', 'renegade', DateTime(2027, 9, 17, 23), sat1am),
      _set('c', 'main', sat1am),
    ]);
    expect(clashes.map((c) => '${c.$1.id}-${c.$2.id}'), <String>['a-b']);
  });

  test('labels', () {
    expect(festivalTimeLabel(DateTime(2027)), '12 AM');
    expect(festivalTimeLabel(DateTime(2027, 1, 1, 13, 5)), '1:05 PM');
    expect(
      festivalDateRange(DateTime(2027, 9, 17, 14), DateTime(2027, 9, 20, 12)),
      'Sep 17 – 20, 2027',
    );
    expect(festivalDateRange(null, null), 'Dates coming soon');
  });

  test('festival model parsing and visibility', () {
    final Festival festival = Festival.fromJson('mf27', <String, dynamic>{
      'name': 'Manafest 2027',
      'shortName': 'Manafest',
      'status': 'live',
      'eventIds': <String>['abc'],
      'endAt': DateTime(2027, 9, 20),
      'accentColor': '#7CE0B5',
      'features': <String, dynamic>{
        'lineup': <String, dynamic>{'published': true, 'visibility': 'public'},
      },
    });
    expect(festival.archiveAt, DateTime(2027, 10, 4));
    expect(festival.isVisibleAt(DateTime(2027, 10, 3)), isTrue);
    expect(festival.isVisibleAt(DateTime(2027, 10, 5)), isFalse);
    expect(festival.coversEvent('native-abc'), isTrue);
    expect(festival.coversEvent('native-zzz'), isFalse);
    expect(festival.feature(FestivalFeature.lineup).holdersOnly, isFalse);
    expect(festival.feature(FestivalFeature.updates).holdersOnly, isTrue);
    expect(festival.feature(FestivalFeature.map).published, isFalse);
    expect(festivalColorHex(festival.accentColor), '#7CE0B5');
    expect(parseFestivalColor('nope'), const Color(0xFFFFB45C));
  });
}

extension on FestivalSet {
  FestivalSet copyWithoutStart() => FestivalSet(
    id: id,
    title: title,
    artistIds: artistIds,
    stageId: stageId,
    startAt: null,
    endAt: null,
    notes: notes,
    isPublished: isPublished,
  );
}
