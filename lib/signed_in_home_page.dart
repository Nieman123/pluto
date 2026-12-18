import 'dart:async';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'current_events_repository.dart';
import 'src/event_checkout_link.dart';
import 'src/festival/festival_image_cache.dart';
import 'src/festival/festival_models.dart';
import 'src/festival/festival_schedule.dart';
import 'src/festival/festival_session.dart';
import 'src/home_feed.dart';
import 'src/native_environment.dart';
import 'src/theme/pluto_ui.dart';
import 'user_profile_repository.dart';

class _DashboardColors {
  const _DashboardColors._();

  static const Color ink = Color(0xFFF7F1FA);
  static const Color muted = Color(0xFFC9BECE);
  static const Color surface = Color(0xEB151019);
  static const Color surfaceStrong = Color(0xF21B1420);
  static const Color purple = Color(0xFFD9A7FF);
  static const Color orange = Color(0xFFFFB24D);
  static const Color green = Color(0xFFA8E8C3);
  static const Color rose = Color(0xFFFFA6BA);
  static const Color cyan = Color(0xFF8FDDE6);
}

class SignedInHomePage extends StatelessWidget {
  SignedInHomePage({
    Key? key,
    required this.user,
  }) : super(key: key);

  final User user;

  /// Profile and events shared across rebuilds, painted from the device's
  /// saved copy first and refreshed in the background.
  late final HomeFeed _feed = HomeFeed.of(user);

  static Duration _motion(BuildContext context, int ms) =>
      MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : Duration(milliseconds: ms);

  Future<void> _openLink(String url) async {
    final String normalizedUrl = url.trim();
    if (normalizedUrl.isEmpty) {
      return;
    }
    await openEventCheckout(normalizedUrl);
  }

