import '../ticket_access_store.dart';

/// Device-local key for the schedule's last List/Grid choice. Not an
/// attendee key, so sign-out and account deletion leave it in place.
const String festivalScheduleViewKey = 'pluto-festival-schedule-view';

/// Whether the schedule should open in Grid view (the last view used here).
bool festivalScheduleGridPreferred() {
  try {
    return ticketAccessRead(festivalScheduleViewKey) == 'grid';
  } catch (_) {
    return false;
  }
}

/// Remembers the schedule view. Storage failures only lose the preference.
void rememberFestivalScheduleGrid(bool grid) {
  try {
    ticketAccessWrite(festivalScheduleViewKey, grid ? 'grid' : 'list')
        .catchError((Object _) {});
  } catch (_) {/* Keep the in-memory choice. */}
}
