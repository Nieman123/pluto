import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pluto/src/festival/festival_map.dart';
import 'package:pluto/src/festival/festival_models.dart';
import 'package:pluto/src/festival/festival_schedule_grid.dart';

const List<FestivalStage> _stages = <FestivalStage>[
  FestivalStage(id: 'main', name: 'Main Stage', color: Colors.orange, sortOrder: 0),
  FestivalStage(id: 'grove', name: 'Grove Stage', color: Colors.teal, sortOrder: 10),
];

FestivalSet _set(String id, String stage, DateTime start, int minutes) =>
    FestivalSet(
      id: id,
      title: id,
      artistIds: const <String>[],
      stageId: stage,
      startAt: start,
      endAt: start.add(Duration(minutes: minutes)),
      notes: '',
      isPublished: true,
    );

void main() {
  final DateTime friday8pm = DateTime(2027, 9, 17, 20, 30);
  final List<FestivalSet> sets = <FestivalSet>[
    _set('Opener', 'main', friday8pm, 60),
    _set('Grove opener', 'grove', friday8pm.add(const Duration(minutes: 30)), 90),
    _set('Late', 'main', DateTime(2027, 9, 18, 1), 120),
    _set('Nowhere', 'missing', friday8pm, 60),
  ];

  test('grid runs from the earliest hour to past the last set', () {
    final FestivalGridLayout layout = FestivalGridLayout.of(sets, _stages);
    expect(layout.start, DateTime(2027, 9, 17, 20));
    // 8 PM to 3 AM.
    expect(layout.minutes, 7 * 60);
    expect(layout.slots, hasLength(3));
    final FestivalGridSlot grove = layout.slots.firstWhere(
      (FestivalGridSlot s) => s.set.id == 'Grove opener',
    );
    expect(grove.column, 1);
    expect(grove.top, 60);
    expect(grove.length, 90);
  });

  testWidgets('grid shows stages across, opens sets and stars them', (
    WidgetTester tester,
  ) async {
    FestivalSet? starred;
    FestivalSet? opened;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: FestivalScheduleGrid(
              sets: sets,
              stages: _stages,
              titleOf: (FestivalSet s) => s.title,
              accent: Colors.purple,
              now: friday8pm.add(const Duration(minutes: 10)),
              favorites: const <String>{'Late'},
              onToggleFavorite: (FestivalSet s) => starred = s,
              onOpenSet: (FestivalSet s) => opened = s,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Main Stage'), findsOneWidget);
    expect(find.text('Grove Stage'), findsOneWidget);
    expect(find.text('Opener'), findsOneWidget);
    expect(find.text('Nowhere'), findsNothing);
    expect(find.byIcon(Icons.star_rounded), findsOneWidget);
    // Earlier sets sit higher up.
    expect(
      tester.getTopLeft(find.text('Opener')).dy,
      lessThan(tester.getTopLeft(find.text('Late')).dy),
    );
    // Stages are side by side.
    expect(
      tester.getTopLeft(find.text('Opener')).dx,
      lessThan(tester.getTopLeft(find.text('Grove opener')).dx),
    );
    // Tapping the box opens the set; the star is its own button.
    await tester.tap(find.text('Opener'));
    expect(opened?.id, 'Opener');
    expect(starred, isNull);
    await tester.tap(find.byIcon(Icons.star_border_rounded).first);
    expect(starred, isNotNull);
  });

  testWidgets('map opens on satellite and toggles the drawn map', (
    WidgetTester tester,
  ) async {
    bool overlay = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (BuildContext context, StateSetter setState) =>
                FestivalMapLayerToggle(
                  showOverlay: overlay,
                  onChanged: (bool v) => setState(() => overlay = v),
                ),
          ),
        ),
      ),
    );
    expect(find.text('Satellite'), findsOneWidget);
    await tester.tap(find.text('Fest map'));
    await tester.pumpAndSettle();
    expect(overlay, isTrue);
  });

  testWidgets('a short set keeps whole lines of its title', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final DateTime nine = DateTime(2027, 9, 17, 21);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: FestivalScheduleGrid(
              sets: <FestivalSet>[
                _set('Fire flow by Pyro Possum', 'grove', nine, 30),
                _set('Main', 'main', nine, 90),
              ],
              stages: _stages,
              titleOf: (FestivalSet s) => s.title,
              accent: Colors.purple,
              now: DateTime(2027, 9, 2),
              favorites: const <String>{},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final Text title = tester.widget<Text>(
      find.text('Fire flow by Pyro Possum'),
    );
    // Two whole title lines, no half-cut time line under them.
    expect(title.maxLines, 2);
    expect(find.text('9 PM – 9:30 PM'), findsNothing);
    expect(find.text('9 PM – 10:30 PM'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