  void _openEvent(BuildContext context, CurrentEvent event) {
    if (!event.demo) {
      _openLink(event.ticketUrl);
      return;
    }
    showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (sheetContext) => SafeArea(
            child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('SAMPLE EVENT • NO REAL ADMISSION',
                          style: TextStyle(
                              color: PlutoColors.lilac, fontSize: 12)),
                      const SizedBox(height: 12),
                      Text(event.title,
                          style: Theme.of(context).textTheme.headlineSmall),
                      const SizedBox(height: 12),
                      Text(event.details),
                      const SizedBox(height: 20),
                      SizedBox(
                          width: double.infinity,
                          child: FilledButton.icon(
                              onPressed: () {
                                Navigator.pop(sheetContext);
                                context.go('/tickets?event=${event.id}');
                              },
                              icon: const Icon(
                                  Icons.confirmation_number_outlined),
                              label: const Text('View sample ticket'))),
                    ]))));
  }

  ThemeData _pageTheme(BuildContext context) {
    final ThemeData baseTheme = Theme.of(context);
    return baseTheme.copyWith(
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: _DashboardColors.purple,
          foregroundColor: const Color(0xFF211527),
          elevation: 0,
          padding: const EdgeInsets.symmetric(horizontal: 17, vertical: 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: _DashboardColors.ink,
          side: BorderSide(
            color: _DashboardColors.purple.withValues(alpha: 0.32),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 17, vertical: 14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: _DashboardColors.orange,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
        ),
      ),
    );
  }

  Widget _buildGreetingHeader(BuildContext context) {
    // The profile's display name (what Edit profile changes) wins over the
    // sign-in account's name, and updates live.
    return StreamBuilder<UserProfile?>(
      stream: _feed.profile,
      initialData: _feed.profile.latest,
      builder: (BuildContext context, AsyncSnapshot<UserProfile?> snapshot) {
        final String profileName = (snapshot.data?.displayName ?? '').trim();
        final String displayName =
            profileName.isNotEmpty ? profileName : _feed.fallbackName;
        return _greeting(context, displayName);
      },
    );
  }

  Widget _greeting(BuildContext context, String displayName) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final bool isCompact = constraints.maxWidth < 560;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            AnimatedSwitcher(
              duration: _motion(context, 320),
              layoutBuilder: (Widget? current, List<Widget> previous) => Stack(
                alignment: Alignment.topLeft,
                children: <Widget>[...previous, if (current != null) current],
              ),
              child: Text(
                'Welcome back, $displayName',
                key: ValueKey<String>(displayName),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: _DashboardColors.ink,
                  fontSize: isCompact ? 25 : 30,
                  fontWeight: FontWeight.w800,
                  height: 1.12,
                ),
              ),
            ),
            const SizedBox(height: 5),
            const Text(
              'Good to have you here.',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: _DashboardColors.muted,
                fontSize: 13,
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildPointsOverview(BuildContext context) {
    return StreamBuilder<UserProfile?>(
      stream: _feed.profile,
      initialData: _feed.profile.latest,
      builder: (BuildContext context, AsyncSnapshot<UserProfile?> snapshot) {
        final UserProfile? profile = snapshot.data;
        final Widget child = profile != null
            ? _DashboardPointsPanel(
                key: const ValueKey<String>('points'),
                profile: profile,
                onBrowseRewards: () => context.go('/shop'),
              )
            : snapshot.hasError
                ? const _DashboardStatusPanel(
                    key: ValueKey<String>('points-error'),
                    icon: Icons.error_outline,
                    message: 'Could not load your Pluto Points.',
                  )
                : const _DashboardPanelSkeleton(
                    key: ValueKey<String>('points-loading'));
        // Saved points show right away; live numbers count up in place.
        return AnimatedSwitcher(duration: _motion(context, 280), child: child);
      },
    );
  }

  /// The festival the person holds a ticket to (or follows), soonest first.
  static FestivalEntry? _featuredFestival(FestivalSessionState state) {
    final List<FestivalEntry> pinned = state.navEntries;
    for (final FestivalEntry entry in pinned) {
      if (entry.access.isHolder) return entry;
    }
    return pinned.isEmpty ? null : pinned.first;
  }

  Widget _buildOverview(BuildContext context, FestivalEntry? featured) {
    if (featured == null) {
      return _buildPointsOverview(context);
    }
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final Widget countdown = _FestivalCountdownPanel(
          entry: featured,
          onOpenHub: () => context.go('/festival/${featured.festival.slug}'),
        );
        final Widget points = _buildPointsOverview(context);

        if (constraints.maxWidth < 860) {
          return Column(
            children: <Widget>[
              countdown,
              const SizedBox(height: 14),
              points,
            ],
          );
        }

        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(flex: 3, child: countdown),
            const SizedBox(width: 16),
            Expanded(flex: 2, child: points),
          ],
        );
      },
    );
  }

  Widget _buildQuickActions(BuildContext context) {
    return Row(children: [
      Expanded(
          child: OutlinedButton.icon(
        onPressed: () => context.go('/tickets'),
        icon: const Icon(Icons.confirmation_number_outlined),
        label: const Text('My tickets'),
      )),
      const SizedBox(width: 12),
      Expanded(
          child: OutlinedButton.icon(
        onPressed: () => context.go('/scan-qr'),
        icon: const Icon(Icons.qr_code_scanner, color: PlutoColors.mint),
        label: const Text('Scan & earn'),
      )),
    ]);
  }

  Widget _buildEventFlyer(CurrentEvent event, double size) {
    if (event.flyerImageUrl.isNotEmpty) {
      // Saved on the device (Android/iOS) so it paints instantly next time.
      return _FadeInImage(
        image: festivalImage(event.flyerImageUrl),
        width: size,
        height: size,
      );
    }
    final Uint8List? flyerBytes = event.flyerBytes;
    if (flyerBytes != null) {
      return Image.memory(
        flyerBytes,
        width: size,
        height: size,
        fit: BoxFit.cover,
      );
    }

    if (event.isManaFest) {
      return Image.asset(
        'assets/events/Mana-Fest-2026-Flyer-half.webp',
        width: size,
        height: size,
        fit: BoxFit.cover,
      );
    }

    return Container(
      width: size,
      height: size,
      color: _DashboardColors.ink.withValues(alpha: 0.06),
      alignment: Alignment.center,
      child: const Icon(
        Icons.image_not_supported_outlined,
        color: _DashboardColors.muted,
      ),
    );
  }

  Widget _buildEventRow(BuildContext context, {required CurrentEvent event}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: PlutoSurface(
        padding: EdgeInsets.zero,
        child: PlutoPressable(
          onTap: () => _openEvent(context, event),
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: LayoutBuilder(builder: (context, constraints) {
              final compact = constraints.maxWidth < 560;
              return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(14),
                      child: SizedBox(
                          width: compact ? 88 : 120,
                          height: compact ? 126 : 154,
                          child: _buildEventFlyer(event, compact ? 88 : 120)),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                          Text(
                              event.isDoor
                                  ? 'PAY AT THE DOOR'
                                  : event.isFree
                                      ? 'FREE GATHERING'
                                      : event.isRsvp
                                          ? 'RSVP'
                                          : 'PLUTO EVENTS',
                              style: const TextStyle(
                                  color: PlutoColors.orange,
                                  fontFamily: 'SourceCodePro',
                                  fontSize: 10,
                                  letterSpacing: 1)),
                          const SizedBox(height: 7),
                          Text(
                              event.title.isEmpty
                                  ? 'Upcoming Event'
                                  : event.title,
                              style: TextStyle(
                                  color: PlutoColors.ink,
                                  fontSize: compact ? 18 : 22,
                                  fontWeight: FontWeight.w800,
                                  height: 1.2)),
                          if (event.details.trim().isNotEmpty) ...[
                            const SizedBox(height: 7),
                            Text(event.details,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    color: PlutoColors.muted,
                                    fontSize: 13,
                                    height: 1.4)),
                          ],
                          if (event.isWalkIn) ...[
                            const SizedBox(height: 7),
                            Text(event.admissionLabel,
                                style: const TextStyle(
                                    color: PlutoColors.mint, fontSize: 12)),
                          ],
                          const SizedBox(height: 10),
                          Wrap(spacing: 8, runSpacing: 8, children: [
                            if (event.ticketUrl.trim().isNotEmpty)
                              ElevatedButton.icon(
                                onPressed: () => _openEvent(context, event),
                                icon: const Icon(Icons.north_east, size: 16),
                                label: Text(event.actionLabel),
                              ),
                            if (FestivalSession.instance.value
                                    .forEvent(event.id)
                                case final FestivalEntry fest)
                              OutlinedButton.icon(
                                onPressed: () => context
                                    .go('/festival/${fest.festival.slug}'),
                                icon: const Icon(Icons.festival_outlined,
                                    size: 18),
                                label: Text(fest.access.isHolder
                                    ? 'Festival hub'
                                    : 'Preview the festival'),
                              ),
                          ]),
                        ])),
                  ]);
            }),
          ),
        ),
      ),
    );
  }

  Widget _buildUpcomingEventsSection(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        const Text(
          'ON THE CALENDAR',
          style: TextStyle(
            color: _DashboardColors.cyan,
            fontSize: 11,
            fontWeight: FontWeight.w800,
            letterSpacing: 1,
          ),
        ),
        const SizedBox(height: 5),
        const Text(
          'More from Pluto',
          style: TextStyle(
            color: _DashboardColors.ink,
            fontSize: 25,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 6),
        const Text(
          'Upcoming events, drops, and gatherings from Pluto.',
          style: TextStyle(
            color: _DashboardColors.muted,
            fontSize: 14,
            height: 1.4,
          ),
        ),
        const SizedBox(height: 14),
        StreamBuilder<List<CurrentEvent>>(
          stream: _feed.events,
          initialData: _feed.events.latest,
          builder: (BuildContext context,
              AsyncSnapshot<List<CurrentEvent>> snapshot) =>
              AnimatedSwitcher(
            duration: _motion(context, 280),
            child: _eventsBody(context, snapshot),
          ),
        ),
      ],
    );
  }

  Widget _eventsBody(
      BuildContext context, AsyncSnapshot<List<CurrentEvent>> snapshot) {
            if (!snapshot.hasData && !snapshot.hasError) {
              return const _DashboardEventSkeleton(
                  key: ValueKey<String>('events-loading'));
            }

            if (!snapshot.hasData) {
              return const _DashboardStatusPanel(
                key: ValueKey<String>('events-error'),
                icon: Icons.event_busy_outlined,
                message: 'Could not load upcoming events.',
                minHeight: 130,
              );
            }

            final List<CurrentEvent> otherEvents =
                (snapshot.data ?? <CurrentEvent>[])
                    .where((CurrentEvent event) => !event.isLegacyManaFest)
                    .take(3)
                    .toList();

            if (otherEvents.isEmpty) {
              return const _DashboardEmptyState(
                key: ValueKey<String>('events-empty'),
                icon: Icons.nights_stay_outlined,
                title: 'The next drop is being planned',
                body:
                    'New Pluto gatherings will appear here when they go live. Stay tuned.',
              );
            }

            return Column(
              key: ValueKey<String>(
                  otherEvents.map((CurrentEvent e) => e.id).join(',')),
              children: otherEvents
                  .map(
                    (CurrentEvent event) =>
                        _buildEventRow(context, event: event),
                  )
                  .toList(),
            );
  }

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: _pageTheme(context),
      child: ValueListenableBuilder<FestivalSessionState>(
        valueListenable: FestivalSession.instance,
        builder: (BuildContext context, FestivalSessionState festivals, _) =>
            LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final bool isCompact = constraints.maxWidth < 600;
          final FestivalEntry? featured = _featuredFestival(festivals);
          return ListView(
            padding: EdgeInsets.fromLTRB(
              isCompact ? 16 : 24,
              isCompact ? 16 : 24,
              isCompact ? 16 : 24,
              plutoScrollBottomInset(context, 28),
            ),
            children: <Widget>[
              PlutoEntrance(child: _buildGreetingHeader(context)),
              SizedBox(height: isCompact ? 20 : 26),
              PlutoEntrance(child: _buildOverview(context, featured)),
              const SizedBox(height: 16),
              _buildQuickActions(context),
              if (featured != null && featured.access.isHolder) ...<Widget>[
                const SizedBox(height: 16),
                _DashboardPrepBand(
                  onOpenGuide: () => context
                      .go('/festival/${featured.festival.slug}?section=info'),
                  onScanQr: () => context.go('/scan-qr'),
                ),
              ],
              const SizedBox(height: 28),
              PlutoEntrance(child: _buildUpcomingEventsSection(context)),
            ],
          );
        },
      ),
      ),
    );
  }
}

