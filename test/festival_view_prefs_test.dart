import 'package:flutter_test/flutter_test.dart';
import 'package:pluto/src/festival/festival_view_prefs.dart';
import 'package:pluto/src/ticket_session_cleanup.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('schedule remembers the last List/Grid choice', () {
    expect(festivalScheduleGridPreferred(), isFalse);
    rememberFestivalScheduleGrid(true);
    expect(festivalScheduleGridPreferred(), isTrue);
    rememberFestivalScheduleGrid(false);
    expect(festivalScheduleGridPreferred(), isFalse);
  });

  test('signing out or deleting the account keeps the view choice', () {
    expect(attendeeKeysToRemoveOnSignOut(<String>[festivalScheduleViewKey]),
        isEmpty);
    expect(attendeeKeysToRemoveOnDeletion(<String>[festivalScheduleViewKey]),
        isEmpty);
  });

  test('schedule reopens on the last day picked', () {
    final List<DateTime> days = <DateTime>[DateTime(2027, 5, 21), DateTime(2027, 5, 22), DateTime(2027, 5, 23)];
    final DateTime before = DateTime(2027, 4, 2);
    expect(festivalScheduleDayPreferred(days, before), isNull);
    rememberFestivalScheduleDay(days[1], before);
    expect(festivalScheduleDayPreferred(days, before), days[1]);
    // A day from another festival is ignored.
    expect(festivalScheduleDayPreferred(<DateTime>[DateTime(2028, 1, 2)], before), isNull);
    // During the fest, a pick from an earlier day gives way to today...
    expect(festivalScheduleDayPreferred(days, days[2]), isNull);
    // ...but a pick made today sticks.
    rememberFestivalScheduleDay(days[0], days[2]);
    expect(festivalScheduleDayPreferred(days, days[2]), days[0]);
    expect(attendeeKeysToRemoveOnSignOut(<String>[festivalScheduleDayKey]), isEmpty);
  });
}
