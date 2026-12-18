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

/// Device-local key for the schedule day last picked ("yyyy-mm-dd|picked on
/// yyyy-mm-dd", both festival days).
const String festivalScheduleDayKey = 'pluto-festival-schedule-day';

String _dayText(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// The schedule day to open on: the last day picked on this device, if it is
/// one of [days]. During the festival a pick from an earlier day gives way to
/// [today], so the schedule opens on what's happening now.
DateTime? festivalScheduleDayPreferred(List<DateTime> days, DateTime today) {
  try {
    final List<String> parts =
        (ticketAccessRead(festivalScheduleDayKey) ?? '').split('|');
    final DateTime? picked = DateTime.tryParse(parts.first);
    final DateTime? pickedOn =
        parts.length > 1 ? DateTime.tryParse(parts[1]) : null;
    if (picked == null) return null;
    final DateTime match = days.firstWhere(
        (DateTime d) => _dayText(d) == _dayText(picked),
        orElse: () => DateTime(0));
    if (match.year == 0) return null;
    final bool liveToday = days.any((DateTime d) => _dayText(d) == _dayText(today));
    if (liveToday && (pickedOn == null || pickedOn.isBefore(today))) return null;
    return match;
  } catch (_) {
    return null;
  }
}

/// Remembers the picked schedule day. Storage failures only lose the choice.
void rememberFestivalScheduleDay(DateTime day, DateTime today) {
  try {
    ticketAccessWrite(festivalScheduleDayKey, '${_dayText(day)}|${_dayText(today)}')
        .catchError((Object _) {});
  } catch (_) {/* Keep the in-memory choice. */}
}
