import 'dart:async';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import 'src/background/pluto_background.dart';
import 'src/event_checkout_link.dart';
import 'src/festival/festival_image_cache.dart';
import 'src/festival/festival_lineup.dart';
import 'src/festival/festival_map.dart';
import 'src/festival/festival_models.dart';
import 'src/festival/festival_repository.dart';
import 'src/festival/festival_schedule.dart';
import 'src/festival/festival_schedule_grid.dart';
import 'src/festival/festival_session.dart';
import 'src/festival/festival_vendors.dart';
import 'src/festival/festival_view_prefs.dart';
import 'src/festival/replay_stream.dart';
import 'src/html_open_link.dart';
import 'src/native_environment.dart';
import 'src/nav_bar/nav_bar.dart';
import 'src/theme/pluto_ui.dart';

/// The festival section of the app.
///
/// `/festival` lists the festivals the person can open; `/festival/{slug}` is
/// one festival's hub. Ticket holders see everything that is published;
/// everyone else (signed out included) gets preview mode: public features
/// plus a "Get tickets" prompt.
class FestivalHubPage extends StatelessWidget {
  const FestivalHubPage({super.key, this.slug, this.section});

  final String? slug;

  /// Opens on this section (e.g. "info"), from links like the home page's
  /// "Open guide".
  final String? section;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<User?>(
      stream: FirebaseAuth.instance.authStateChanges(),
      initialData: FirebaseAuth.instance.currentUser,
      builder: (BuildContext context, AsyncSnapshot<User?> auth) {
        final User? user = auth.data;
        final Widget content = ValueListenableBuilder<FestivalSessionState>(
          valueListenable: FestivalSession.instance,
          builder: (BuildContext context, FestivalSessionState state, _) =>
              _buildContent(context, state, user),
        );
        if (user != null) return content;
        // Signed-out previews render outside the signed-in shell.
        return Scaffold(
          appBar: const NavBar(isDarkModeBtnVisible: true),
          body: Stack(
            children: <Widget>[
              const PlutoBackground(),
              Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1080),
                  child: content,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildContent(
    BuildContext context,
    FestivalSessionState state,
    User? user,
  ) {
    if (!state.isLoaded) {
      return const Center(child: CircularProgressIndicator());
    }
    final String? slug = this.slug;
    if (slug == null) {
      return _FestivalPicker(
        entries: state.navEntries.isEmpty ? state.entries : state.navEntries,
      );
    }
    final FestivalEntry? entry = state.bySlug(slug);
    if (entry == null) {
      return _CenteredMessage(
        icon: Icons.festival_outlined,
        title: 'This festival isn’t open yet',
        body: 'Check back soon, or explore upcoming Pluto events.',
        action: TextButton.icon(
          onPressed: () => htmlNavigateTo('/events'),
          icon: const Icon(Icons.explore_outlined),
          label: const Text('Explore events'),
        ),
      );
    }
    return _FestivalHub(
      key: ValueKey<String>('${entry.festival.id}-${entry.access.name}'),
      entry: entry,
      uid: user?.uid,
      initialSection: _HubSection.values
          .where((_HubSection s) => s.name == section)
          .firstOrNull,
    );
  }
}

// -----------------------------------------------------------------------------
// Picker (more than one festival, or none)

class _FestivalPicker extends StatelessWidget {
  const _FestivalPicker({required this.entries});

  final List<FestivalEntry> entries;

  @override
  Widget build(BuildContext context) {
    if (entries.isEmpty) {
      return const _CenteredMessage(
        icon: Icons.festival_outlined,
        title: 'No festivals right now',
        body: 'When you get a ticket to a Pluto festival, its guide shows up here with the lineup, schedule and updates.',
      );
    }
    if (entries.length == 1) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (context.mounted) {
          context.go('/festival/${entries.single.festival.slug}');
        }
      });
      return const Center(child: CircularProgressIndicator());
    }
    return ListView(
      padding: EdgeInsets.fromLTRB(16, 20, 16, plutoScrollBottomInset(context)),
      children: <Widget>[
        const _Eyebrow(text: 'YOUR FESTIVALS', color: PlutoColors.lilac),
        const SizedBox(height: 6),
        const Text(
          'Pick a festival',
          style: TextStyle(fontSize: 30, fontWeight: FontWeight.w900),
        ),
        const SizedBox(height: 18),
        for (final FestivalEntry entry in entries)
          Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: PlutoSurface(
              padding: EdgeInsets.zero,
              borderColor: entry.festival.accentColor.withValues(alpha: 0.35),
              child: PlutoPressable(
                onTap: () => context.go('/festival/${entry.festival.slug}'),
                child: ListTile(
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 12,
                  ),
                  leading: Icon(
                    Icons.festival,
                    color: entry.festival.accentColor,
                    size: 32,
                  ),
                  title: Text(
                    entry.festival.name,
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                  subtitle: Text(
                    festivalDateRange(
                      entry.festival.startAt,
                      entry.festival.endAt,
                    ),
                  ),
                  trailing: const Icon(Icons.chevron_right),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// Hub

enum _HubSection { overview, lineup, schedule, map, vendors, info, updates }

extension on _HubSection {
  String get label => switch (this) {
    _HubSection.overview => 'Overview',
    _HubSection.lineup => 'Lineup',
    _HubSection.schedule => 'Schedule',
    _HubSection.map => 'Map',
    _HubSection.vendors => 'Food & vendors',
    _HubSection.info => 'Info',
    _HubSection.updates => 'Updates',
  };

  IconData get icon => switch (this) {
    _HubSection.overview => Icons.festival_outlined,
    _HubSection.lineup => Icons.queue_music,
    _HubSection.schedule => Icons.schedule,
    _HubSection.map => Icons.map_outlined,
    _HubSection.vendors => Icons.restaurant,
    _HubSection.info => Icons.menu_book_outlined,
    _HubSection.updates => Icons.campaign_outlined,
  };

  FestivalFeature? get feature => switch (this) {
    _HubSection.overview => null,
    _HubSection.lineup => FestivalFeature.lineup,
    _HubSection.schedule => FestivalFeature.schedule,
    _HubSection.map => FestivalFeature.map,
    _HubSection.vendors => FestivalFeature.vendors,
    _HubSection.info => FestivalFeature.info,
    _HubSection.updates => FestivalFeature.updates,
  };
}

class _FestivalHub extends StatefulWidget {
  const _FestivalHub({
    super.key,
    required this.entry,
    required this.uid,
    this.initialSection,
  });

  final FestivalEntry entry;
  final String? uid;
  final _HubSection? initialSection;

  @override
  State<_FestivalHub> createState() => _FestivalHubState();
}

class _FestivalHubState extends State<_FestivalHub> {
  final FestivalRepository _repository = FestivalSession.instance.repository;
  late _HubSection _section = widget.initialSection ?? _HubSection.overview;
  Timer? _clock;
  DateTime _now = DateTime.now();

  // Null when the viewer can't read the feature (the rules would refuse).
  // ignore: use_late_for_private_fields_and_variables
  Stream<List<FestivalArtist>>? _artists;
  Stream<List<FestivalSet>>? _sets;
  // ignore: use_late_for_private_fields_and_variables
  Stream<List<FestivalStage>>? _stages;
  // ignore: use_late_for_private_fields_and_variables
  Stream<List<FestivalInfoSection>>? _info;
  Stream<List<FestivalUpdate>>? _updates;
  // ignore: use_late_for_private_fields_and_variables
  Stream<List<FestivalMapPin>>? _mapPins;
  // ignore: use_late_for_private_fields_and_variables
  Stream<List<FestivalVendor>>? _vendors;
  Stream<Set<String>>? _favorites;

  /// A pin to select when the map opens ("Show on map" from a vendor).
  String? _focusPinId;
  StreamSubscription<List<ConnectivityResult>>? _connectivity;
  StreamSubscription<List<FestivalArtist>>? _prefetch;
  bool _offline = false;

  Festival get _festival => widget.entry.festival;
  FestivalAccessLevel get _access => widget.entry.access;
  bool get _isAdmin => _access == FestivalAccessLevel.admin;
  Color get _accent => _festival.accentColor;

  /// Shown in the section bar (locked when holders-only for previewers).
  bool _isListed(FestivalFeature feature) =>
      _isAdmin || _festival.feature(feature).published;

  /// This viewer may read the feature's content.
  bool _canRead(FestivalFeature feature) {
    if (_isAdmin) return true;
    final FestivalFeatureSettings settings = _festival.feature(feature);
    return settings.published && (!settings.holdersOnly || _access.isHolder);
  }

  @override
  void initState() {
    super.initState();
    final String id = _festival.id;
    final bool drafts = _isAdmin;
    // Only subscribe to what the rules let this viewer read.
    if (_canRead(FestivalFeature.lineup) ||
        _canRead(FestivalFeature.schedule)) {
      _artists = _replay(_repository.watchArtists(id, includeDrafts: drafts));
    }
    if (_canRead(FestivalFeature.schedule)) {
      _sets = _replay(_repository.watchSets(id, includeDrafts: drafts));
      _stages = _replay(_repository.watchStages(id));
    }
    if (_canRead(FestivalFeature.info)) {
      _info = _replay(_repository.watchInfo(id, access: _access));
    }
    if (_canRead(FestivalFeature.updates)) {
      _updates = _replay(_repository.watchUpdates(id, includeDrafts: drafts));
    }
    if (_canRead(FestivalFeature.map)) {
      _mapPins = _replay(_repository.watchMapPins(id, includeDrafts: drafts));
    }
    if (_canRead(FestivalFeature.vendors)) {
      _vendors = _replay(_repository.watchVendors(id, includeDrafts: drafts));
    }
    _watchConnectivity();
    _saveImagesForOffline();
    if (widget.uid != null) {
      _favorites = _replay(
        _repository.watchFavoriteSetIds(id, widget.uid!),
      );
    }
    _clock = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() => _now = DateTime.now());
    });
  }

  @override
  void dispose() {
    _clock?.cancel();
    _connectivity?.cancel();
    _prefetch?.cancel();
    _scroll.dispose();
    for (final ReplayStream<Object?> stream in _replays) {
      stream.close();
    }
    super.dispose();
  }

  final List<ReplayStream<Object?>> _replays = <ReplayStream<Object?>>[];

  /// One Firestore listener per collection for the hub's lifetime. Sections
  /// come and go (and overlap while they cross-fade), so each new listener
  /// must get the latest snapshot straight away instead of waiting for the
  /// next change, which is what left tabs spinning.
  Stream<T> _replay<T>(Stream<T> source) {
    final ReplayStream<T> stream = ReplayStream<T>(source);
    _replays.add(stream);
    return stream;
  }

  /// Shows a quiet "offline" note; Firestore keeps serving saved content.
  void _watchConnectivity() {
    void apply(List<ConnectivityResult> results) {
      final bool offline =
          results.isNotEmpty &&
          results.every((ConnectivityResult r) => r == ConnectivityResult.none);
      if (mounted && offline != _offline) setState(() => _offline = offline);
    }

    try {
      Connectivity().checkConnectivity().then(apply, onError: (_) {});
      _connectivity = Connectivity().onConnectivityChanged.listen(
        apply,
        onError: (_) {},
      );
    } catch (_) {
      // Connectivity isn't available in every environment (tests).
    }
  }

  /// Saves the hero art, site map and artist photos to this device so the
  /// hub still looks right with no signal at the venue.
  void _saveImagesForOffline() {
    unawaited(
      prefetchFestivalImages(<String>[
        _festival.heroImageUrl,
        if (_canRead(FestivalFeature.map)) ...<String>[
          _festival.mapImageUrl,
          _festival.satelliteImageUrl,
        ],
      ]),
    );
    final Stream<List<FestivalArtist>>? artists = _artists;
    if (artists == null) return;
    _prefetch = artists.listen((List<FestivalArtist> list) {
      unawaited(
        prefetchFestivalImages(list.map((FestivalArtist a) => a.imageUrl)),
      );
      _prefetch?.cancel();
    }, onError: (_) {});
  }

  List<_HubSection> get _sections => <_HubSection>[
    _HubSection.overview,
    for (final _HubSection s in _HubSection.values.skip(1))
      if (_isListed(s.feature!)) s,
  ];

  Future<void> _openTickets() async {
    if (_festival.ticketUrl.isEmpty) return;
    await openEventCheckout(_festival.ticketUrl);
  }

  Future<void> _toggleFavorite(String setId, Set<String> current) async {
    final String? uid = widget.uid;
    if (uid == null) {
      _promptSignUp('Create a free account to build your own schedule.');
      return;
    }
    final Set<String> next = Set<String>.of(current);
    if (!next.remove(setId)) next.add(setId);
    try {
      await _repository.saveFavoriteSetIds(_festival.id, uid, next);
    } catch (_) {
      _snack('Could not save your schedule. Try again.');
    }
  }

  /// Starred sets can go to a calendar app only when the schedule is public:
  /// the feed is served without sign-in.
  bool get _canExportCalendar =>
      _festival.status == FestivalStatus.live &&
      _festival.feature(FestivalFeature.schedule).published &&
      !_festival.feature(FestivalFeature.schedule).holdersOnly;

  void _addToCalendar(Set<String> starred) {
    final List<String> ids = starred.toList()..sort();
    final Uri feed = festivalCalendarUri(ticketingBaseUri(), _festival.id, ids);
    final Uri webcal = feed.replace(scheme: 'webcal');
    Future<void> open(Uri uri) async {
      Navigator.of(context).pop();
      final bool ok = await launchUrl(
        uri,
        mode: LaunchMode.externalApplication,
        webOnlyWindowName: '_blank',
      );
      if (!ok) _snack('Could not open your calendar app.');
    }

    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (BuildContext sheetContext) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Text(
                  'Add ${ids.length} starred ${ids.length == 1 ? 'set' : 'sets'} to your calendar',
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const Padding(
                padding: EdgeInsets.fromLTRB(8, 6, 8, 10),
                child: Text(
                  'Subscribing keeps set times up to date if they change. '
                  'Star more sets later? Add them again.',
                  style: TextStyle(color: PlutoColors.muted, height: 1.35),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.event_available),
                title: const Text('Apple Calendar or Outlook'),
                subtitle: const Text('Subscribe'),
                onTap: () => open(webcal),
              ),
              ListTile(
                leading: const Icon(Icons.calendar_month),
                title: const Text('Google Calendar'),
                subtitle: const Text('Subscribe'),
                onTap: () => open(
                  Uri.https('calendar.google.com', '/calendar/render', <String, String>{
                    'cid': webcal.toString(),
                  }),
                ),
              ),
              ListTile(
                leading: const Icon(Icons.download),
                title: const Text('Download calendar file'),
                subtitle: const Text('.ics, a one-time copy'),
                onTap: () => open(feed),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _toggleFollow() async {
    if (widget.uid == null) {
      context.go('/sign-up');
      return;
    }
    try {
      await FestivalSession.instance.setFollowing(
        _festival,
        !widget.entry.isFollowing,
      );
    } catch (_) {
      _snack('Could not update. Try again.');
    }
  }

  void _promptSignUp(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        action: SnackBarAction(
          label: 'Sign up',
          onPressed: () => context.go('/sign-up'),
        ),
      ),
    );
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  final ScrollController _scroll = ScrollController();

  /// Opens a section from the top of the page (the overview's buttons sit
  /// at the bottom, so staying scrolled down would hide the new section).
  void _select(_HubSection section) {
    setState(() {
      _section = section;
      if (section != _HubSection.map) _focusPinId = null;
    });
    if (!_scroll.hasClients || _scroll.offset == 0) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      _scroll.jumpTo(0);
    } else {
      _scroll.animateTo(
        0,
        duration: const Duration(milliseconds: 320),
        curve: Curves.easeOutCubic,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final List<_HubSection> sections = _sections;
    final _HubSection section = sections.contains(_section)
        ? _section
        : _HubSection.overview;
    return PopScope(
      // Back from a section returns to the overview first.
      canPop: section == _HubSection.overview,
      onPopInvokedWithResult: (bool didPop, Object? _) {
        if (!didPop) _select(_HubSection.overview);
      },
      child: Theme(
      data: Theme.of(context).copyWith(
        colorScheme: Theme.of(context).colorScheme.copyWith(secondary: _accent),
      ),
      child: LayoutBuilder(
        builder: (BuildContext context, BoxConstraints constraints) {
          final double edge = constraints.maxWidth < 600 ? 16 : 24;
          return ListView(
            controller: _scroll,
            padding: EdgeInsets.fromLTRB(
              edge,
              edge,
              edge,
              plutoScrollBottomInset(context, 24),
            ),
            children: <Widget>[
              // The festival card is the overview's; sections get the room.
              AnimatedSize(
                duration: _motion(context, 260),
                curve: Curves.easeOutCubic,
                alignment: Alignment.topCenter,
                child: section == _HubSection.overview
                    ? Padding(
                        padding: const EdgeInsets.only(bottom: 16),
                        child: PlutoEntrance(child: _buildHeader(context)),
                      )
                    : const SizedBox(width: double.infinity),
              ),
              // Sections open from the overview's buttons; inside one, a
              // single way back keeps the page uncluttered.
              AnimatedSwitcher(
                duration: _motion(context, 220),
                child: section == _HubSection.overview
                    ? const SizedBox(width: double.infinity, height: 4)
                    : Padding(
                        key: ValueKey<_HubSection>(section),
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Row(
                          children: <Widget>[
                            TextButton.icon(
                              onPressed: () => _select(_HubSection.overview),
                              icon: const Icon(Icons.arrow_back, size: 18),
                              label: const Text('Overview'),
                            ),
                            const Spacer(),
                            Icon(section.icon, size: 18, color: _accent),
                            const SizedBox(width: 8),
                            Text(
                              section.label,
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 16,
                              ),
                            ),
                            const SizedBox(width: 4),
                          ],
                        ),
                      ),
              ),
              const SizedBox(height: 12),
              AnimatedSwitcher(
                duration: _motion(context, 260),
                child: _offline
                    ? const Padding(
                        padding: EdgeInsets.only(bottom: 12),
                        child: _OfflineNote(),
                      )
                    : const SizedBox(width: double.infinity),
              ),
              if (_isAdmin && section.feature != null)
                _AdminDraftNote(festival: _festival, feature: section.feature!),
              AnimatedSwitcher(
                duration: _motion(context, 280),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                transitionBuilder: (Widget child, Animation<double> animation) =>
                    FadeTransition(
                      opacity: animation,
                      child: SlideTransition(
                        position: Tween<Offset>(
                          begin: const Offset(0, .025),
                          end: Offset.zero,
                        ).animate(animation),
                        child: child,
                      ),
                    ),
                layoutBuilder: (Widget? current, List<Widget> previous) =>
                    Stack(
                      alignment: Alignment.topCenter,
                      children: <Widget>[...previous, ?current],
                    ),
                child: KeyedSubtree(
                  key: ValueKey<_HubSection>(section),
                  child: _buildSection(context, section),
                ),
              ),
            ],
          );
        },
      ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Header

  Widget _buildHeader(BuildContext context) {
    final bool holder = _access.isHolder;
    final String badge = switch (_access) {
      FestivalAccessLevel.admin =>
        _festival.status == FestivalStatus.draft
            ? 'Admin view · Draft'
            : 'Admin view',
      FestivalAccessLevel.holder => 'You’re going',
      FestivalAccessLevel.preview => 'Preview',
    };
    return PlutoSurface(
      orbit: true,
      padding: EdgeInsets.zero,
      borderColor: _accent.withValues(alpha: 0.35),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (_festival.heroImageUrl.isNotEmpty)
            SizedBox(
              height: 170,
              child: Hero(
                tag: 'festival-hero-${_festival.id}',
                child: Image(
                  image: festivalImage(_festival.heroImageUrl),
                  fit: BoxFit.cover,
                  semanticLabel: '${_festival.name} artwork',
                  frameBuilder: _fadeInFrame,
                  errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.all(22),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                _Badge(
                  label: badge,
                  color: holder ? PlutoColors.mint : PlutoColors.lilac,
                  icon: holder
                      ? Icons.confirmation_number
                      : Icons.visibility_outlined,
                ),
                const SizedBox(height: 12),
                Semantics(
                  header: true,
                  child: Text(
                    _festival.name,
                    style: const TextStyle(
                      fontSize: 32,
                      fontWeight: FontWeight.w900,
                      height: 1.1,
                      color: PlutoColors.ink,
                    ),
                  ),
                ),
                if (_festival.tagline.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 8),
                  Text(
                    _festival.tagline,
                    style: const TextStyle(
                      color: PlutoColors.muted,
                      fontSize: 15,
                      height: 1.4,
                    ),
                  ),
                ],
                const SizedBox(height: 14),
                Wrap(
                  spacing: 18,
                  runSpacing: 8,
                  children: <Widget>[
                    _Meta(
                      icon: Icons.calendar_today_outlined,
                      label: festivalDateRange(
                        _festival.startAt,
                        _festival.endAt,
                      ),
                      color: _accent,
                    ),
                    if (_festival.locationLabel.isNotEmpty)
                      _Meta(
                        icon: Icons.location_on_outlined,
                        label: _festival.locationLabel,
                        color: _accent,
                      ),
                  ],
                ),
                const SizedBox(height: 18),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: <Widget>[
                    if (holder)
                      FilledButton.icon(
                        onPressed: () => context.go('/tickets'),
                        icon: const Icon(Icons.qr_code_2),
                        label: const Text('My tickets'),
                      )
                    else if (_festival.ticketUrl.isNotEmpty)
                      FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: _accent,
                          foregroundColor: const Color(0xFF1B1222),
                        ),
                        onPressed: _openTickets,
                        icon: const Icon(Icons.local_activity_outlined),
                        label: const Text('Get tickets'),
                      ),
                    if (_access == FestivalAccessLevel.preview)
                      OutlinedButton.icon(
                        onPressed: _toggleFollow,
                        icon: Icon(
                          widget.entry.isFollowing
                              ? Icons.check
                              : Icons.add_alert_outlined,
                        ),
                        label: Text(
                          widget.uid == null
                              ? 'Sign up to follow'
                              : widget.entry.isFollowing
                              ? 'Following'
                              : 'Follow',
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Sections

  Widget _buildSection(BuildContext context, _HubSection section) {
    final FestivalFeature? feature = section.feature;
    if (feature != null && !_canRead(feature)) {
      return _LockedPanel(
        feature: feature,
        accent: _accent,
        onGetTickets: _festival.ticketUrl.isEmpty ? null : _openTickets,
      );
    }
    return switch (section) {
      _HubSection.overview => _buildOverview(context),
      _HubSection.lineup => _buildLineup(context),
      _HubSection.schedule => _buildSchedule(context),
      _HubSection.map => _buildMap(context),
      _HubSection.vendors => _buildVendors(context),
      _HubSection.info => _buildInfo(context),
      _HubSection.updates => _buildUpdates(context),
    };
  }

  Widget _buildOverview(BuildContext context) {
    final List<FestivalFeature> locked = <FestivalFeature>[
      for (final FestivalFeature f in <FestivalFeature>[
        FestivalFeature.lineup,
        FestivalFeature.schedule,
        FestivalFeature.map,
        FestivalFeature.vendors,
        FestivalFeature.info,
        FestivalFeature.updates,
      ])
        if (_isListed(f) && !_canRead(f)) f,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _buildStatusCard(),
        if (_sets != null)
          _StreamSection<List<FestivalSet>>(
            stream: _sets!,
            builder: (List<FestivalSet> sets) {
              final FestivalNowPlaying playing = nowPlaying(sets, _now);
              if (playing.isEmpty) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(top: 14),
                child: _buildNowPlaying(playing),
              );
            },
          ),
        if (_updates != null)
          _StreamSection<List<FestivalUpdate>>(
            stream: _updates!,
            builder: (List<FestivalUpdate> updates) {
              if (updates.isEmpty) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(top: 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    const _Eyebrow(
                      text: 'LATEST UPDATE',
                      color: PlutoColors.lilac,
                    ),
                    const SizedBox(height: 8),
                    Semantics(
                      button: true,
                      hint: 'Opens all updates',
                      child: PlutoPressable(
                        onTap: () => _select(_HubSection.updates),
                        child: _UpdateCard(
                          update: updates.first,
                          accent: _accent,
                          now: _now,
                        ),
                      ),
                    ),
                    if (updates.length > 1)
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton(
                          onPressed: () => _select(_HubSection.updates),
                          child: Text('See all ${updates.length} updates'),
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        if (locked.isNotEmpty) ...<Widget>[
          const SizedBox(height: 14),
          _UnlockCard(
            features: locked,
            accent: _accent,
            onGetTickets: _festival.ticketUrl.isEmpty ? null : _openTickets,
          ),
        ],
        const SizedBox(height: 14),
        _QuickLinks(
          // Updates are reached from the section bar or the latest update
          // card above, so they don't need a tile here.
          sections: _sections
              .skip(1)
              .where((_HubSection s) => s != _HubSection.updates)
              .toList(),
          accent: _accent,
          onSelected: _select,
        ),
      ],
    );
  }

  Widget _buildStatusCard() {
    final DateTime? start = _festival.startAt;
    final (IconData, String, String) status;
    if (_festival.isHappeningAt(_now)) {
      status = (
        Icons.graphic_eq,
        '${_festival.shortName} is happening now',
        'Check the schedule for what’s on and what’s next.',
      );
    } else if (_festival.hasEndedAt(_now)) {
      status = (
        Icons.favorite_outline,
        'Thanks for coming',
        'This guide stays up for two weeks after the festival.',
      );
    } else if (start != null) {
      final Duration left = start.difference(_now);
      final int days = left.inDays;
      status = (
        Icons.hourglass_bottom,
        days >= 1
            ? '$days day${days == 1 ? '' : 's'} to go'
            : '${left.inHours} hour${left.inHours == 1 ? '' : 's'} to go',
        'Starts ${festivalWeekday(start)}, ${festivalShortDate(start)} at ${festivalTimeLabel(start)}.',
      );
    } else {
      status = (
        Icons.event_outlined,
        'Dates coming soon',
        'Follow along here as the festival comes together.',
      );
    }
    return PlutoSurface(
      padding: const EdgeInsets.all(18),
      child: Row(
        children: <Widget>[
          _IconTile(icon: status.$1, color: _accent),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  status.$2,
                  style: const TextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  status.$3,
                  style: const TextStyle(
                    color: PlutoColors.muted,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNowPlaying(FestivalNowPlaying playing) {
    return _StreamSection<List<FestivalStage>>(
      stream: _stages!,
      builder: (List<FestivalStage> stages) =>
          _StreamSection<List<FestivalArtist>>(
            stream: _artists!,
            builder: (List<FestivalArtist> artists) => PlutoSurface(
              padding: const EdgeInsets.all(18),
              borderColor: _accent.withValues(alpha: 0.4),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  if (playing.onNow.isNotEmpty) ...<Widget>[
                    _Eyebrow(text: 'ON NOW', color: _accent),
                    const SizedBox(height: 8),
                    for (final FestivalSet set in playing.onNow)
                      _SetRow(
                        set: set,
                        artists: artists,
                        stages: stages,
                        accent: _accent,
                        isLive: true,
                      ),
                  ],
                  if (playing.upNext.isNotEmpty) ...<Widget>[
                    if (playing.onNow.isNotEmpty) const SizedBox(height: 12),
                    const _Eyebrow(text: 'UP NEXT', color: PlutoColors.lilac),
                    const SizedBox(height: 8),
                    for (final FestivalSet set in playing.upNext)
                      _SetRow(
                        set: set,
                        artists: artists,
                        stages: stages,
                        accent: _accent,
                      ),
                  ],
                ],
              ),
            ),
          ),
    );
  }

  Widget _buildLineup(BuildContext context) {
    return _StreamSection<List<FestivalArtist>>(
      stream: _artists!,
      builder: (List<FestivalArtist> artists) {
        if (artists.isEmpty) {
          return const _EmptyPanel(
            icon: Icons.queue_music,
            title: 'Lineup coming soon',
            body: 'Artists will show up here as they’re announced.',
          );
        }
        return _LineupView(
          artists: artists,
          accent: _accent,
          showDrafts: _isAdmin,
          onOpen: (FestivalArtist artist) => _showArtist(context, artist),
        );
      },
    );
  }

  /// Builds with the viewer's starred set ids, live; empty when signed out
  /// (starring then asks them to sign up).
  Widget _favoriteAware(Widget Function(Set<String> starred) builder) {
    final Stream<Set<String>>? favorites = _favorites;
    if (favorites == null) return builder(const <String>{});
    return StreamBuilder<Set<String>>(
      stream: favorites,
      initialData: favorites is ReplayStream<Set<String>>
          ? favorites.latest
          : null,
      builder: (BuildContext context, AsyncSnapshot<Set<String>> fav) =>
          builder(fav.data ?? const <String>{}),
    );
  }

  void _showArtist(BuildContext context, FestivalArtist artist) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (BuildContext sheetContext) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.85,
          ),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
            children: <Widget>[
              if (artist.imageUrl.isNotEmpty) ...<Widget>[
                ClipRRect(
                  borderRadius: BorderRadius.circular(22),
                  child: AspectRatio(
                    aspectRatio: 16 / 10,
                    child: Hero(
                      tag: 'artist-${artist.id}',
                      child: Image(
                        image: festivalImage(artist.imageUrl),
                        fit: BoxFit.cover,
                        semanticLabel: artist.name,
                        errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
              ],
              Text(
                artist.name,
                style: const TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.w900,
                ),
              ),
              if (artist.genres.isNotEmpty) ...<Widget>[
                const SizedBox(height: 4),
                Text(artist.genres, style: TextStyle(color: _accent)),
              ],
              if (artist.bio.isNotEmpty) ...<Widget>[
                const SizedBox(height: 14),
                Text(
                  artist.bio,
                  style: const TextStyle(
                    color: PlutoColors.muted,
                    height: 1.5,
                    fontSize: 15,
                  ),
                ),
              ],
              if (_sets != null)
                _StreamSection<List<FestivalSet>>(
                  stream: _sets!,
                  builder: (List<FestivalSet> sets) {
                    final List<FestivalSet> theirs = sets
                        .where(
                          (FestivalSet s) => s.artistIds.contains(artist.id),
                        )
                        .toList();
                    if (theirs.isEmpty) return const SizedBox.shrink();
                    return _StreamSection<List<FestivalStage>>(
                      stream: _stages!,
                      builder: (List<FestivalStage> stages) => Padding(
                        padding: const EdgeInsets.only(top: 18),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            const _Eyebrow(
                              text: 'PLAYING',
                              color: PlutoColors.lilac,
                            ),
                            const SizedBox(height: 6),
                            _favoriteAware(
                              (Set<String> starred) => Column(
                                children: <Widget>[
                                  for (final FestivalSet set in theirs)
                                    _SetRow(
                                      set: set,
                                      artists: <FestivalArtist>[artist],
                                      stages: stages,
                                      accent: _accent,
                                      showDay: true,
                                      isLive: isSetLive(set, _now),
                                      isOver: isSetOver(set, _now),
                                      isFavorite: starred.contains(set.id),
                                      onToggleFavorite: () =>
                                          _toggleFavorite(set.id, starred),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              if (artist.links.isNotEmpty) ...<Widget>[
                const SizedBox(height: 18),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: <Widget>[
                    for (final FestivalLink link in artist.links)
                      OutlinedButton.icon(
                        onPressed: () => htmlOpenLink(link.url),
                        icon: const Icon(Icons.north_east, size: 16),
                        label: Text(link.label),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// A set's details: who's playing (photo and bio), when and where, and a
  /// star to add it to My schedule.
  void _showSet(
    BuildContext context,
    FestivalSet set,
    List<FestivalStage> stages,
    List<FestivalArtist> artists,
  ) {
    FestivalStage? stage;
    for (final FestivalStage s in stages) {
      if (s.id == set.stageId) stage = s;
    }
    final List<FestivalArtist> playing = <FestivalArtist>[
      for (final String id in set.artistIds)
        for (final FestivalArtist a in artists)
          if (a.id == id) a,
    ];
    final String when = set.startAt == null
        ? 'Time to be announced'
        : '${festivalWeekday(festivalDayOf(set.startAt!))}, '
              '${festivalSetTimeRange(set)}';
    final bool live = isSetLive(set, _now);
    final Stream<Set<String>>? favorites = _favorites;

    Widget starButton(Set<String> current) {
      final bool starred = current.contains(set.id);
      final Widget icon = _StarIcon(isFavorite: starred, accent: _accent);
      final Widget label = Text(
        starred ? 'In my schedule' : 'Add to my schedule',
      );
      return SizedBox(
        width: double.infinity,
        child: starred
            ? OutlinedButton.icon(
                onPressed: () => _toggleFavorite(set.id, current),
                icon: icon,
                label: label,
              )
            : FilledButton.icon(
                onPressed: () => _toggleFavorite(set.id, current),
                icon: icon,
                label: label,
              ),
      );
    }

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (BuildContext sheetContext) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(sheetContext).height * 0.88,
          ),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
            children: <Widget>[
              Text(
                _setTitle(set, artists),
                style: const TextStyle(
                  fontSize: 26,
                  fontWeight: FontWeight.w900,
                  height: 1.15,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  Text(
                    when,
                    style: TextStyle(
                      color: live ? _accent : PlutoColors.muted,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (stage != null)
                    _Badge(label: stage.name, color: stage.color),
                  if (live) _Badge(label: 'On now', color: _accent),
                ],
              ),
              if (set.notes.isNotEmpty) ...<Widget>[
                const SizedBox(height: 10),
                Text(
                  set.notes,
                  style: const TextStyle(color: PlutoColors.muted, height: 1.4),
                ),
              ],
              const SizedBox(height: 16),
              if (favorites == null)
                starButton(const <String>{})
              else
                StreamBuilder<Set<String>>(
                  stream: favorites,
                  initialData: favorites is ReplayStream<Set<String>>
                      ? favorites.latest
                      : null,
                  builder:
                      (BuildContext context, AsyncSnapshot<Set<String>> fav) =>
                          starButton(fav.data ?? const <String>{}),
                ),
              for (final FestivalArtist artist in playing) ...<Widget>[
                const SizedBox(height: 22),
                _SetArtist(artist: artist, accent: _accent),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSchedule(BuildContext context) {
    return _StreamSection<List<FestivalStage>>(
      stream: _stages!,
      builder: (List<FestivalStage> stages) =>
          _StreamSection<List<FestivalArtist>>(
            stream: _artists!,
            builder: (List<FestivalArtist> artists) =>
                _StreamSection<List<FestivalSet>>(
                  stream: _sets!,
                  builder: (List<FestivalSet> sets) {
                    final Widget schedule = _ScheduleView(
                      sets: sets,
                      stages: stages,
                      artists: artists,
                      accent: _accent,
                      now: _now,
                      showDrafts: _isAdmin,
                      favorites: const <String>{},
                      signedIn: widget.uid != null,
                      onToggleFavorite: _toggleFavorite,
                      onOpenSet: (FestivalSet set) =>
                          _showSet(context, set, stages, artists),
                    );
                    if (_favorites == null) return schedule;
                    final Stream<Set<String>> favorites = _favorites!;
                    return StreamBuilder<Set<String>>(
                      stream: favorites,
                      initialData: favorites is ReplayStream<Set<String>>
                          ? favorites.latest
                          : null,
                      builder:
                          (
                            BuildContext context,
                            AsyncSnapshot<Set<String>> fav,
                          ) => _ScheduleView(
                            sets: sets,
                            stages: stages,
                            artists: artists,
                            accent: _accent,
                            now: _now,
                            showDrafts: _isAdmin,
                            favorites: fav.data ?? const <String>{},
                            signedIn: true,
                            onToggleFavorite: _toggleFavorite,
                            onAddToCalendar: _canExportCalendar
                                ? _addToCalendar
                                : null,
                            onOpenSet: (FestivalSet set) =>
                                _showSet(context, set, stages, artists),
                          ),
                    );
                  },
                ),
          ),
    );
  }

  Widget _buildMap(BuildContext context) {
    return _StreamSection<List<FestivalMapPin>>(
      stream: _mapPins!,
      builder: (List<FestivalMapPin> pins) {
        Widget view(String? Function(FestivalMapPin)? describe) =>
            FestivalMapView(
              key: ValueKey<String?>(_focusPinId),
              festival: _festival,
              pins: pins,
              describeStage: describe,
              initialPinId: _focusPinId,
            );
        if (_sets == null || _stages == null) return view(null);
        // Stage pins say what's on there now, matched by stage name.
        return _StreamSection<List<FestivalStage>>(
          stream: _stages!,
          builder: (List<FestivalStage> stages) =>
              _StreamSection<List<FestivalSet>>(
                stream: _sets!,
                builder: (List<FestivalSet> sets) =>
                    view((FestivalMapPin pin) {
                      final FestivalStage? stage = stages
                          .where(
                            (FestivalStage s) =>
                                s.name.toLowerCase() == pin.title.toLowerCase(),
                          )
                          .firstOrNull;
                      if (stage == null) return null;
                      final FestivalNowPlaying playing = nowPlaying(sets, _now);
                      final FestivalSet? on = playing.onNow
                          .where((FestivalSet s) => s.stageId == stage.id)
                          .firstOrNull;
                      if (on != null) return 'On now: ${on.title}';
                      final FestivalSet? next = playing.upNext
                          .where((FestivalSet s) => s.stageId == stage.id)
                          .firstOrNull;
                      return next == null
                          ? null
                          : 'Up next: ${next.title} at ${festivalTimeLabel(next.startAt!)}';
                    }),
              ),
        );
      },
    );
  }

  Widget _buildVendors(BuildContext context) {
    return _StreamSection<List<FestivalVendor>>(
      stream: _vendors!,
      builder: (List<FestivalVendor> vendors) {
        if (vendors.isEmpty) {
          return const _EmptyPanel(
            icon: Icons.restaurant,
            title: 'Vendors coming soon',
            body: 'Food trucks, drinks and merch will be listed here.',
          );
        }
        final bool canMap = _mapPins != null;
        return FestivalVendorList(
          vendors: vendors,
          accent: _accent,
          showDrafts: _isAdmin,
          onShowOnMap: canMap
              ? (FestivalVendor vendor) {
                  setState(() => _focusPinId = vendor.mapPinId);
                  _select(_HubSection.map);
                }
              : null,
        );
      },
    );
  }

  Widget _buildInfo(BuildContext context) {
    return _StreamSection<List<FestivalInfoSection>>(
      stream: _info!,
      builder: (List<FestivalInfoSection> sections) => _InfoView(
        sections: sections,
        accent: _accent,
        directionsUrl: _festival.directionsUrl,
        placeName: _festival.locationLabel,
        showDrafts: _isAdmin,
        showHolderBadges: _access.isHolder,
      ),
    );
  }

  Widget _buildUpdates(BuildContext context) {
    return _StreamSection<List<FestivalUpdate>>(
      stream: _updates!,
      builder: (List<FestivalUpdate> updates) {
        if (updates.isEmpty) {
          return const _EmptyPanel(
            icon: Icons.campaign_outlined,
            title: 'No updates yet',
            body:
                'Gate times, weather calls and set changes will show up here.',
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            for (final FestivalUpdate update in updates)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: _UpdateCard(
                  update: update,
                  accent: _accent,
                  now: _now,
                  showDraft: _isAdmin && !update.isPublished,
                ),
              ),
          ],
        );
      },
    );
  }
}

// -----------------------------------------------------------------------------
// Schedule

class _ScheduleView extends StatefulWidget {
  const _ScheduleView({
    required this.sets,
    required this.stages,
    required this.artists,
    required this.accent,
    required this.now,
    required this.showDrafts,
    required this.favorites,
    required this.signedIn,
    required this.onToggleFavorite,
    required this.onOpenSet,
    this.onAddToCalendar,
  });

  /// Offered in "My schedule" when the starred sets can go to a calendar.
  final ValueChanged<Set<String>>? onAddToCalendar;

  final List<FestivalSet> sets;
  final List<FestivalStage> stages;
  final List<FestivalArtist> artists;
  final Color accent;
  final DateTime now;
  final bool showDrafts;
  final Set<String> favorites;
  final bool signedIn;
  final Future<void> Function(String setId, Set<String> current)
  onToggleFavorite;
  final ValueChanged<FestivalSet> onOpenSet;

  @override
  State<_ScheduleView> createState() => _ScheduleViewState();
}

class _ScheduleViewState extends State<_ScheduleView> {
  DateTime? _day;
  String? _stageId;
  bool _mineOnly = false;

  /// Grid: stages across, time down. List: one row per set. Opens in the
  /// view last used on this device.
  bool _grid = festivalScheduleGridPreferred();

  @override
  Widget build(BuildContext context) {
    final List<FestivalScheduleDay> allDays = groupSetsByDay(widget.sets);
    if (allDays.isEmpty) {
      return const _EmptyPanel(
        icon: Icons.schedule,
        title: 'Set times coming soon',
        body: 'The full schedule lands here closer to the festival.',
      );
    }
    final DateTime today = festivalDayOf(widget.now);
    final DateTime day =
        _day ??
        festivalScheduleDayPreferred(
          allDays.map((FestivalScheduleDay d) => d.day).toList(),
          today,
        ) ??
        allDays
            .map((FestivalScheduleDay d) => d.day)
            .firstWhere(
              (DateTime d) => d == today,
              orElse: () => allDays.first.day,
            );
    final FestivalScheduleDay selected = allDays.firstWhere(
      (FestivalScheduleDay d) => d.day == day,
      orElse: () => allDays.first,
    );
    final List<FestivalSet> visible = selected.sets
        .where(
          (FestivalSet s) =>
              (!_mineOnly || widget.favorites.contains(s.id)) &&
              (_stageId == null || s.stageId == _stageId),
        )
        .toList();
    final List<(FestivalSet, FestivalSet)> clashes = _mineOnly
        ? findClashes(
            widget.sets.where(
              (FestivalSet s) => widget.favorites.contains(s.id),
            ),
          )
        : const <(FestivalSet, FestivalSet)>[];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: <Widget>[
              for (final FestivalScheduleDay d in allDays)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(
                      '${festivalWeekday(d.day)} · ${festivalShortDate(d.day)}',
                    ),
                    selected: d.day == selected.day,
                    selectedColor: widget.accent.withValues(alpha: 0.28),
                    onSelected: (_) {
                      rememberFestivalScheduleDay(d.day, today);
                      setState(() => _day = d.day);
                    },
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            SegmentedButton<bool>(
              showSelectedIcon: false,
              style: SegmentedButton.styleFrom(
                visualDensity: VisualDensity.compact,
                selectedBackgroundColor: widget.accent.withValues(alpha: 0.28),
              ),
              segments: const <ButtonSegment<bool>>[
                ButtonSegment<bool>(
                  value: false,
                  icon: Icon(Icons.view_agenda_outlined, size: 18),
                  label: Text('List'),
                ),
                ButtonSegment<bool>(
                  value: true,
                  icon: Icon(Icons.grid_view, size: 18),
                  label: Text('Grid'),
                ),
              ],
              selected: <bool>{_grid},
              onSelectionChanged: (Set<bool> value) {
                setState(() => _grid = value.first);
                rememberFestivalScheduleGrid(value.first);
              },
            ),
            FilterChip(
              avatar: Icon(
                _mineOnly ? Icons.star : Icons.star_border,
                size: 18,
              ),
              label: Text('My schedule (${widget.favorites.length})'),
              selected: _mineOnly,
              onSelected: (bool value) {
                if (!widget.signedIn) {
                  widget.onToggleFavorite('', widget.favorites);
                  return;
                }
                setState(() => _mineOnly = value);
              },
            ),
            if (widget.stages.length > 1)
              for (final FestivalStage stage in widget.stages)
                FilterChip(
                  avatar: CircleAvatar(backgroundColor: stage.color, radius: 5),
                  label: Text(stage.name),
                  selected: _stageId == stage.id,
                  onSelected: (bool value) =>
                      setState(() => _stageId = value ? stage.id : null),
                ),
          ],
        ),
        const SizedBox(height: 14),
        if (clashes.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: PlutoSurface(
              padding: const EdgeInsets.all(14),
              borderColor: PlutoColors.orange.withValues(alpha: 0.5),
              child: Row(
                children: <Widget>[
                  const Icon(
                    Icons.warning_amber_rounded,
                    color: PlutoColors.orange,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      clashes.length == 1
                          ? '${_title(clashes.single.$1)} overlaps with ${_title(clashes.single.$2)}.'
                          : '${clashes.length} of your starred sets overlap.',
                      style: const TextStyle(height: 1.35),
                    ),
                  ),
                ],
              ),
            ),
          ),
        if (visible.isEmpty)
          _EmptyPanel(
            icon: _mineOnly ? Icons.star_border : Icons.schedule,
            title: _mineOnly ? 'Nothing starred this day' : 'Nothing here yet',
            body: _mineOnly
                ? 'Tap the star on a set to add it to your schedule.'
                : 'Try another day or stage.',
          )
        else
          AnimatedSwitcher(
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 240),
            switchInCurve: Curves.easeOutCubic,
            child: _grid
                ? KeyedSubtree(
                    key: ValueKey<String>('grid-${selected.day}'),
                    child: _buildGrid(visible),
                  )
                : KeyedSubtree(
                    key: ValueKey<String>('list-${selected.day}'),
                    child: _buildList(visible),
                  ),
          ),
        if (_mineOnly &&
            widget.onAddToCalendar != null &&
            widget.favorites.isNotEmpty)
          Align(
            alignment: Alignment.centerLeft,
            child: Padding(
              padding: const EdgeInsets.only(top: 10),
              child: TextButton.icon(
                onPressed: () => widget.onAddToCalendar!(widget.favorites),
                icon: const Icon(Icons.event_available, size: 20),
                label: const Text('Add my schedule to my calendar'),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildGrid(List<FestivalSet> visible) {
    final List<FestivalStage> stages = <FestivalStage>[
      for (final FestivalStage stage in widget.stages)
        if (_stageId == null || stage.id == _stageId) stage,
    ];
    return PlutoSurface(
      padding: const EdgeInsets.fromLTRB(6, 8, 10, 14),
      child: FestivalScheduleGrid(
        sets: visible,
        stages: stages,
        titleOf: _title,
        accent: widget.accent,
        now: widget.now,
        favorites: widget.favorites,
        showDrafts: widget.showDrafts,
        onToggleFavorite: (FestivalSet set) =>
            widget.onToggleFavorite(set.id, widget.favorites),
        onOpenSet: widget.onOpenSet,
      ),
    );
  }

  Widget _buildList(List<FestivalSet> visible) {
    return PlutoSurface(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            child: Column(
              children: <Widget>[
                for (int i = 0; i < visible.length; i++) ...<Widget>[
                  if (i > 0)
                    Divider(
                      height: 1,
                      color: PlutoColors.lilac.withValues(alpha: 0.12),
                    ),
                  _SetRow(
                    set: visible[i],
                    artists: widget.artists,
                    stages: widget.stages,
                    accent: widget.accent,
                    isLive: isSetLive(visible[i], widget.now),
                    isOver: isSetOver(visible[i], widget.now),
                    isDraft: widget.showDrafts && !visible[i].isPublished,
                    isFavorite: widget.favorites.contains(visible[i].id),
                    onToggleFavorite: () => widget.onToggleFavorite(
                      visible[i].id,
                      widget.favorites,
                    ),
                    onTap: () => widget.onOpenSet(visible[i]),
                  ),
                ],
              ],
            ),
          );
  }

  String _title(FestivalSet set) => _setTitle(set, widget.artists);
}

/// The lineup grid with search and genre chips.
class _LineupView extends StatefulWidget {
  const _LineupView({
    required this.artists,
    required this.accent,
    required this.showDrafts,
    required this.onOpen,
  });

  final List<FestivalArtist> artists;
  final Color accent;
  final bool showDrafts;
  final ValueChanged<FestivalArtist> onOpen;

  @override
  State<_LineupView> createState() => _LineupViewState();
}

class _LineupViewState extends State<_LineupView> {
  final TextEditingController _search = TextEditingController();
  String _query = '';
  String? _genre;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final List<String> genres = festivalLineupGenres(widget.artists);
    final String? genre = genres.contains(_genre) ? _genre : null;
    final List<FestivalArtist> visible = widget.artists
        .where(
          (FestivalArtist a) =>
              festivalArtistMatches(a, query: _query, genre: genre),
        )
        .toList(growable: false);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (widget.artists.length > 6)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: TextField(
              controller: _search,
              textInputAction: TextInputAction.search,
              onChanged: (String value) => setState(() => _query = value),
              decoration: InputDecoration(
                hintText: 'Search artists',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _query.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear search',
                        icon: const Icon(Icons.close),
                        onPressed: () {
                          _search.clear();
                          setState(() => _query = '');
                        },
                      ),
              ),
            ),
          ),
        if (genres.length > 1)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: const Text('All'),
                      selected: genre == null,
                      selectedColor: widget.accent.withValues(alpha: 0.28),
                      onSelected: (_) => setState(() => _genre = null),
                    ),
                  ),
                  for (final String g in genres)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(g),
                        selected: genre == g,
                        selectedColor: widget.accent.withValues(alpha: 0.28),
                        onSelected: (bool on) =>
                            setState(() => _genre = on ? g : null),
                      ),
                    ),
                ],
              ),
            ),
          ),
        if (visible.isEmpty)
          _EmptyPanel(
            icon: Icons.search_off,
            title: 'No artists match',
            body: genre == null
                ? 'Try a different spelling.'
                : 'Try another genre or clear the search.',
          )
        else
          LayoutBuilder(
            builder: (BuildContext context, BoxConstraints constraints) {
              final int columns = constraints.maxWidth >= 900
                  ? 4
                  : constraints.maxWidth >= 560
                  ? 3
                  : 2;
              const double gap = 12;
              final double width =
                  (constraints.maxWidth - gap * (columns - 1)) / columns;
              return Wrap(
                spacing: gap,
                runSpacing: gap,
                children: <Widget>[
                  for (int i = 0; i < visible.length; i++)
                    SizedBox(
                      key: ValueKey<String>(visible[i].id),
                      width: width,
                      child: PlutoEntrance(
                        delay: Duration(milliseconds: 35 * (i % 12)),
                        child: _ArtistCard(
                          artist: visible[i],
                          accent: widget.accent,
                          showDraft:
                              widget.showDrafts && !visible[i].isPublished,
                          onTap: () => widget.onOpen(visible[i]),
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
      ],
    );
  }
}

String _setTitle(FestivalSet set, List<FestivalArtist> artists) {
  if (set.title.isNotEmpty) return set.title;
  final List<String> names = <String>[
    for (final String id in set.artistIds)
      for (final FestivalArtist a in artists)
        if (a.id == id) a.name,
  ];
  return names.isEmpty ? 'Set' : names.join(' b2b ');
}

class _SetRow extends StatelessWidget {
  const _SetRow({
    required this.set,
    required this.artists,
    required this.stages,
    required this.accent,
    this.isLive = false,
    this.isOver = false,
    this.isDraft = false,
    this.isFavorite = false,
    this.showDay = false,
    this.onToggleFavorite,
    this.onTap,
  });

  final FestivalSet set;
  final List<FestivalArtist> artists;
  final List<FestivalStage> stages;
  final Color accent;
  final bool isLive;
  final bool isOver;
  final bool isDraft;
  final bool isFavorite;
  final bool showDay;
  final VoidCallback? onToggleFavorite;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    FestivalStage? stage;
    for (final FestivalStage s in stages) {
      if (s.id == set.stageId) stage = s;
    }
    final String title = _setTitle(set, artists);
    final String time = showDay && set.startAt != null
        ? '${festivalWeekday(festivalDayOf(set.startAt!))} · ${festivalSetTimeRange(set)}'
        : festivalSetTimeRange(set);
    final Widget row = Opacity(
      opacity: isOver ? 0.55 : 1,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 10),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (!showDay)
              SizedBox(
                width: 84,
                child: Text(
                  set.startAt == null ? 'TBA' : festivalTimeLabel(set.startAt!),
                  style: TextStyle(
                    color: isLive ? accent : PlutoColors.muted,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      Text(
                        time,
                        style: const TextStyle(
                          color: PlutoColors.muted,
                          fontSize: 13,
                        ),
                      ),
                      if (stage != null)
                        _Badge(label: stage.name, color: stage.color),
                      if (isLive)
                        _Badge(
                          label: 'Live now',
                          color: accent,
                          icon: Icons.graphic_eq,
                        ),
                      if (isDraft)
                        const _Badge(label: 'Draft', color: PlutoColors.orange),
                    ],
                  ),
                  if (set.notes.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 4),
                    Text(
                      set.notes,
                      style: const TextStyle(
                        color: PlutoColors.muted,
                        height: 1.35,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (onToggleFavorite != null)
              IconButton(
                tooltip: isFavorite
                    ? 'Remove from my schedule'
                    : 'Add to my schedule',
                onPressed: onToggleFavorite,
                icon: _StarIcon(isFavorite: isFavorite, accent: accent),
              ),
          ],
        ),
      ),
    );
    if (onTap == null) return row;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: row,
    );
  }
}

/// The schedule star; pops when it fills.
class _StarIcon extends StatelessWidget {
  const _StarIcon({required this.isFavorite, required this.accent});

  final bool isFavorite;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: _motion(context, 260),
      transitionBuilder: (Widget child, Animation<double> animation) =>
          ScaleTransition(
            scale: CurvedAnimation(parent: animation, curve: Curves.easeOutBack),
            child: child,
          ),
      child: Icon(
        isFavorite ? Icons.star_rounded : Icons.star_border_rounded,
        key: ValueKey<bool>(isFavorite),
        color: isFavorite ? accent : PlutoColors.muted,
      ),
    );
  }
}

/// One artist in the set sheet: photo, name, genres and bio.
class _SetArtist extends StatelessWidget {
  const _SetArtist({required this.artist, required this.accent});

  final FestivalArtist artist;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (artist.imageUrl.isNotEmpty) ...<Widget>[
          ClipRRect(
            borderRadius: BorderRadius.circular(22),
            child: AspectRatio(
              aspectRatio: 16 / 10,
              child: Image(
                image: festivalImage(artist.imageUrl),
                fit: BoxFit.cover,
                semanticLabel: artist.name,
                frameBuilder: _fadeInFrame,
                errorBuilder: (_, __, ___) => const SizedBox.shrink(),
              ),
            ),
          ),
          const SizedBox(height: 14),
        ],
        Text(
          artist.name,
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
        ),
        if (artist.genres.isNotEmpty) ...<Widget>[
          const SizedBox(height: 2),
          Text(artist.genres, style: TextStyle(color: accent)),
        ],
        if (artist.bio.isNotEmpty) ...<Widget>[
          const SizedBox(height: 10),
          Text(
            artist.bio,
            style: const TextStyle(
              color: PlutoColors.muted,
              height: 1.5,
              fontSize: 15,
            ),
          ),
        ],
        if (artist.links.isNotEmpty) ...<Widget>[
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              for (final FestivalLink link in artist.links)
                OutlinedButton.icon(
                  onPressed: () => htmlOpenLink(link.url),
                  icon: const Icon(Icons.north_east, size: 16),
                  label: Text(link.label),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// Info

class _InfoView extends StatefulWidget {
  const _InfoView({
    required this.sections,
    required this.accent,
    required this.showDrafts,
    required this.showHolderBadges,
    this.directionsUrl = '',
    this.placeName = '',
  });

  final List<FestivalInfoSection> sections;
  final Color accent;

  /// Shown as a Directions button under Getting there.
  final String directionsUrl;
  final String placeName;
  final bool showDrafts;
  final bool showHolderBadges;

  @override
  State<_InfoView> createState() => _InfoViewState();
}

class _InfoViewState extends State<_InfoView> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    if (widget.sections.isEmpty) {
      return const _EmptyPanel(
        icon: Icons.menu_book_outlined,
        title: 'Festival guide coming soon',
        body: 'Getting there, camping, rules and FAQs will live here.',
      );
    }
    final List<FestivalInfoSection> matches = widget.sections
        .where((FestivalInfoSection s) => s.matches(_query))
        .toList();
    final List<FestivalInfoCategory> categories = <FestivalInfoCategory>[
      for (final FestivalInfoCategory c in FestivalInfoCategory.values)
        if (matches.any((FestivalInfoSection s) => s.category == c)) c,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        TextField(
          onChanged: (String value) => setState(() => _query = value),
          decoration: const InputDecoration(
            prefixIcon: Icon(Icons.search),
            hintText: 'Search the guide (parking, water, pets…)',
          ),
        ),
        const SizedBox(height: 16),
        if (matches.isEmpty)
          _EmptyPanel(
            icon: Icons.search_off,
            title: 'No results for “$_query”',
            body: 'Try a different word, or check Updates for the latest.',
          ),
        for (final FestivalInfoCategory category in categories) ...<Widget>[
          Padding(
            padding: const EdgeInsets.only(bottom: 8, top: 4),
            child: Row(
              children: <Widget>[
                Icon(category.icon, size: 18, color: widget.accent),
                const SizedBox(width: 8),
                _Eyebrow(
                  text: category.label.toUpperCase(),
                  color: PlutoColors.lilac,
                ),
              ],
            ),
          ),
          PlutoSurface(
            padding: EdgeInsets.zero,
            child: Column(
              children: <Widget>[
                for (final FestivalInfoSection section in matches.where(
                  (FestivalInfoSection s) => s.category == category,
                ))
                  Theme(
                    data: Theme.of(context)
                        .copyWith(dividerColor: Colors.transparent),
                    child: ExpansionTile(
                      key: ValueKey<String>('${section.id}-${_query.isEmpty}'),
                      initiallyExpanded: _query.trim().isNotEmpty,
                      tilePadding: const EdgeInsets.symmetric(horizontal: 18),
                      childrenPadding: const EdgeInsets.fromLTRB(18, 0, 18, 16),
                      expandedCrossAxisAlignment: CrossAxisAlignment.start,
                      // Short bodies (a few bullets) otherwise sit centered.
                      expandedAlignment: Alignment.centerLeft,
                      title: Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: <Widget>[
                          Text(
                            section.title,
                            style: const TextStyle(fontWeight: FontWeight.w800),
                          ),
                          if (section.holdersOnly && widget.showHolderBadges)
                            const _Badge(
                              label: 'Ticket holders',
                              color: PlutoColors.mint,
                              icon: Icons.lock_open,
                            ),
                          if (widget.showDrafts && !section.isPublished)
                            const _Badge(
                              label: 'Draft',
                              color: PlutoColors.orange,
                            ),
                        ],
                      ),
                      children: <Widget>[
                        SelectableText(
                          section.body,
                          style: const TextStyle(
                            color: PlutoColors.muted,
                            height: 1.55,
                            fontSize: 15,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          if (category == FestivalInfoCategory.gettingThere &&
              widget.directionsUrl.isNotEmpty) ...<Widget>[
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: () => htmlOpenLink(widget.directionsUrl),
                icon: const Icon(Icons.directions),
                label: Text(
                  widget.placeName.isEmpty
                      ? 'Get directions'
                      : 'Get directions to ${widget.placeName}',
                ),
              ),
            ),
          ],
          const SizedBox(height: 16),
        ],
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// Shared pieces

class _StreamSection<T> extends StatelessWidget {
  const _StreamSection({required this.stream, required this.builder});

  final Stream<T> stream;
  final Widget Function(T data) builder;

  @override
  Widget build(BuildContext context) {
    final Stream<T> source = stream;
    return StreamBuilder<T>(
      stream: source,
      initialData: source is ReplayStream<T> ? source.latest : null,
      builder: (BuildContext context, AsyncSnapshot<T> snapshot) {
        if (snapshot.hasError) {
          return const _EmptyPanel(
            icon: Icons.cloud_off_outlined,
            title: 'Couldn’t load this right now',
            body: 'Check your connection. Saved content shows when you’re offline.',
          );
        }
        if (!snapshot.hasData) {
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: 28),
            child: Center(child: CircularProgressIndicator()),
          );
        }
        return builder(snapshot.data as T);
      },
    );
  }
}

class _QuickLinks extends StatelessWidget {
  const _QuickLinks({
    required this.sections,
    required this.accent,
    required this.onSelected,
  });

  final List<_HubSection> sections;
  final Color accent;
  final void Function(_HubSection) onSelected;

  @override
  Widget build(BuildContext context) {
    if (sections.isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final int columns = constraints.maxWidth >= 700 ? 4 : 2;
        const double gap = 12;
        final double width =
            (constraints.maxWidth - gap * (columns - 1)) / columns;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: <Widget>[
            for (final _HubSection section in sections)
              SizedBox(
                width: width,
                child: PlutoSurface(
                  padding: EdgeInsets.zero,
                  child: PlutoPressable(
                    onTap: () => onSelected(section),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Row(
                        children: <Widget>[
                          Icon(section.icon, color: accent),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Text(
                              section.label,
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                          const Icon(
                            Icons.chevron_right,
                            color: PlutoColors.muted,
                            size: 20,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _ArtistCard extends StatelessWidget {
  const _ArtistCard({
    required this.artist,
    required this.accent,
    required this.showDraft,
    required this.onTap,
  });

  final FestivalArtist artist;
  final Color accent;
  final bool showDraft;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final Widget placeholder = DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            accent.withValues(alpha: 0.45),
            const Color(0xFF2A1F38),
          ],
        ),
      ),
      child: Center(
        child: Text(
          artist.name.isEmpty ? '?' : artist.name.characters.first,
          style: const TextStyle(fontSize: 44, fontWeight: FontWeight.w900),
        ),
      ),
    );
    return PlutoSurface(
      padding: EdgeInsets.zero,
      child: PlutoPressable(
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            AspectRatio(
              aspectRatio: 1,
              child: artist.imageUrl.isEmpty
                  ? placeholder
                  : Hero(
                      tag: 'artist-${artist.id}',
                      child: Image(
                        image: festivalImage(artist.imageUrl),
                        fit: BoxFit.cover,
                        semanticLabel: artist.name,
                        frameBuilder: _fadeInFrame,
                        errorBuilder: (_, __, ___) => placeholder,
                      ),
                    ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    artist.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  if (artist.genres.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 3),
                    Text(
                      artist.genres,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: PlutoColors.muted,
                        fontSize: 13,
                      ),
                    ),
                  ],
                  if (showDraft) ...<Widget>[
                    const SizedBox(height: 6),
                    const _Badge(label: 'Draft', color: PlutoColors.orange),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _UpdateCard extends StatelessWidget {
  const _UpdateCard({
    required this.update,
    required this.accent,
    required this.now,
    this.showDraft = false,
  });

  final FestivalUpdate update;
  final Color accent;
  final DateTime now;
  final bool showDraft;

  @override
  Widget build(BuildContext context) {
    return PlutoSurface(
      padding: const EdgeInsets.all(18),
      borderColor: update.isUrgent ? accent.withValues(alpha: 0.7) : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: <Widget>[
              if (update.isUrgent)
                _Badge(
                  label: 'Urgent',
                  color: accent,
                  icon: Icons.priority_high,
                ),
              if (update.isPinned)
                const _Badge(
                  label: 'Pinned',
                  color: PlutoColors.lilac,
                  icon: Icons.push_pin_outlined,
                ),
              if (showDraft)
                const _Badge(label: 'Draft', color: PlutoColors.orange),
              if (update.publishedAt != null)
                Text(
                  _ago(update.publishedAt!, now),
                  style: const TextStyle(
                    color: PlutoColors.muted,
                    fontSize: 12,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            update.title,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
          ),
          if (update.body.isNotEmpty) ...<Widget>[
            const SizedBox(height: 6),
            SelectableText(
              update.body,
              style: const TextStyle(
                color: PlutoColors.muted,
                height: 1.5,
                fontSize: 15,
              ),
            ),
          ],
        ],
      ),
    );
  }

  static String _ago(DateTime time, DateTime now) {
    final Duration d = now.difference(time);
    if (d.inMinutes < 1) return 'Just now';
    if (d.inMinutes < 60) return '${d.inMinutes} min ago';
    if (d.inHours < 24) return '${d.inHours} hr ago';
    return '${festivalShortDate(time)} · ${festivalTimeLabel(time)}';
  }
}

class _UnlockCard extends StatelessWidget {
  const _UnlockCard({
    required this.features,
    required this.accent,
    required this.onGetTickets,
  });

  final List<FestivalFeature> features;
  final Color accent;
  final VoidCallback? onGetTickets;

  @override
  Widget build(BuildContext context) {
    return PlutoSurface(
      padding: const EdgeInsets.all(18),
      borderColor: accent.withValues(alpha: 0.45),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.lock_open, color: accent),
              const SizedBox(width: 10),
              const Expanded(
                child: Text(
                  'Your ticket unlocks the full guide',
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            'Ticket holders also get ${features.map((f) => f.label.toLowerCase()).join(', ')}, plus venue details as they’re released.',
            style: const TextStyle(color: PlutoColors.muted, height: 1.4),
          ),
          if (onGetTickets != null) ...<Widget>[
            const SizedBox(height: 14),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: accent,
                foregroundColor: const Color(0xFF1B1222),
              ),
              onPressed: onGetTickets,
              icon: const Icon(Icons.local_activity_outlined),
              label: const Text('Get tickets'),
            ),
          ],
        ],
      ),
    );
  }
}

class _LockedPanel extends StatelessWidget {
  const _LockedPanel({
    required this.feature,
    required this.accent,
    required this.onGetTickets,
  });

  final FestivalFeature feature;
  final Color accent;
  final VoidCallback? onGetTickets;

  @override
  Widget build(BuildContext context) {
    return PlutoSurface(
      borderColor: accent.withValues(alpha: 0.45),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _IconTile(icon: Icons.lock_outline, color: accent),
          const SizedBox(height: 14),
          Text(
            '${feature.label} are for ticket holders',
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 6),
          const Text(
            'Get a ticket and this section unlocks right away in the app.',
            style: TextStyle(color: PlutoColors.muted, height: 1.4),
          ),
          if (onGetTickets != null) ...<Widget>[
            const SizedBox(height: 16),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: accent,
                foregroundColor: const Color(0xFF1B1222),
              ),
              onPressed: onGetTickets,
              icon: const Icon(Icons.local_activity_outlined),
              label: const Text('Get tickets'),
            ),
          ],
        ],
      ),
    );
  }
}

class _AdminDraftNote extends StatelessWidget {
  const _AdminDraftNote({required this.festival, required this.feature});

  final Festival festival;
  final FestivalFeature feature;

  @override
  Widget build(BuildContext context) {
    final FestivalFeatureSettings settings = festival.feature(feature);
    final String text = !settings.published
        ? '${feature.label} isn’t published. Only admins can see this.'
        : settings.holdersOnly
        ? '${feature.label} is visible to ticket holders only.'
        : '${feature.label} is public: anyone can preview it.';
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: <Widget>[
          Icon(
            settings.published ? Icons.visibility_outlined : Icons.edit_note,
            size: 18,
            color: PlutoColors.orange,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(color: PlutoColors.orange, fontSize: 13),
            ),
          ),
          TextButton(
            onPressed: () => context.go('/admin/festivals'),
            child: const Text('Edit'),
          ),
        ],
      ),
    );
  }
}

class _EmptyPanel extends StatelessWidget {
  const _EmptyPanel({
    required this.icon,
    required this.title,
    required this.body,
  });

  final IconData icon;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) {
    return PlutoSurface(
      padding: const EdgeInsets.all(20),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _IconTile(icon: icon, color: PlutoColors.lilac),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  body,
                  style: const TextStyle(color: PlutoColors.muted, height: 1.4),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _CenteredMessage extends StatelessWidget {
  const _CenteredMessage({
    required this.icon,
    required this.title,
    required this.body,
    this.action,
  });

  final IconData icon;
  final String title;
  final String body;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: PlutoSurface(
            orbit: true,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                _IconTile(icon: icon, color: PlutoColors.orange),
                const SizedBox(height: 14),
                Text(
                  title,
                  style: const TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  body,
                  style: const TextStyle(
                    color: PlutoColors.muted,
                    height: 1.45,
                  ),
                ),
                if (action != null) ...<Widget>[
                  const SizedBox(height: 12),
                  action!,
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _IconTile extends StatelessWidget {
  const _IconTile({required this.icon, required this.color});

  final IconData icon;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Icon(icon, color: color, size: 24),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  const _Badge({required this.label, required this.color, this.icon});

  final String label;
  final Color color;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (icon != null) ...<Widget>[
            Icon(icon, size: 13, color: color),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: 12,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }
}

class _Eyebrow extends StatelessWidget {
  const _Eyebrow({required this.text, required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: TextStyle(
      color: color,
      fontSize: 11,
      fontWeight: FontWeight.w800,
      letterSpacing: 1,
    ),
  );
}

class _Meta extends StatelessWidget {
  const _Meta({required this.icon, required this.label, required this.color});

  final IconData icon;
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Icon(icon, size: 17, color: color),
        const SizedBox(width: 7),
        Flexible(
          child: Text(
            label,
            style: const TextStyle(
              color: PlutoColors.ink,
              fontSize: 14,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    );
  }
}

Duration _motion(BuildContext context, int milliseconds) =>
    MediaQuery.disableAnimationsOf(context)
    ? Duration.zero
    : Duration(milliseconds: milliseconds);

/// Network and cached images fade in instead of popping.
Widget _fadeInFrame(
  BuildContext context,
  Widget child,
  int? frame,
  bool wasSynchronouslyLoaded,
) {
  if (wasSynchronouslyLoaded) return child;
  return AnimatedOpacity(
    opacity: frame == null ? 0 : 1,
    duration: _motion(context, 320),
    curve: Curves.easeOut,
    child: child,
  );
}

class _OfflineNote extends StatelessWidget {
  const _OfflineNote();

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: PlutoColors.lilac.withValues(alpha: .12),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: PlutoColors.lilac.withValues(alpha: .3)),
      ),
      child: const Row(
        children: <Widget>[
          Icon(Icons.cloud_off_outlined, size: 20, color: PlutoColors.lilac),
          SizedBox(width: 10),
          Expanded(
            child: Text(
              'You’re offline. Showing what’s saved on this phone; it updates '
              'when you’re back in signal.',
              style: TextStyle(color: PlutoColors.ink, height: 1.3),
            ),
          ),
        ],
      ),
    ),
  );
}
