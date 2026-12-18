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
}
