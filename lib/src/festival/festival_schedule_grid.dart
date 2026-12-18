import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/pluto_ui.dart';
import 'festival_models.dart';
import 'festival_schedule.dart';

/// Where one set sits in the grid, in minutes from the top of the grid.
class FestivalGridSlot {
  const FestivalGridSlot({
    required this.set,
    required this.column,
    required this.top,
    required this.length,
  });

  final FestivalSet set;
  final int column;
  final int top;
  final int length;
}

/// The grid's time span (whole hours) and each set's place in it. Sets on a
/// stage that isn't listed, or with no start time, are left out.
class FestivalGridLayout {
  FestivalGridLayout._(this.start, this.minutes, this.slots);

  factory FestivalGridLayout.of(
    List<FestivalSet> sets,
    List<FestivalStage> stages,
  ) {
    final Map<String, int> columns = <String, int>{
      for (int i = 0; i < stages.length; i++) stages[i].id: i,
    };
    final List<FestivalSet> timed = <FestivalSet>[
      for (final FestivalSet s in sets)
        if (s.startAt != null && columns.containsKey(s.stageId)) s,
    ];
    if (timed.isEmpty) {
      return FestivalGridLayout._(
        DateTime(2000),
        0,
        const <FestivalGridSlot>[],
      );
    }
    DateTime first = timed.first.startAt!;
    DateTime last = _end(timed.first);
    for (final FestivalSet s in timed) {
      if (s.startAt!.isBefore(first)) first = s.startAt!;
      if (_end(s).isAfter(last)) last = _end(s);
    }
    final DateTime start = DateTime(
      first.year,
      first.month,
      first.day,
      first.hour,
    );
    int minutes = last.difference(start).inMinutes;
    minutes = ((minutes + 59) ~/ 60) * 60;
    return FestivalGridLayout._(start, minutes, <FestivalGridSlot>[
      for (final FestivalSet s in timed)
        FestivalGridSlot(
          set: s,
          column: columns[s.stageId]!,
          top: s.startAt!.difference(start).inMinutes,
          length: math.max(15, _end(s).difference(s.startAt!).inMinutes),
        ),
    ]);
  }

  static DateTime _end(FestivalSet s) {
    final DateTime? end = s.endAt;
    if (end != null && end.isAfter(s.startAt!)) return end;
    return s.startAt!.add(const Duration(hours: 1));
  }

  /// Top of the grid, on the hour.
  final DateTime start;

  /// Grid height in minutes, a whole number of hours.
  final int minutes;
  final List<FestivalGridSlot> slots;

  bool get isEmpty => slots.isEmpty;
}

/// Sets as boxes: stages across, time running down from the earliest set to
/// late night.
class FestivalScheduleGrid extends StatelessWidget {
  const FestivalScheduleGrid({
    super.key,
    required this.sets,
    required this.stages,
    required this.titleOf,
    required this.accent,
    required this.now,
    required this.favorites,
    this.showDrafts = false,
    this.onToggleFavorite,
    this.onOpenSet,
  });

  final List<FestivalSet> sets;
  final List<FestivalStage> stages;
  final String Function(FestivalSet set) titleOf;
  final Color accent;
  final DateTime now;
  final Set<String> favorites;
  final bool showDrafts;
  final ValueChanged<FestivalSet>? onToggleFavorite;

  /// Tapping a box: show who's playing and when.
  final ValueChanged<FestivalSet>? onOpenSet;

  static const double pixelsPerMinute = 1.6;
  static const double timeColumn = 52;
  static const double headerHeight = 40;
  static const double minColumn = 136;

