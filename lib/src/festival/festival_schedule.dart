import 'festival_models.dart';

/// Sets that start before this hour belong to the previous night, so a 1 AM
/// set on Saturday morning shows under Friday.
const int festivalDayRolloverHour = 6;

DateTime festivalDayOf(DateTime time) {
  final DateTime shifted = time.subtract(
    const Duration(hours: festivalDayRolloverHour),
  );
  return DateTime(shifted.year, shifted.month, shifted.day);
}

class FestivalScheduleDay {
  const FestivalScheduleDay({required this.day, required this.sets});
  final DateTime day;
  final List<FestivalSet> sets;
}

/// Groups timed sets by festival day, in start order. Untimed sets are left out.
List<FestivalScheduleDay> groupSetsByDay(Iterable<FestivalSet> sets) {
  final Map<DateTime, List<FestivalSet>> byDay =
      <DateTime, List<FestivalSet>>{};
  for (final FestivalSet set in sets) {
    final DateTime? start = set.startAt;
    if (start == null) continue;
    byDay.putIfAbsent(festivalDayOf(start), () => <FestivalSet>[]).add(set);
  }
  final List<DateTime> days = byDay.keys.toList()..sort();
  return <FestivalScheduleDay>[
    for (final DateTime day in days)
      FestivalScheduleDay(
        day: day,
        sets: byDay[day]!..sort((a, b) => a.startAt!.compareTo(b.startAt!)),
      ),
  ];
}

DateTime? _effectiveEnd(FestivalSet set) =>
    set.endAt ?? set.startAt?.add(const Duration(hours: 1));

bool isSetLive(FestivalSet set, DateTime now) {
  final DateTime? start = set.startAt, end = _effectiveEnd(set);
  return start != null &&
      end != null &&
      !now.isBefore(start) &&
      now.isBefore(end);
}

bool isSetOver(FestivalSet set, DateTime now) {
  final DateTime? end = _effectiveEnd(set);
  return end != null && !now.isBefore(end);
}

class FestivalNowPlaying {
  const FestivalNowPlaying({required this.onNow, required this.upNext});
  final List<FestivalSet> onNow;

  /// The next set on each stage that has nothing playing, soonest first.
  final List<FestivalSet> upNext;

  bool get isEmpty => onNow.isEmpty && upNext.isEmpty;
}

FestivalNowPlaying nowPlaying(
  Iterable<FestivalSet> sets,
  DateTime now, {
  Duration lookahead = const Duration(hours: 3),
}) {
  final List<FestivalSet> timed = sets.where((s) => s.startAt != null).toList()
    ..sort((a, b) => a.startAt!.compareTo(b.startAt!));
  final List<FestivalSet> onNow = timed
      .where((s) => isSetLive(s, now))
      .toList();
  final Set<String> nextStages = <String>{};
  final List<FestivalSet> upNext = <FestivalSet>[];
  for (final FestivalSet set in timed) {
    if (!set.startAt!.isAfter(now) ||
        set.startAt!.isAfter(now.add(lookahead))) {
      continue;
    }
    if (nextStages.add(set.stageId)) upNext.add(set);
  }
  return FestivalNowPlaying(onNow: onNow, upNext: upNext);
}

/// Pairs of starred sets whose times overlap.
List<(FestivalSet, FestivalSet)> findClashes(Iterable<FestivalSet> sets) {
  final List<FestivalSet> timed = sets.where((s) => s.startAt != null).toList()
    ..sort((a, b) => a.startAt!.compareTo(b.startAt!));
  final List<(FestivalSet, FestivalSet)> clashes =
      <(FestivalSet, FestivalSet)>[];
  for (int i = 0; i < timed.length; i++) {
    for (int j = i + 1; j < timed.length; j++) {
      if (!timed[j].startAt!.isBefore(_effectiveEnd(timed[i])!)) break;
      clashes.add((timed[i], timed[j]));
    }
  }
  return clashes;
}

const List<String> _weekdays = <String>[
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
  'Sunday',
];
const List<String> _months = <String>[
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

String festivalWeekday(DateTime day) => _weekdays[day.weekday - 1];

String festivalShortDate(DateTime day) =>
    '${_months[day.month - 1]} ${day.day}';

String festivalTimeLabel(DateTime time) {
  final int hour = time.hour % 12 == 0 ? 12 : time.hour % 12;
  final String minutes = time.minute == 0
      ? ''
      : ':${time.minute.toString().padLeft(2, '0')}';
  return '$hour$minutes ${time.hour < 12 ? 'AM' : 'PM'}';
}

String festivalSetTimeRange(FestivalSet set) {
  if (set.startAt == null) return 'Time TBA';
  final String start = festivalTimeLabel(set.startAt!);
  return set.endAt == null
      ? start
      : '$start – ${festivalTimeLabel(set.endAt!)}';
}

/// "Sep 17 – 20, 2027" style label for the festival dates.
String festivalDateRange(DateTime? start, DateTime? end) {
  if (start == null) return 'Dates coming soon';
  if (end == null || festivalDayOf(end) == festivalDayOf(start)) {
    return '${festivalShortDate(start)}, ${start.year}';
  }
  final DateTime last = end.subtract(const Duration(minutes: 1));
  final String endLabel = last.month == start.month
      ? '${last.day}'
      : festivalShortDate(last);
  return '${festivalShortDate(start)} – $endLabel, ${last.year}';
}

/// The calendar feed of someone's starred sets, served by the site.
Uri festivalCalendarUri(Uri site, String festivalId, Iterable<String> setIds) =>
    site.replace(
      path: '/festival-calendar/$festivalId.ics',
      queryParameters: <String, String>{'sets': setIds.join(',')},
    );
