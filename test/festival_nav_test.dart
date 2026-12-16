import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pluto/src/festival/festival_models.dart';
import 'package:pluto/src/festival/festival_session.dart';
import 'package:pluto/src/signed_in/signed_in_app_shell.dart';
import 'package:pluto/src/theme/custom_theme.dart';

FestivalSessionState _state({required FestivalAccessLevel access}) {
  final Festival festival = Festival.fromJson(
    'manafest-2027',
    <String, dynamic>{
      'name': 'Manafest 2027',
      'shortName': 'Manafest',
      'slug': 'manafest-2027',
      'status': 'live',
    },
  );
  return FestivalSessionState(
    uid: 'user-1',
    isLoaded: true,
    entries: <FestivalEntry>[
      FestivalEntry(festival: festival, access: access, isFollowing: false),
    ],
  );
}

Future<void> _pump(
  WidgetTester tester,
  ValueListenable<FestivalSessionState> festivals,
) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: CustomTheme.darkTheme,
      home: Scaffold(
        bottomNavigationBar: PlutoBottomNavigation(
          selectedTab: SignedInAppTab.dashboard,
          festivals: festivals,
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  testWidgets('ticket holders get the festival tab', (tester) async {
    await _pump(
      tester,
      ValueNotifier<FestivalSessionState>(
        _state(access: FestivalAccessLevel.holder),
      ),
    );
    expect(find.text('Manafest'), findsOneWidget);
  });

  testWidgets('nav keeps its own height inside a Scaffold', (tester) async {
    await _pump(
      tester,
      ValueNotifier<FestivalSessionState>(FestivalSessionState.empty),
    );
    expect(
      tester.getSize(find.byType(PlutoBottomNavigation)).height,
      lessThan(120),
    );
  });

  testWidgets('previewers without a follow do not get the tab', (tester) async {
    await _pump(
      tester,
      ValueNotifier<FestivalSessionState>(
        _state(access: FestivalAccessLevel.preview),
      ),
    );
    expect(find.text('Manafest'), findsNothing);
    expect(find.text('Fest'), findsNothing);
  });
}
