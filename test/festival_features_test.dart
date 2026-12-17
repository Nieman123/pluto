import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pluto/src/festival/festival_lineup.dart';
import 'package:pluto/src/festival/festival_location.dart';
import 'package:pluto/src/festival/festival_map.dart';
import 'package:pluto/src/festival/festival_models.dart';
import 'package:pluto/src/festival/festival_schedule.dart';
import 'package:pluto/src/festival/festival_vendors.dart';

FestivalArtist _artist(String name, String genres, {String bio = ''}) =>
    FestivalArtist(
      id: name.toLowerCase(),
      name: name,
      genres: genres,
      bio: bio,
      imageUrl: '',
      links: const <FestivalLink>[],
      isPublished: true,
      sortOrder: 0,
    );

FestivalVendor _vendor(
  String name,
  FestivalVendorCategory category, {
  List<String> dietary = const <String>[],
  String menu = '',
  String pin = '',
}) => FestivalVendor(
  id: name.toLowerCase().replaceAll(' ', '-'),
  name: name,
  category: category,
  description: '',
  menu: menu,
  hours: '',
  imageUrl: '',
  mapPinId: pin,
  dietary: dietary,
  isPublished: true,
  sortOrder: 0,
);

class _FakeLocator extends FestivalLocator {
  _FakeLocator(this.problem);

  final FestivalLocationProblem? problem;
  final StreamController<FestivalFix> fixes = StreamController<FestivalFix>();

  @override
  Future<FestivalLocationProblem?> prepare() async => problem;

  @override
  Stream<FestivalFix> watch() => fixes.stream;
}

final Finder _youAreHere = find.byWidgetPredicate(
  (Widget w) => w is Semantics && w.properties.label == 'You are here',
);

void main() {
  group('lineup', () {
    final List<FestivalArtist> artists = <FestivalArtist>[
      _artist('Citron', 'House, Disco'),
      _artist('Moss', 'house / techno'),
      _artist('Beyoncé Jr', 'Bass', bio: 'Heavy low end'),
    ];

    test('genres are split, merged across spellings, most common first', () {
      expect(festivalLineupGenres(artists), <String>[
        'House',
        'Bass',
        'Disco',
        'Techno',
      ]);
    });

    test('search matches names without accents, genres and bio', () {
      List<String> find(String q, {String? genre}) => artists
          .where((a) => festivalArtistMatches(a, query: q, genre: genre))
          .map((a) => a.name)
          .toList();
      expect(find('beyonce'), <String>['Beyoncé Jr']);
      expect(find('low end'), <String>['Beyoncé Jr']);
      expect(find('', genre: 'house'), <String>['Citron', 'Moss']);
      expect(find('moss', genre: 'Disco'), isEmpty);
    });
  });

  test('map corners place a GPS fix and reject impossible bounds', () {
    final FestivalMapBounds bounds = FestivalMapBounds.tryCreate(
      north: 35.60,
      west: -82.56,
      south: 35.59,
      east: -82.54,
    )!;
    final ({double x, double y}) mid = bounds.project(35.595, -82.55);
    expect(mid.x, closeTo(.5, 1e-9));
    expect(mid.y, closeTo(.5, 1e-9));
    expect(bounds.widthMeters, closeTo(1810, 20));
    expect(
      FestivalMapBounds.tryCreate(north: 1, west: 1, south: 2, east: 2),
      isNull,
    );
    expect(FestivalMapBounds.fromJson(bounds.toJson())?.east, -82.54);
    expect(parseLatLng('35.6012, -82.5543'), (lat: 35.6012, lng: -82.5543));
    expect(parseLatLng('(35.6, -82.5)'), isNotNull);
    expect(parseLatLng('Avalon'), isNull);
    expect(parseLatLng('95, 10'), isNull);
  });

  test('calendar link lists the starred sets', () {
    final Uri uri = festivalCalendarUri(
      Uri.parse('https://pluto.events/app/'),
      'mf',
      <String>['a', 'b'],
    );
    expect(
      uri.toString(),
      'https://pluto.events/festival-calendar/mf.ics?sets=a%2Cb',
    );
  });

  testWidgets('vendors filter by type and diet and open their menu', (
    WidgetTester tester,
  ) async {
    FestivalVendor? shown;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: FestivalVendorList(
              accent: Colors.orange,
              onShowOnMap: (FestivalVendor v) => shown = v,
              vendors: <FestivalVendor>[
                _vendor(
                  'Taco Truck',
                  FestivalVendorCategory.food,
                  dietary: <String>['Vegan'],
                  menu: 'Veggie burrito – \$12\nHorchata',
                  pin: 'p1',
                ),
                _vendor('Smash Burgers', FestivalVendorCategory.food),
                _vendor('Tee Table', FestivalVendorCategory.merch),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Smash Burgers'), findsOneWidget);

    await tester.tap(find.widgetWithText(ChoiceChip, 'Merch'));
    await tester.pumpAndSettle();
    expect(find.text('Taco Truck'), findsNothing);
    expect(find.text('Tee Table'), findsOneWidget);

    await tester.tap(find.widgetWithText(ChoiceChip, 'All'));
    await tester.tap(find.widgetWithText(FilterChip, 'Vegan'));
    await tester.pumpAndSettle();
    expect(find.text('Smash Burgers'), findsNothing);

    await tester.tap(find.text('Taco Truck'));
    await tester.pumpAndSettle();
    expect(find.text('Veggie burrito'), findsOneWidget);
    expect(find.text(r'$12'), findsOneWidget);

    await tester.tap(find.text('Show on map'));
    expect(shown?.mapPinId, 'p1');
  });

  testWidgets('the locate button shows a dot only on the site', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final Festival festival = Festival.fromJson('fest', <String, dynamic>{
      'name': 'Manafest 2027',
      'mapBounds': <String, double>{
        'north': 35.60,
        'west': -82.56,
        'south': 35.59,
        'east': -82.54,
      },
    });
    final _FakeLocator locator = _FakeLocator(null);
    addTearDown(locator.fixes.close);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: FestivalMapView(
              festival: festival,
              pins: const <FestivalMapPin>[],
              locator: locator,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Show where I am'));
    await tester.pump();
    locator.fixes.add((latitude: 36.0, longitude: -82.0, accuracy: 10));
    await tester.pump();
    expect(find.textContaining('not on the site yet'), findsOneWidget);
    expect(_youAreHere, findsNothing);

    locator.fixes.add((latitude: 35.595, longitude: -82.55, accuracy: 10));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.textContaining('not on the site yet'), findsNothing);
    expect(_youAreHere, findsOneWidget);
  });

  testWidgets('a refused permission explains itself', (
    WidgetTester tester,
  ) async {
    final Festival festival = Festival.fromJson('fest', <String, dynamic>{
      'mapBounds': <String, double>{
        'north': 35.60,
        'west': -82.56,
        'south': 35.59,
        'east': -82.54,
      },
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: FestivalMapView(
              festival: festival,
              pins: const <FestivalMapPin>[],
              locator: _FakeLocator(FestivalLocationProblem.denied),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Show where I am'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Allow location access'), findsOneWidget);
  });
}