  @override
  Widget build(BuildContext context) {
    final FestivalGridLayout layout = FestivalGridLayout.of(sets, stages);
    if (layout.isEmpty) return const SizedBox.shrink();
    final bool reduceMotion = MediaQuery.disableAnimationsOf(context);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final double column = math.max(
          minColumn,
          (constraints.maxWidth - timeColumn) / stages.length,
        );
        final double width = timeColumn + column * stages.length;
        final double height = layout.minutes * pixelsPerMinute;
        final int nowMinute = now.difference(layout.start).inMinutes;
        final bool showNow = nowMinute >= 0 && nowMinute <= layout.minutes;
        final List<FestivalGridSlot> ordered = List<FestivalGridSlot>.of(
          layout.slots,
        )..sort((a, b) => a.top.compareTo(b.top));

        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            width: width,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                SizedBox(
                  height: headerHeight,
                  child: Row(
                    children: <Widget>[
                      const SizedBox(width: timeColumn),
                      for (final FestivalStage stage in stages)
                        SizedBox(
                          width: column,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            child: Row(
                              children: <Widget>[
                                CircleAvatar(
                                  radius: 5,
                                  backgroundColor: stage.color,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    stage.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                SizedBox(
                  height: height,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: <Widget>[
                      // Hour lines and labels.
                      for (int m = 0; m <= layout.minutes; m += 60) ...<Widget>[
                        Positioned(
                          left: timeColumn,
                          right: 0,
                          top: m * pixelsPerMinute,
                          child: Container(
                            height: 1,
                            color: PlutoColors.lilac.withValues(alpha: .12),
                          ),
                        ),
                        Positioned(
                          left: 0,
                          width: timeColumn - 8,
                          top: m * pixelsPerMinute - 8,
                          child: Text(
                            festivalTimeLabel(
                              layout.start.add(Duration(minutes: m)),
                            ),
                            textAlign: TextAlign.right,
                            style: const TextStyle(
                              color: PlutoColors.muted,
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                      // Stage column dividers.
                      for (int c = 0; c < stages.length; c++)
                        Positioned(
                          left: timeColumn + c * column,
                          top: 0,
                          bottom: 0,
                          child: Container(
                            width: 1,
                            color: PlutoColors.lilac.withValues(alpha: .08),
                          ),
                        ),
                      for (int i = 0; i < ordered.length; i++)
                        Positioned(
                          left: timeColumn + ordered[i].column * column + 4,
                          width: column - 8,
                          top: ordered[i].top * pixelsPerMinute + 2,
                          height: ordered[i].length * pixelsPerMinute - 4,
                          child: PlutoEntrance(
                            offset: 8,
                            delay: reduceMotion
                                ? Duration.zero
                                : Duration(milliseconds: 30 * math.min(i, 14)),
                            child: _SetBox(
                              set: ordered[i].set,
                              stage: stages[ordered[i].column],
                              title: titleOf(ordered[i].set),
                              accent: accent,
                              isLive: isSetLive(ordered[i].set, now),
                              isOver: isSetOver(ordered[i].set, now),
                              isDraft:
                                  showDrafts && !ordered[i].set.isPublished,
                              isFavorite: favorites.contains(ordered[i].set.id),
                              onTap: onOpenSet == null
                                  ? null
                                  : () => onOpenSet!(ordered[i].set),
                              onToggleFavorite: onToggleFavorite == null
                                  ? null
                                  : () => onToggleFavorite!(ordered[i].set),
                            ),
                          ),
                        ),
                      if (showNow)
                        Positioned(
                          left: timeColumn - 6,
                          right: 0,
                          top: nowMinute * pixelsPerMinute - 6,
                          child: IgnorePointer(child: _NowLine(color: accent)),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _NowLine extends StatelessWidget {
  const _NowLine({required this.color});
  final Color color;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 12,
      child: Row(
        children: <Widget>[
          Container(
            width: 12,
            height: 12,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              boxShadow: <BoxShadow>[
                BoxShadow(color: color.withValues(alpha: .6), blurRadius: 8),
              ],
            ),
          ),
          Expanded(child: Container(height: 2, color: color)),
        ],
      ),
    );
  }
}

class _SetBox extends StatelessWidget {
  const _SetBox({
    required this.set,
    required this.stage,
    required this.title,
    required this.accent,
    required this.isLive,
    required this.isOver,
    required this.isDraft,
    required this.isFavorite,
    this.onTap,
    this.onToggleFavorite,
  });

  final FestivalSet set;
  final FestivalStage stage;
  final String title;
  final Color accent;
  final bool isLive;
  final bool isOver;
  final bool isDraft;
  final bool isFavorite;
  final VoidCallback? onTap;
  final VoidCallback? onToggleFavorite;

  @override
  Widget build(BuildContext context) {
    final Duration duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 220);
    final Color edge = isLive ? accent : stage.color;
    return AnimatedOpacity(
      duration: duration,
      opacity: isOver ? .5 : 1,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: AnimatedContainer(
            duration: duration,
            curve: Curves.easeOutCubic,
            decoration: BoxDecoration(
              color: Color.alphaBlend(
                stage.color.withValues(alpha: isFavorite ? .30 : .16),
                PlutoColors.surface,
              ),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: edge.withValues(alpha: isLive ? .95 : .45),
                width: isLive ? 2 : 1,
              ),
              boxShadow: isLive
                  ? <BoxShadow>[
                      BoxShadow(
                        color: accent.withValues(alpha: .35),
                        blurRadius: 14,
                      ),
                    ]
                  : null,
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(11),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(9, 6, 6, 6),
                child: Stack(
                  children: <Widget>[
                    Padding(
                      padding: const EdgeInsets.only(right: 20),
                      child: LayoutBuilder(
                        builder: (BuildContext context, BoxConstraints box) {
                          // Fit whole lines so a title never shows cut in
                          // half. Short sets give the time line up to the
                          // title (the axis and the details sheet have it).
                          final double scale = MediaQuery.textScalerOf(context)
                              .scale(1);
                          final double titleLine = 13 * 1.2 * scale;
                          final double timeLine = 11 * 1.3 * scale;
                          final double room = box.maxHeight;
                          final int withTime = ((room - timeLine) / titleLine)
                              .floor();
                          final double compactLine = 12 * 1.1 * scale;
                          final int alone = (room / compactLine).floor();
                          final bool showTime =
                              withTime >= 2 ||
                              (withTime >= 1 && alone <= withTime);
                          final int lines = math.max(
                            1,
                            math.min(3, showTime ? withTime : alone),
                          );
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                title,
                                maxLines: lines,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: showTime ? 13 : 12,
                                  height: showTime ? 1.2 : 1.1,
                                ),
                              ),
                              if (showTime)
                                Text(
                                  isDraft
                                      ? 'Draft · ${festivalSetTimeRange(set)}'
                                      : festivalSetTimeRange(set),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: isDraft
                                        ? PlutoColors.orange
                                        : PlutoColors.muted,
                                    fontSize: 11,
                                    height: 1.3,
                                  ),
                                ),
                            ],
                          );
                        },
                      ),
                    ),
                    Positioned(
                      right: -6,
                      top: -6,
                      child: Semantics(
                        button: onToggleFavorite != null,
                        label: isFavorite
                            ? 'Remove $title from my schedule'
                            : 'Add $title to my schedule',
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: onToggleFavorite == null
                              ? null
                              : () {
                                  HapticFeedback.selectionClick();
                                  onToggleFavorite!();
                                },
                          child: SizedBox(
                            width: 36,
                            height: 36,
                            child: Center(
                              child: AnimatedSwitcher(
                                duration: duration,
                                transitionBuilder:
                                    (Widget child, Animation<double> a) =>
                                        ScaleTransition(
                                          scale: CurvedAnimation(
                                            parent: a,
                                            curve: Curves.easeOutBack,
                                          ),
                                          child: child,
                                        ),
                                child: Icon(
                                  isFavorite
                                      ? Icons.star_rounded
                                      : Icons.star_border_rounded,
                                  key: ValueKey<bool>(isFavorite),
                                  size: 20,
                                  color: isFavorite
                                      ? accent
                                      : PlutoColors.muted,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
