import 'package:flutter_test/flutter_test.dart';
import 'package:pluto/src/festival/festival_demo_content.dart';

void main() {
  test('demo schedule starts on the Thursday of festival week', () {
    // Friday Sept 17, 2027.
    final DateTime thursday = demoThursday(DateTime(2027, 9, 17, 14));
    expect(thursday, DateTime(2027, 9, 16));
    expect(demoThursday(DateTime(2027, 9, 16, 20)), DateTime(2027, 9, 16));
  });

  test('demo sets use known artists and stages, Thursday night to Sunday '
      'morning, without overlaps on a stage', () {
    final DateTime thursday = DateTime(2027, 9, 16);
    final Set<String> lineup = manaFestDemoLineup.toSet();
    expect(lineup.length, manaFestDemoLineup.length);
    const List<DemoSet> sets = manaFestDemoSchedule;
    for (final DemoSet set in sets) {
      expect(set.artists.every(lineup.contains), isTrue, reason: '$set');
      expect(set.stage, lessThan(manaFestDemoStages.length));
      expect(set.artists.isNotEmpty || set.title != null, isTrue);
    }
    final Set<String> booked = <String>{
      for (final DemoSet set in sets) ...set.artists,
    };
    expect(booked, lineup);
    for (int stage = 0; stage < manaFestDemoStages.length; stage++) {
      final List<DemoSet> onStage =
          sets.where((DemoSet s) => s.stage == stage).toList()..sort(
            (DemoSet a, DemoSet b) =>
                demoSetStart(thursday, a).compareTo(demoSetStart(thursday, b)),
          );
      for (int i = 1; i < onStage.length; i++) {
        final DateTime prevEnd = demoSetStart(
          thursday,
          onStage[i - 1],
        ).add(Duration(minutes: onStage[i - 1].minutes));
        expect(
          demoSetStart(thursday, onStage[i]).isBefore(prevEnd),
          isFalse,
          reason: 'stage $stage set $i overlaps',
        );
      }
    }
    final List<DateTime> starts = sets
        .map((DemoSet s) => demoSetStart(thursday, s))
        .toList();
    expect(
      starts.reduce((a, b) => a.isBefore(b) ? a : b).weekday,
      DateTime.thursday,
    );
    expect(
      starts.reduce((a, b) => a.isAfter(b) ? a : b).weekday,
      DateTime.sunday,
    );
  });

  test('older copy switches to Avalon', () {
    expect(
      toAvalon(
        'Navigate to Three Creeks Campground in Anderson, South '
        'Carolina. After turning into the campground area, park.',
      ),
      'Navigate to Avalon in Westminster, South Carolina. After turning into '
      'the venue, park.',
    );
    expect(
      toAvalon('Three Creeks Camp Anderson, SC'),
      'Avalon Westminster, SC',
    );
  });
}