class _FestivalCountdownPanel extends StatefulWidget {
  const _FestivalCountdownPanel({
    required this.entry,
    required this.onOpenHub,
  });

  final FestivalEntry entry;
  final VoidCallback onOpenHub;

  @override
  State<_FestivalCountdownPanel> createState() =>
      _FestivalCountdownPanelState();
}

class _FestivalCountdownPanelState extends State<_FestivalCountdownPanel> {
  Festival get _festival => widget.entry.festival;

  late DateTime _now;
  Timer? _timer;
  /// Last hero URL shown here, so the art paints right away; the listing is
  /// still checked in the background and a new image fades in.
  late String? _heroUrl = cachedHomeHero(_festival.id);

  /// The hero image of the first linked event listing that has one.
  Future<String?> _loadEventHero() async {
    for (final String id in _festival.eventIds) {
      try {
        final DocumentSnapshot<Map<String, dynamic>> doc =
            await FirebaseFirestore.instance
                .collection('publishedEvents')
                .doc(id)
                .get();
        final Map<String, dynamic>? data = doc.data();
        final Object? hero = data?['hero'];
        final Object? slug = data?['slug'];
        if (hero is Map && hero['assetId'] is String && slug is String) {
          return ticketingBaseUri()
              .resolve('/events/$slug/media/${hero['assetId']}')
              .toString();
        }
      } catch (_) {
        // Fall back to the hub's own hero art.
      }
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    _loadEventHero().then((String? url) {
      if (url == null) return;
      rememberHomeHero(_festival.id, url);
      if (mounted && url != _heroUrl) setState(() => _heroUrl = url);
    });
    _now = DateTime.now();
    _timer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) {
        setState(() => _now = DateTime.now());
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Widget _buildCountdown() {
    final DateTime? start = _festival.startAt;
    final bool isLive = _festival.isHappeningAt(_now);
    final bool hasEnded = _festival.hasEndedAt(_now);

    if (isLive) {
      return _CountdownMessage(
        icon: Icons.graphic_eq,
        title: '${_festival.shortName} is happening now',
        body: 'Open the festival hub for the latest schedule and updates.',
        color: _DashboardColors.green,
      );
    }

    if (hasEnded) {
      return _CountdownMessage(
        icon: Icons.favorite_outline,
        title: 'Until next time',
        body:
            'Thanks for showing up and making ${_festival.shortName} what it was.',
        color: _DashboardColors.rose,
      );
    }

    if (start == null) {
      return const _CountdownMessage(
        icon: Icons.event_outlined,
        title: 'Dates coming soon',
        body: 'The countdown starts as soon as the dates are announced.',
        color: _DashboardColors.purple,
      );
    }
    final Duration remaining = start.difference(_now);
    final int days = remaining.inDays;
    final int hours = remaining.inHours.remainder(24);
    final int minutes = remaining.inMinutes.remainder(60);

    return Semantics(
      liveRegion: true,
      label: '$days days, $hours hours, and $minutes minutes until ${_festival.shortName}',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const Text(
            'FESTIVAL WEEKEND STARTS IN',
            style: TextStyle(
              color: _DashboardColors.muted,
              fontSize: 10,
              fontWeight: FontWeight.w800,
              letterSpacing: 1,
            ),
          ),
          const SizedBox(height: 9),
          Row(
            children: <Widget>[
              Expanded(child: _CountdownUnit(value: days, label: 'Days')),
              const _CountdownDivider(),
              Expanded(child: _CountdownUnit(value: hours, label: 'Hours')),
              const _CountdownDivider(),
              Expanded(
                child: _CountdownUnit(value: minutes, label: 'Minutes'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildContent() {
    return Padding(
      padding: const EdgeInsets.all(22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                Icons.festival_outlined,
                color: _festival.accentColor,
                size: 18,
              ),
              const SizedBox(width: 7),
              Text(
                widget.entry.access.isHolder ? "YOU'RE GOING" : 'NEXT UP',
                style: TextStyle(
                  color: _festival.accentColor,
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1,
                ),
              ),
            ],
          ),
          const SizedBox(height: 7),
          Text(
            _festival.name,
            style: const TextStyle(
              color: _DashboardColors.ink,
              fontSize: 29,
              fontWeight: FontWeight.w800,
              height: 1.1,
            ),
          ),
          const SizedBox(height: 10),
          _DashboardMeta(
            icon: Icons.calendar_today_outlined,
            label: festivalDateRange(_festival.startAt, _festival.endAt),
          ),
          if (_festival.locationLabel.isNotEmpty) ...<Widget>[
            const SizedBox(height: 7),
            _DashboardMeta(
              icon: Icons.location_on_outlined,
              label: _festival.locationLabel,
            ),
          ],
          const SizedBox(height: 18),
          _buildCountdown(),
          const SizedBox(height: 18),
          ElevatedButton.icon(
            onPressed: widget.onOpenHub,
            icon: const Icon(Icons.arrow_forward, size: 18),
            label: Text(widget.entry.access.isHolder
                ? 'Open festival hub'
                : 'Preview the festival'),
          ),
        ],
      ),
    );
  }

  Widget _buildArt() {
    final Widget fallback = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            _festival.accentColor.withValues(alpha: 0.55),
            const Color(0xFF241B30),
          ],
        ),
      ),
      child: const Center(
        child: Icon(Icons.festival, size: 56, color: Color(0xCCF7F1FA)),
      ),
    );
    // Prefer the hero image from the linked event listing, so the card
    // matches the event page people bought from; else the hub's own art.
    final String url = _heroUrl ?? _festival.heroImageUrl;
    return Stack(fit: StackFit.expand, children: <Widget>[
      fallback,
      if (url.isNotEmpty)
        _FadeInImage(
          key: ValueKey<String>(url),
          image: festivalImage(url),
          fallback: fallback,
        ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: _DashboardColors.surfaceStrong,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: _festival.accentColor.withValues(alpha: 0.25),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          if (constraints.maxWidth < 540) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                SizedBox(
                  height: 154,
                  child: _buildArt(),
                ),
                _buildContent(),
              ],
            );
          }

          return SizedBox(
            height: 332,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Expanded(child: _buildContent()),
                SizedBox(
                  width: 205,
                  child: _buildArt(),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _CountdownUnit extends StatelessWidget {
  const _CountdownUnit({required this.value, required this.label});

  final int value;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          value.toString().padLeft(2, '0'),
          style: const TextStyle(
            color: _DashboardColors.ink,
            fontSize: 28,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 1),
        Text(
          label,
          style: const TextStyle(
            color: _DashboardColors.muted,
            fontSize: 11,
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    );
  }
}

class _CountdownDivider extends StatelessWidget {
  const _CountdownDivider();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 1,
      height: 42,
      margin: const EdgeInsets.symmetric(horizontal: 12),
      color: _DashboardColors.ink.withValues(alpha: 0.12),
    );
  }
}

class _CountdownMessage extends StatelessWidget {
  const _CountdownMessage({
    required this.icon,
    required this.title,
    required this.body,
    required this.color,
  });

  final IconData icon;
  final String title;
  final String body;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Icon(icon, color: color, size: 22),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                title,
                style: const TextStyle(
                  color: _DashboardColors.ink,
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                body,
                style: const TextStyle(
                  color: _DashboardColors.muted,
                  fontSize: 13,
                  height: 1.35,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _DashboardMeta extends StatelessWidget {
  const _DashboardMeta({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        Icon(icon, color: _DashboardColors.muted, size: 17),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            label,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: _DashboardColors.muted,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}

class _DashboardPointsPanel extends StatelessWidget {
  const _DashboardPointsPanel({
    super.key,
    required this.profile,
    required this.onBrowseRewards,
  });

  final UserProfile profile;
  final VoidCallback onBrowseRewards;

  String get _nextTierName {
    switch (profile.nextTierThreshold) {
      case 200:
        return 'Silver';
      case 500:
        return 'Gold';
      case 1000:
        return 'Legend';
      default:
        return '';
    }
  }

  @override
  Widget build(BuildContext context) {
    final bool isTopTier = profile.nextTierThreshold == null;
    return PlutoSurface(
      orbit: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: _DashboardColors.orange.withValues(alpha: 0.13),
                  shape: BoxShape.circle,
                  border: Border.all(
                      color: _DashboardColors.orange.withValues(alpha: .35)),
                ),
                child: const Icon(
                  Icons.toll_outlined,
                  color: _DashboardColors.orange,
                  size: 22,
                ),
              ),
              const SizedBox(width: 12),
              const Expanded(
                child: Text(
                  'Pluto Points',
                  style: TextStyle(
                    color: _DashboardColors.ink,
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: _DashboardColors.green.withValues(alpha: 0.11),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(
                    color: _DashboardColors.green.withValues(alpha: 0.24),
                  ),
                ),
                child: Text(
                  profile.tierName,
                  style: const TextStyle(
                    color: _DashboardColors.green,
                    fontSize: 11,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Semantics(
            label: '${profile.pointsBalance} available',
            excludeSemantics: true,
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: profile.pointsBalance.toDouble()),
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 650),
              curve: Curves.easeOutCubic,
              builder: (_, value, __) => Text('${value.round()} available',
                  style: const TextStyle(
                      color: _DashboardColors.ink,
                      fontSize: 38,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -1.5)),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '${profile.lifetimePoints} lifetime points earned',
            style: const TextStyle(
              color: _DashboardColors.muted,
              fontSize: 13,
            ),
          ),
          const SizedBox(height: 17),
          ClipRRect(
            borderRadius: BorderRadius.circular(999),
            child: TweenAnimationBuilder<double>(
              tween: Tween(begin: 0, end: profile.tierProgress),
              duration: MediaQuery.disableAnimationsOf(context)
                  ? Duration.zero
                  : const Duration(milliseconds: 650),
              builder: (_, value, __) => LinearProgressIndicator(
                  value: value,
                  minHeight: 8,
                  backgroundColor: const Color(0x22F7F2FF),
                  color: PlutoColors.lilac),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            isTopTier
                ? 'Top tier unlocked.'
                : '${profile.pointsToNextTier} lifetime points to $_nextTierName.',
            style: const TextStyle(
              color: _DashboardColors.muted,
              fontSize: 12,
            ),
          ),
          const SizedBox(height: 17),
          Row(
            children: <Widget>[
              Expanded(
                child: _DashboardInlineStat(
                  icon: Icons.local_activity_outlined,
                  value: '${profile.eventsAttended}',
                  label: 'Events attended',
                  color: _DashboardColors.orange,
                ),
              ),
              Container(
                width: 1,
                height: 38,
                color: _DashboardColors.ink.withValues(alpha: 0.12),
              ),
              Expanded(
                child: _DashboardInlineStat(
                  icon: Icons.workspace_premium_outlined,
                  value: profile.tierName,
                  label: 'Current tier',
                  color: _DashboardColors.green,
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton.icon(
              onPressed: onBrowseRewards,
              icon: const Icon(Icons.card_giftcard_outlined, size: 18),
              label: const Text('Browse Rewards'),
            ),
          ),
        ],
      ),
    );
  }
}

class _DashboardInlineStat extends StatelessWidget {
  const _DashboardInlineStat({
    required this.icon,
    required this.value,
    required this.label,
    required this.color,
  });

  final IconData icon;
  final String value;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: <Widget>[
        Icon(icon, color: color, size: 20),
        const SizedBox(width: 8),
        Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: _DashboardColors.ink,
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                ),
              ),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: _DashboardColors.muted,
                  fontSize: 10,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _DashboardPrepBand extends StatelessWidget {
  const _DashboardPrepBand({
    required this.onOpenGuide,
    required this.onScanQr,
  });

  final VoidCallback onOpenGuide;
  final VoidCallback onScanQr;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: _DashboardColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: _DashboardColors.cyan.withValues(alpha: 0.16),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const Text(
            'GET FESTIVAL READY',
            style: TextStyle(
              color: _DashboardColors.cyan,
              fontSize: 11,
              fontWeight: FontWeight.w800,
              letterSpacing: 1,
            ),
          ),
          const SizedBox(height: 5),
          const Text(
            'A little prep goes a long way',
            style: TextStyle(
              color: _DashboardColors.ink,
              fontSize: 22,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 15),
          LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final Widget guide = _DashboardPrepAction(
                icon: Icons.menu_book,
                color: _DashboardColors.orange,
                title: 'Read the field guide',
                body:
                    'Directions, camping essentials, and community principles.',
                actionLabel: 'Open Guide',
                onPressed: onOpenGuide,
              );
              final Widget scan = _DashboardPrepAction(
                icon: Icons.qr_code_scanner,
                color: _DashboardColors.green,
                title: 'Check in and earn',
                body:
                    'Scan festival QR codes at the venue to collect Pluto Points.',
                actionLabel: 'Scan QR',
                onPressed: onScanQr,
              );

              if (constraints.maxWidth < 700) {
                return Column(
                  children: <Widget>[
                    guide,
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 14),
                      child: Divider(color: Color(0x1FF7F1FA), height: 1),
                    ),
                    scan,
                  ],
                );
              }

              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(child: guide),
                  Container(
                    width: 1,
                    height: 118,
                    margin: const EdgeInsets.symmetric(horizontal: 20),
                    color: _DashboardColors.ink.withValues(alpha: 0.12),
                  ),
                  Expanded(child: scan),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}

class _DashboardPrepAction extends StatelessWidget {
  const _DashboardPrepAction({
    required this.icon,
    required this.color,
    required this.title,
    required this.body,
    required this.actionLabel,
    required this.onPressed,
  });

  final IconData icon;
  final Color color;
  final String title;
  final String body;
  final String actionLabel;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Icon(icon, color: color, size: 22),
        ),
        const SizedBox(width: 13),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                title,
                style: const TextStyle(
                  color: _DashboardColors.ink,
                  fontSize: 17,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 5),
              Text(
                body,
                style: const TextStyle(
                  color: _DashboardColors.muted,
                  fontSize: 13,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 4),
              TextButton.icon(
                onPressed: onPressed,
                icon: const Icon(Icons.arrow_forward, size: 16),
                label: Text(actionLabel),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _DashboardStatusPanel extends StatelessWidget {
  const _DashboardStatusPanel({
    super.key,
    required this.icon,
    required this.message,
    this.minHeight = 310,
  });

  final IconData icon;
  final String message;
  final double minHeight;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      constraints: BoxConstraints(minHeight: minHeight),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: _DashboardColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: _DashboardColors.rose.withValues(alpha: 0.2),
        ),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          Icon(icon, color: _DashboardColors.rose, size: 28),
          const SizedBox(height: 10),
          Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: _DashboardColors.muted,
              fontSize: 14,
            ),
          ),
        ],
      ),
    );
  }
}

class _DashboardPanelSkeleton extends StatelessWidget {
  const _DashboardPanelSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      constraints: const BoxConstraints(minHeight: 310),
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        color: _DashboardColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0x1FD9A7FF)),
      ),
      child: const Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _SkeletonBlock(width: 150, height: 22),
          SizedBox(height: 28),
          _SkeletonBlock(width: 190, height: 36),
          SizedBox(height: 12),
          _SkeletonBlock(width: double.infinity, height: 12),
          SizedBox(height: 34),
          _SkeletonBlock(width: double.infinity, height: 54),
          SizedBox(height: 38),
          _SkeletonBlock(width: double.infinity, height: 46),
        ],
      ),
    );
  }
}

