import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pluto/src/festival/festival_demo_content.dart';
import 'package:pluto/src/festival/festival_image_cache.dart';
import 'package:pluto/src/festival/festival_map.dart';
import 'package:pluto/src/festival/festival_models.dart';

FestivalMapPin _pin(String id, String title, FestivalPinType type) =>
    FestivalMapPin(
      id: id,
      title: title,
      type: type,
      x: .5,
      y: .5,
      description: '$title details',
      isPublished: true,
      sortOrder: 0,
    );

Widget _host(Widget child) => MaterialApp(
      home: Scaffold(body: SingleChildScrollView(child: child)),
    );

void main() {
  final Festival festival = Festival.fromJson('fest', <String, dynamic>{
    'name': 'Manafest 2027',
    'directionsUrl': 'https://maps.app.goo.gl/j1baeKYewSDAtVh38',
  });

  test('pin types parse with a safe fallback', () {
    expect(FestivalPinType.parse('water'), FestivalPinType.water);
    expect(FestivalPinType.parse('nope'), FestivalPinType.info);
    expect(FestivalPinType.parse(null), FestivalPinType.info);
  });

  test('demo pins sit inside the map and have unique names', () {
    final Set<String> names = <String>{};
    for (final DemoPin pin in manaFestDemoPins) {
      expect(pin.x, inInclusiveRange(0, 1));
      expect(pin.y, inInclusiveRange(0, 1));
      expect(names.add(pin.title.toLowerCase()), isTrue);
    }
    expect(
      manaFestDemoPins.where((DemoPin p) => p.type == FestivalPinType.stage),
      hasLength(manaFestDemoStages.length),
    );
  });

  test('image cache keys are stable and distinct', () {
    const String a = 'https://example.com/a.jpg';
    expect(festivalImageCacheKey(a), festivalImageCacheKey(a));
    expect(festivalImageCacheKey(a), hasLength(16));
    expect(
      festivalImageCacheKey(a),
      isNot(festivalImageCacheKey('https://example.com/b.jpg')),
    );
  });

  testWidgets('map shows the placeholder, pins and filters', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_host(FestivalMapView(
      festival: festival,
      pins: <FestivalMapPin>[
        _pin('main', 'Main Stage', FestivalPinType.stage),
        _pin('h2o', 'Water refill', FestivalPinType.water),
      ],
      describeStage: (_) => 'Citron · until 1:00',
    )));
    await tester.pumpAndSettle();

    expect(find.textContaining('Placeholder map', findRichText: true),
        findsNothing); // Painted on the canvas, not a text widget.
    expect(
      find.byWidgetPredicate((Widget w) =>
          w is CustomPaint && w.painter is FestivalPlaceholderMapPainter),
      findsOneWidget,
    );
    expect(find.text('Water refill'), findsWidgets);

    // Hiding water removes it from the pin list.
    await tester.tap(find.widgetWithText(FilterChip, 'Water'));
    await tester.pumpAndSettle();
    expect(find.text('Water refill'), findsNothing);
    expect(find.text('Main Stage'), findsWidgets);
  });

  testWidgets('tapping a stage in the list shows what is on', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(_host(FestivalMapView(
      festival: festival,
      pins: <FestivalMapPin>[
        _pin('main', 'Main Stage', FestivalPinType.stage),
      ],
      describeStage: (_) => 'Citron · until 1:00',
    )));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Main Stage').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('Citron'), findsOneWidget);
    expect(find.text('Main Stage details'), findsWidgets);
  });

  testWidgets('dragging the map pans it instead of scrolling the page, '
      'and a double tap zooms in', (WidgetTester tester) async {
    tester.view.physicalSize = const Size(400, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final ScrollController page = ScrollController();
    addTearDown(page.dispose);

    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ListView(
          controller: page,
          children: <Widget>[
            SizedBox(
              height: 500,
              child: FestivalMapCanvas(festival: festival, pins: const []),
            ),
            const SizedBox(height: 1200),
          ],
        ),
      ),
    ));
    await tester.pumpAndSettle();

    final TransformationController transform = tester
        .widget<ValueListenableBuilder<Matrix4>>(
          find.byWidgetPredicate(
            (Widget w) =>
                w is ValueListenableBuilder<Matrix4> && w.child != null,
          ),
        )
        .valueListenable as TransformationController;
    double x() => transform.value.storage[12];
    double scale() => transform.value.getMaxScaleOnAxis();

    final double startX = x();
    final double startScale = scale();
    await tester.dragFrom(const Offset(200, 250), const Offset(-60, -120));
    await tester.pumpAndSettle();
    expect(page.offset, 0, reason: 'the page did not scroll');
    expect(x(), lessThan(startX), reason: 'the map moved');

    await tester.tapAt(const Offset(200, 250));
    await tester.pump(const Duration(milliseconds: 60));
    await tester.tapAt(const Offset(200, 250));
    await tester.pumpAndSettle();
    expect(scale(), greaterThan(startScale * 1.5));

    // Dragging below the map still scrolls the page.
    await tester.dragFrom(const Offset(200, 700), const Offset(0, -200));
    await tester.pumpAndSettle();
    expect(page.offset, greaterThan(0));
  });
}