class _DashboardEventSkeleton extends StatelessWidget {
  const _DashboardEventSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 132,
      padding: const EdgeInsets.all(13),
      decoration: BoxDecoration(
        color: _DashboardColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0x1FD9A7FF)),
      ),
      child: const Row(
        children: <Widget>[
          _SkeletonBlock(width: 106, height: 106),
          SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                _SkeletonBlock(width: 180, height: 20),
                SizedBox(height: 12),
                _SkeletonBlock(width: double.infinity, height: 13),
                SizedBox(height: 8),
                _SkeletonBlock(width: 220, height: 13),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SkeletonBlock extends StatelessWidget {
  const _SkeletonBlock({required this.width, required this.height});

  final double width;
  final double height;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: _DashboardColors.ink.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(6),
      ),
    );
  }
}

class _DashboardEmptyState extends StatelessWidget {
  const _DashboardEmptyState({
    super.key,
    required this.icon,
    required this.title,
    required this.body,
  });

  final IconData icon;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: _DashboardColors.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: _DashboardColors.cyan.withValues(alpha: 0.16),
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(icon, color: _DashboardColors.cyan, size: 25),
          const SizedBox(width: 13),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  title,
                  style: const TextStyle(
                    color: _DashboardColors.ink,
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  body,
                  style: const TextStyle(
                    color: _DashboardColors.muted,
                    fontSize: 14,
                    height: 1.4,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A network image saved on the device (Android/iOS; the browser caches it on
/// the web) that fades in once decoded. A saved copy decodes almost at once.
class _FadeInImage extends StatelessWidget {
  const _FadeInImage({
    super.key,
    required this.image,
    this.width,
    this.height,
    this.fallback,
  });

  final ImageProvider image;
  final double? width;
  final double? height;
  final Widget? fallback;

  @override
  Widget build(BuildContext context) {
    final bool still = MediaQuery.disableAnimationsOf(context);
    return Image(
      image: image,
      width: width,
      height: height,
      fit: BoxFit.cover,
      gaplessPlayback: true,
      errorBuilder: (_, __, ___) =>
          fallback ?? SizedBox(width: width, height: height),
      frameBuilder: (_, Widget child, int? frame, bool synchronous) {
        if (synchronous || still) return child;
        return AnimatedOpacity(
          opacity: frame == null ? 0 : 1,
          duration: const Duration(milliseconds: 260),
          curve: Curves.easeOut,
          child: child,
        );
      },
    );
  }
}
