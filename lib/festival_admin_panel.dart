import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import 'manafest_content.dart';
import 'public_media_repository.dart';
import 'src/admin/admin_ui.dart';
import 'src/festival/festival_demo_content.dart';
import 'src/festival/festival_map.dart';
import 'src/festival/festival_models.dart';
import 'src/festival/festival_repository.dart';
import 'src/festival/festival_schedule.dart';
import 'src/festival/festival_starter_content.dart';
import 'src/native_environment.dart';
import 'src/theme/pluto_ui.dart';
import 'user_profile_repository.dart';

/// Admin → Festivals: set up any number of festival hubs.
class FestivalAdminPanel extends StatefulWidget {
  const FestivalAdminPanel({super.key});

  @override
  State<FestivalAdminPanel> createState() => _FestivalAdminPanelState();
}

class _FestivalAdminPanelState extends State<FestivalAdminPanel> {
  final FestivalRepository _repository = FestivalRepository();
  late final Stream<List<Festival>> _festivals = _repository
      .watchAllFestivals();
  String? _selectedId;

  Future<void> _createFestival() async {
    final String? name = await showDialog<String>(
      context: context,
      builder: (BuildContext context) => const _NameDialog(),
    );
    if (name == null || name.trim().isEmpty) return;
    final String id = await _repository.createFestival(name: name);
    if (mounted) setState(() => _selectedId = id);
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<Festival>>(
      stream: _festivals,
      builder: (BuildContext context, AsyncSnapshot<List<Festival>> snap) {
        if (snap.hasError) {
          return Center(child: Text('Could not load festivals: ${snap.error}'));
        }
        if (!snap.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        final List<Festival> festivals = snap.data!;
        Festival? selected;
        for (final Festival f in festivals) {
          if (f.id == _selectedId) selected = f;
        }
        selected ??= festivals.isEmpty ? null : festivals.first;
        final Festival? current = selected;
        if (current == null) {
          return AdminSplitView(
            header: AdminPageHeader(
              title: 'Festivals',
              onBack: () => context.go('/admin'),
            ),
            list: AdminEmptyState(
              icon: Icons.festival,
              title: 'No festivals yet',
              body:
                  'Create one, link it to its Event Studio event, then add the lineup and schedule.',
              action: FilledButton.icon(
                onPressed: _createFestival,
                icon: const Icon(Icons.add),
                label: const Text('New festival'),
              ),
            ),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            _AdminColumn(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              child: AdminPageHeader(
                title: current.name,
                onBack: () => context.go('/admin'),
                actions: <Widget>[
                  OutlinedButton.icon(
                    onPressed: () => context.go('/festival/${current.slug}'),
                    icon: const Icon(Icons.visibility_outlined),
                    label: const Text('Open hub'),
                  ),
                  if (festivals.length > 1)
                    PopupMenuButton<String>(
                      tooltip: 'Switch festival',
                      onSelected: (String id) =>
                          setState(() => _selectedId = id),
                      itemBuilder: (BuildContext context) =>
                          <PopupMenuEntry<String>>[
                            for (final Festival f in festivals)
                              CheckedPopupMenuItem<String>(
                                value: f.id,
                                checked: f.id == current.id,
                                child: Text(
                                  '${f.name} (${festivalStatusLabel(f.status).toLowerCase()})',
                                ),
                              ),
                          ],
                      child: const _MenuButtonFace(label: 'Switch'),
                    ),
                  ElevatedButton.icon(
                    onPressed: _createFestival,
                    icon: const Icon(Icons.add),
                    label: const Text('New'),
                  ),
                ],
              ),
            ),
            Expanded(
              child: _FestivalEditor(
                key: ValueKey<String>(current.id),
                festival: current,
                repository: _repository,
              ),
            ),
          ],
        );
      },
    );
  }
}

String festivalStatusLabel(FestivalStatus status) => switch (status) {
  FestivalStatus.draft => 'Draft',
  FestivalStatus.live => 'Live',
  FestivalStatus.archived => 'Archived',
};

/// Looks like an outlined button; the popup menu around it takes the tap.
class _MenuButtonFace extends StatelessWidget {
  const _MenuButtonFace({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) => Container(
    height: 48,
    padding: const EdgeInsets.only(left: 18, right: 10),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: const Color(0x55D4B2FF)),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(
          label,
          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
        ),
        const Icon(Icons.arrow_drop_down),
      ],
    ),
  );
}

/// Keeps forms and lists at a readable width on desktop.
class _AdminColumn extends StatelessWidget {
  const _AdminColumn({required this.child, required this.padding});

  static const double maxWidth = 920;

  final Widget child;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: maxWidth),
      child: Padding(
        padding: padding,
        child: SizedBox(width: double.infinity, child: child),
      ),
    ),
  );
}

/// List padding that centres content in [_AdminColumn.maxWidth] while the
/// whole width still scrolls.
EdgeInsets _pagePadding(BuildContext context) {
  final double width = MediaQuery.sizeOf(context).width;
  final double side = width > _AdminColumn.maxWidth
      ? (width - _AdminColumn.maxWidth) / 2 + 16
      : 16;
  return EdgeInsets.fromLTRB(
    side,
    20,
    side,
    plutoScrollBottomInset(context, 40),
  );
}

class _FestivalEditor extends StatelessWidget {
  const _FestivalEditor({
    super.key,
    required this.festival,
    required this.repository,
  });

  final Festival festival;
  final FestivalRepository repository;

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 8,
      child: Column(
        children: <Widget>[
          const _FestivalTabs(
            tabs: <Tab>[
              Tab(text: 'Settings'),
              Tab(text: 'Lineup'),
              Tab(text: 'Schedule'),
              Tab(text: 'Map'),
              Tab(text: 'Vendors'),
              Tab(text: 'Info'),
              Tab(text: 'Updates'),
              Tab(text: 'Access'),
            ],
          ),
          Expanded(
            child: TabBarView(
              children: <Widget>[
                _SettingsTab(festival: festival, repository: repository),
                _LineupTab(festival: festival, repository: repository),
                _ScheduleTab(festival: festival, repository: repository),
                _MapTab(festival: festival, repository: repository),
                _VendorsTab(festival: festival, repository: repository),
                _InfoTab(festival: festival, repository: repository),
                _UpdatesTab(festival: festival, repository: repository),
                _AccessTab(festival: festival, repository: repository),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Tabs line up with the page column and fade where more are off screen.
class _FestivalTabs extends StatelessWidget {
  const _FestivalTabs({required this.tabs});

  final List<Tab> tabs;

  @override
  Widget build(BuildContext context) => _AdminColumn(
    padding: EdgeInsets.zero,
    child: ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (Rect bounds) => const LinearGradient(
        colors: <Color>[Colors.white, Colors.white, Colors.transparent],
        stops: <double>[0, .92, 1],
      ).createShader(bounds),
      child: TabBar(
        isScrollable: true,
        tabAlignment: TabAlignment.start,
        padding: const EdgeInsets.only(right: 28),
        tabs: tabs,
      ),
    ),
  );
}

// -----------------------------------------------------------------------------
// Settings

const List<String> _accentPresets = <String>[
  '#FFB45C', // Pluto orange
  '#D4B2FF', // lilac
  '#B4F4CE', // mint
  '#8FDDE6', // cyan
  '#FFA6BA', // rose
  '#FFE27A', // sun
];

class _SettingsTab extends StatefulWidget {
  const _SettingsTab({required this.festival, required this.repository});

  final Festival festival;
  final FestivalRepository repository;

  @override
  State<_SettingsTab> createState() => _SettingsTabState();
}

class _SettingsTabState extends State<_SettingsTab> {
  late final TextEditingController _name = TextEditingController(
    text: widget.festival.name,
  );
  late final TextEditingController _shortName = TextEditingController(
    text: widget.festival.shortName,
  );
  late final TextEditingController _slug = TextEditingController(
    text: widget.festival.slug,
  );
  late final TextEditingController _tagline = TextEditingController(
    text: widget.festival.tagline,
  );
  late final TextEditingController _location = TextEditingController(
    text: widget.festival.locationLabel,
  );
  late final TextEditingController _ticketUrl = TextEditingController(
    text: widget.festival.ticketUrl,
  );
  late final TextEditingController _accent = TextEditingController(
    text: festivalColorHex(widget.festival.accentColor),
  );
  late FestivalStatus _status = widget.festival.status;
  late DateTime? _startAt = widget.festival.startAt;
  late DateTime? _endAt = widget.festival.endAt;
  late Set<String> _eventIds = widget.festival.eventIds.toSet();
  late String _heroImageUrl = widget.festival.heroImageUrl;
  late final Stream<QuerySnapshot<Map<String, dynamic>>> _events =
      FirebaseFirestore.instance.collection('publishedEvents').snapshots();
  bool _saving = false;
  String _message = '';

  @override
  void dispose() {
    for (final TextEditingController c in <TextEditingController>[
      _name,
      _shortName,
      _slug,
      _tagline,
      _location,
      _ticketUrl,
      _accent,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (_status == FestivalStatus.live &&
        (_startAt == null || _endAt == null)) {
      setState(() => _message = 'Set start and end times before going live.');
      return;
    }
    if (_startAt != null && _endAt != null && !_endAt!.isAfter(_startAt!)) {
      setState(() => _message = 'The end must be after the start.');
      return;
    }
    setState(() {
      _saving = true;
      _message = '';
    });
    try {
      await widget.repository.saveFestival(
        widget.festival.id,
        <String, dynamic>{
          'name': _name.text.trim(),
          'shortName': _shortName.text.trim(),
          'slug': slugify(_slug.text),
          'tagline': _tagline.text.trim(),
          'locationLabel': _location.text.trim(),
          'ticketUrl': _ticketUrl.text.trim(),
          'accentColor': festivalColorHex(parseFestivalColor(_accent.text)),
          'status': _status.name,
          'startAt': _startAt,
          'endAt': _endAt,
          'eventIds': _eventIds.toList(),
          'heroImageUrl': _heroImageUrl,
        },
      );
      setState(() => _message = 'Saved.');
    } catch (error) {
      setState(() => _message = 'Save failed: $error');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _useEvent(Map<String, dynamic> event) {
    setState(() {
      _startAt = parseFestivalTime(event['startAt']) ?? _startAt;
      _endAt = parseFestivalTime(event['endAt']) ?? _endAt;
      final String slug = event['slug'] as String? ?? '';
      if (slug.isNotEmpty && _ticketUrl.text.trim().isEmpty) {
        _ticketUrl.text = ticketingBaseUri()
            .resolve('/events/$slug')
            .toString();
      }
      final String city = event['city'] as String? ?? '';
      final String region = event['region'] as String? ?? '';
      if (_location.text.trim().isEmpty && city.isNotEmpty) {
        _location.text = region.isEmpty ? city : '$city, $region';
      }
      _message = 'Filled dates and ticket link from the event. Save to keep.';
    });
  }

  Future<void> _uploadHero() async {
    final String? url = await _pickAndUpload(
      context,
      festivalId: widget.festival.id,
      folder: 'hero',
    );
    if (url != null) setState(() => _heroImageUrl = url);
  }

  Future<void> _importStarter() async {
    final bool? confirmed = await _confirm(
      context,
      title: 'Import 2026 starter copy?',
      body: 'Adds the 2026 guide sections, principles and "Things to do" as unpublished drafts in the Info tab. Venue details are set for Avalon in Westminster, SC.',
      action: 'Import',
    );
    if (confirmed != true) return;
    final List<FestivalStarterSection> sections = <FestivalStarterSection>[
      ...manaFest2026StarterSections,
    ];
    try {
      sections.addAll(
        experienceStarterSections(await ManaFestExperience.load()),
      );
    } catch (_) {
      // The website copy is optional; the guide sections still import.
    }
    await widget.repository.addContentBatch(
      widget.festival.id,
      'info',
      <Map<String, dynamic>>[
        for (int i = 0; i < sections.length; i++)
          sections[i].toFirestore(i * 10),
      ],
    );
    setState(
      () => _message = 'Imported ${sections.length} draft info sections.',
    );
  }

  Future<void> _loadDemo() async {
    final bool? confirmed = await _confirm(
      context,
      title: 'Load Manafest 2027 demo content?',
      body: 'Adds Main and Grove stages, the 2026 poster lineup and a made-up Thursday night to Sunday morning schedule, then switches every Info section to Avalon and publishes it all. Staging only. Safe to run again.',
      action: 'Load demo',
    );
    if (confirmed != true) return;
    setState(() => _message = 'Loading demo content...');
    try {
      final String summary = await loadManaFestDemoContent(
        widget.repository,
        widget.festival,
      );
      if (mounted) setState(() => _message = summary);
    } catch (error) {
      if (mounted) setState(() => _message = 'Demo load failed: $error');
    }
  }

  Future<void> _importLegacyArtists() async {
    final List<Map<String, dynamic>> legacy = await widget.repository
        .legacyManaFestArtists();
    if (legacy.isEmpty) {
      setState(() => _message = 'No artists found in the 2026 lineup.');
      return;
    }
    await widget.repository.addContentBatch(
      widget.festival.id,
      'artists',
      <Map<String, dynamic>>[
        for (final Map<String, dynamic> a in legacy)
          <String, dynamic>{
            'name': a['name'] ?? '',
            'genres': a['genres'] ?? '',
            'bio': a['bio'] ?? '',
            'imageUrl': a['imageUrl'] ?? '',
            'links': <dynamic>[],
            'isPublished': false,
            'sortOrder': a['sortOrder'] ?? 0,
          },
      ],
    );
    setState(() => _message = 'Imported ${legacy.length} artists as drafts.');
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: _pagePadding(context),
      children: <Widget>[
        _Section(
          title: 'Basics',
          children: <Widget>[
            _field(_name, 'Festival name', hint: 'Manafest 2027'),
            _field(
              _shortName,
              'Tab label',
              hint: 'Manafest (short, shown in the nav)',
            ),
            _field(
              _slug,
              'Link name',
              hint: 'manafest-2027 (used in /festival/…)',
            ),
            _field(
              _tagline,
              'Tagline',
              hint: 'Two nights of underground sound in the woods',
            ),
            _field(
              _location,
              'Location shown publicly',
              hint: 'Avalon, NC area',
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<FestivalStatus>(
              initialValue: _status,
              decoration: const InputDecoration(labelText: 'Status'),
              items: const <DropdownMenuItem<FestivalStatus>>[
                DropdownMenuItem<FestivalStatus>(
                  value: FestivalStatus.draft,
                  child: Text('Draft: only admins see it'),
                ),
                DropdownMenuItem<FestivalStatus>(
                  value: FestivalStatus.live,
                  child: Text('Live: holders, followers and previewers'),
                ),
                DropdownMenuItem<FestivalStatus>(
                  value: FestivalStatus.archived,
                  child: Text('Archived: hidden'),
                ),
              ],
              onChanged: (FestivalStatus? value) =>
                  setState(() => _status = value ?? _status),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
              runSpacing: 8,
              children: <Widget>[
                _DateTimeButton(
                  label: 'Starts',
                  value: _startAt,
                  onChanged: (DateTime v) => setState(() => _startAt = v),
                ),
                _DateTimeButton(
                  label: 'Ends',
                  value: _endAt,
                  onChanged: (DateTime v) => setState(() => _endAt = v),
                ),
              ],
            ),
            if (_endAt != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  'The hub hides itself 14 days after the end (${festivalShortDate(_endAt!.add(festivalArchiveDelay))}).',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
          ],
        ),
        _Section(
          title: 'Tickets',
          subtitle: 'Any valid ticket to a linked event unlocks the hub automatically. Linking an event also unlocks it for people who already bought.',
          children: <Widget>[
            StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
              stream: _events,
              builder:
                  (
                    BuildContext context,
                    AsyncSnapshot<QuerySnapshot<Map<String, dynamic>>> snap,
                  ) {
                    final List<QueryDocumentSnapshot<Map<String, dynamic>>>
                    docs =
                        snap.data?.docs ??
                        <QueryDocumentSnapshot<Map<String, dynamic>>>[];
                    final Set<String> known = docs.map((d) => d.id).toSet();
                    return Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: <Widget>[
                        for (final QueryDocumentSnapshot<Map<String, dynamic>>
                            doc
                            in docs)
                          FilterChip(
                            label: Text(
                              doc.data()['title'] as String? ?? doc.id,
                            ),
                            selected: _eventIds.contains(doc.id),
                            onSelected: (bool on) {
                              setState(
                                () => _eventIds = on
                                    ? (<String>{..._eventIds, doc.id})
                                    : (_eventIds.toSet()..remove(doc.id)),
                              );
                              if (on) _useEvent(doc.data());
                            },
                          ),
                        for (final String id in _eventIds.where(
                          (String id) => !known.contains(id),
                        ))
                          InputChip(
                            label: Text(id),
                            onDeleted: () => setState(
                              () => _eventIds = _eventIds.toSet()..remove(id),
                            ),
                          ),
                      ],
                    );
                  },
            ),
            const SizedBox(height: 8),
            _field(
              _ticketUrl,
              'Get tickets link',
              hint: 'https://pluto.events/events/…',
            ),
          ],
        ),
        _Section(
          title: 'Look',
          children: <Widget>[
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                for (final String hex in _accentPresets)
                  Semantics(
                    button: true,
                    label: 'Accent color $hex',
                    child: InkWell(
                    onTap: () => setState(() => _accent.text = hex),
                    customBorder: const CircleBorder(),
                    child: Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: parseFestivalColor(hex),
                        shape: BoxShape.circle,
                        border: Border.all(
                          width: 3,
                          color:
                              festivalColorHex(
                                    parseFestivalColor(_accent.text),
                                  ) ==
                                  hex
                              ? Colors.white
                              : Colors.transparent,
                        ),
                      ),
                    ),
                  ),
                  ),
                SizedBox(
                  width: 140,
                  child: TextField(
                    controller: _accent,
                    decoration: const InputDecoration(labelText: 'Accent hex'),
                    onChanged: (_) => setState(() {}),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 10,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                if (_heroImageUrl.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(8),
                      child: Image.network(
                        _heroImageUrl,
                        width: 120,
                        height: 68,
                        fit: BoxFit.cover,
                      ),
                    ),
                  ),
                OutlinedButton.icon(
                  onPressed: _uploadHero,
                  icon: const Icon(Icons.image_outlined),
                  label: Text(
                    _heroImageUrl.isEmpty
                        ? 'Upload hero art'
                        : 'Replace hero art',
                  ),
                ),
                if (_heroImageUrl.isNotEmpty)
                  TextButton(
                    onPressed: () => setState(() => _heroImageUrl = ''),
                    child: const Text('Remove'),
                  ),
              ],
            ),
          ],
        ),
        Row(
          children: <Widget>[
            FilledButton.icon(
              onPressed: _saving ? null : _save,
              icon: const Icon(Icons.save_outlined),
              label: const Text('Save settings'),
            ),
            const SizedBox(width: 12),
            Expanded(child: Text(_message)),
          ],
        ),
        const SizedBox(height: 20),
        _Section(
          title: 'Who sees what',
          subtitle: 'Published features appear in the hub. Public ones can be previewed by anyone, even without an account; holders-only ones unlock with a ticket. Changes save right away.',
          children: <Widget>[
            for (final FestivalFeature feature in FestivalFeature.values)
              _FeatureRow(
                feature: feature,
                settings: widget.festival.feature(feature),
                onChanged: (FestivalFeatureSettings s) => widget.repository
                    .saveFeature(widget.festival.id, feature, s),
              ),
          ],
        ),
        _Section(
          title: 'Starter content',
          subtitle: 'Bring over last year’s copy and lineup as drafts to edit.',
          children: <Widget>[
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                OutlinedButton.icon(
                  onPressed: _importStarter,
                  icon: const Icon(Icons.menu_book_outlined),
                  label: const Text('Import 2026 guide copy'),
                ),
                OutlinedButton.icon(
                  onPressed: _importLegacyArtists,
                  icon: const Icon(Icons.queue_music),
                  label: const Text('Import 2026 artists'),
                ),
                if (plutoEnvironment == 'staging')
                  ElevatedButton.icon(
                    onPressed: _loadDemo,
                    icon: const Icon(Icons.auto_awesome),
                    label: const Text('Load 2027 demo lineup + schedule'),
                  ),
              ],
            ),
          ],
        ),
      ],
    );
  }
}

class _FeatureRow extends StatelessWidget {
  const _FeatureRow({
    required this.feature,
    required this.settings,
    required this.onChanged,
  });

  final FestivalFeature feature;
  final FestivalFeatureSettings settings;
  final ValueChanged<FestivalFeatureSettings> onChanged;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final Widget toggle = Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              settings.published ? 'Published' : 'Hidden',
              style: const TextStyle(color: PlutoColors.muted, fontSize: 13),
            ),
            const SizedBox(width: 8),
            Semantics(
              label: 'Publish ${feature.label}',
              child: Switch(
                value: settings.published,
                onChanged: (bool v) =>
                    onChanged(settings.copyWith(published: v)),
              ),
            ),
          ],
        );
        final Widget name = Text(
          feature.label,
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
        );
        final Widget audience = SegmentedButton<bool>(
          showSelectedIcon: false,
          segments: const <ButtonSegment<bool>>[
            ButtonSegment<bool>(
              value: false,
              icon: Icon(Icons.public),
              label: Text('Public'),
            ),
            ButtonSegment<bool>(
              value: true,
              icon: Icon(Icons.lock_outline),
              label: Text('Holders only'),
            ),
          ],
          selected: <bool>{settings.holdersOnly},
          onSelectionChanged: (Set<bool> s) =>
              onChanged(settings.copyWith(holdersOnly: s.single)),
        );
        if (constraints.maxWidth < 620) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Expanded(child: name),
                    toggle,
                  ],
                ),
                const SizedBox(height: 6),
                audience,
              ],
            ),
          );
        }
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(
            children: <Widget>[
              Expanded(child: name),
              toggle,
              const SizedBox(width: 20),
              audience,
            ],
          ),
        );
      },
    );
  }
}

// -----------------------------------------------------------------------------
// Lineup

class _LineupTab extends StatelessWidget {
  const _LineupTab({required this.festival, required this.repository});

  final Festival festival;
  final FestivalRepository repository;

  Future<void> _edit(BuildContext context, [FestivalArtist? artist]) async {
    final Map<String, dynamic>? result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (BuildContext context) =>
          _ArtistDialog(festivalId: festival.id, artist: artist),
    );
    if (result == null) return;
    await repository.saveContent(festival.id, 'artists', artist?.id, result);
  }

  @override
  Widget build(BuildContext context) {
    return _ContentList<FestivalArtist>(
      stream: repository.watchArtists(festival.id, includeDrafts: true),
      addLabel: 'Add artist',
      onAdd: () => _edit(context),
      icon: Icons.queue_music,
      empty: 'No artists yet',
      emptyHint:
          'Add them here, or bring over the 2026 lineup from Settings.',
      countLabel: (List<FestivalArtist> all) => _countWithDrafts(
        all.length,
        all.where((FestivalArtist a) => !a.isPublished).length,
        'artist',
        'artists',
      ),
      itemBuilder: (FestivalArtist a) => AdminRow(
        leading: AdminThumb(
          icon: Icons.person_outline,
          round: true,
          image: a.imageUrl.isEmpty ? null : NetworkImage(a.imageUrl),
        ),
        title: a.name,
        pill: a.isPublished ? null : const AdminPill.published(published: false),
        details: <String>[a.genres],
        onTap: () => _edit(context, a),
        trailing: <Widget>[_DeleteButton(
          onDelete: () =>
              repository.deleteContent(festival.id, 'artists', a.id),
        )],
      ),
    );
  }
}

class _ArtistDialog extends StatefulWidget {
  const _ArtistDialog({required this.festivalId, this.artist});

  final String festivalId;
  final FestivalArtist? artist;

  @override
  State<_ArtistDialog> createState() => _ArtistDialogState();
}

class _ArtistDialogState extends State<_ArtistDialog> {
  late final TextEditingController _name = TextEditingController(
    text: widget.artist?.name,
  );
  late final TextEditingController _genres = TextEditingController(
    text: widget.artist?.genres,
  );
  late final TextEditingController _bio = TextEditingController(
    text: widget.artist?.bio,
  );
  late final TextEditingController _image = TextEditingController(
    text: widget.artist?.imageUrl,
  );
  late final TextEditingController _links = TextEditingController(
    text: widget.artist?.links.map((l) => '${l.label} | ${l.url}').join('\n'),
  );
  late final TextEditingController _order = TextEditingController(
    text: '${widget.artist?.sortOrder ?? 0}',
  );
  late bool _published = widget.artist?.isPublished ?? false;

  Future<void> _upload() async {
    final String? url = await _pickAndUpload(
      context,
      festivalId: widget.festivalId,
      folder: 'artists',
    );
    if (url != null) setState(() => _image.text = url);
  }

  @override
  Widget build(BuildContext context) {
    return _FormDialog(
      title: widget.artist == null ? 'Add artist' : 'Edit artist',
      onSave: () {
        if (_name.text.trim().isEmpty) return null;
        return <String, dynamic>{
          'name': _name.text.trim(),
          'genres': _genres.text.trim(),
          'bio': _bio.text.trim(),
          'imageUrl': _image.text.trim(),
          'links': _parseLinks(_links.text),
          'isPublished': _published,
          'sortOrder': int.tryParse(_order.text.trim()) ?? 0,
        };
      },
      children: <Widget>[
        _field(_name, 'Name'),
        _field(_genres, 'Genres', hint: 'Bass, dubstep'),
        _field(_bio, 'Bio', lines: 4),
        Row(
          children: <Widget>[
            Expanded(child: _field(_image, 'Photo URL')),
            const SizedBox(width: 8),
            IconButton(
              tooltip: 'Upload photo',
              onPressed: _upload,
              icon: const Icon(Icons.upload),
            ),
          ],
        ),
        _field(
          _links,
          'Links',
          hint: 'Instagram | https://instagram.com/…\nSoundCloud | https://…',
          lines: 3,
        ),
        _field(_order, 'Order (lower comes first)', number: true),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Published'),
          subtitle: const Text('Drafts are only visible to admins.'),
          value: _published,
          onChanged: (bool v) => setState(() => _published = v),
        ),
      ],
    );
  }
}

List<Map<String, String>> _parseLinks(String text) => <Map<String, String>>[
  for (final String line in text.split('\n'))
    if (line.contains('|') && line.split('|').last.trim().startsWith('http'))
      FestivalLink(
        label: line.split('|').first.trim(),
        url: line.split('|').last.trim(),
      ).toJson(),
];

// -----------------------------------------------------------------------------
// Schedule

class _ScheduleTab extends StatelessWidget {
  const _ScheduleTab({required this.festival, required this.repository});

  final Festival festival;
  final FestivalRepository repository;

  Future<void> _editStage(BuildContext context, [FestivalStage? stage]) async {
    final Map<String, dynamic>? result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (BuildContext context) => _StageDialog(stage: stage),
    );
    if (result == null) return;
    await repository.saveContent(festival.id, 'stages', stage?.id, result);
  }

  Future<void> _editSet(
    BuildContext context,
    List<FestivalStage> stages,
    List<FestivalArtist> artists, [
    FestivalSet? set,
  ]) async {
    if (stages.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Add a stage first.')));
      return;
    }
    final Map<String, dynamic>? result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (BuildContext context) => _SetDialog(
        set: set,
        stages: stages,
        artists: artists,
        defaultDay: festival.startAt,
      ),
    );
    if (result == null) return;
    await repository.saveContent(festival.id, 'sets', set?.id, result);
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<FestivalStage>>(
      stream: repository.watchStages(festival.id),
      builder:
          (
            BuildContext context,
            AsyncSnapshot<List<FestivalStage>> stageSnap,
          ) => StreamBuilder<List<FestivalArtist>>(
            stream: repository.watchArtists(festival.id, includeDrafts: true),
            builder:
                (
                  BuildContext context,
                  AsyncSnapshot<List<FestivalArtist>> artistSnap,
                ) => StreamBuilder<List<FestivalSet>>(
                  stream: repository.watchSets(
                    festival.id,
                    includeDrafts: true,
                  ),
                  builder:
                      (
                        BuildContext context,
                        AsyncSnapshot<List<FestivalSet>> setSnap,
                      ) {
                        if (!stageSnap.hasData ||
                            !artistSnap.hasData ||
                            !setSnap.hasData) {
                          return const Center(
                            child: CircularProgressIndicator(),
                          );
                        }
                        final List<FestivalStage> stages = stageSnap.data!;
                        final List<FestivalArtist> artists = artistSnap.data!;
                        final List<FestivalSet> sets = setSnap.data!;
                        final List<FestivalSet> untimed = sets
                            .where((FestivalSet s) => s.startAt == null)
                            .toList();
                        String stageName(String id) => stages
                            .firstWhere(
                              (FestivalStage s) => s.id == id,
                              orElse: () => const FestivalStage(
                                id: '',
                                name: 'No stage',
                                color: Colors.grey,
                                sortOrder: 0,
                              ),
                            )
                            .name;
                        String setName(FestivalSet s) => s.title.isNotEmpty
                            ? s.title
                            : artists
                                  .where(
                                    (FestivalArtist a) =>
                                        s.artistIds.contains(a.id),
                                  )
                                  .map((FestivalArtist a) => a.name)
                                  .join(' b2b ');
                        final Map<String, Color> stageColors =
                            <String, Color>{
                              for (final FestivalStage s in stages)
                                s.id: s.color,
                            };
                        Widget setRow(FestivalSet s) => AdminRow(
                          leading: Container(
                            width: 4,
                            height: 36,
                            decoration: BoxDecoration(
                              color: stageColors[s.stageId] ?? Colors.grey,
                              borderRadius: BorderRadius.circular(2),
                            ),
                          ),
                          title: setName(s).isEmpty
                              ? 'Untitled set'
                              : setName(s),
                          pill: s.isPublished
                              ? null
                              : const AdminPill.published(published: false),
                          details: <String>[
                            '${festivalSetTimeRange(s)}, ${stageName(s.stageId)}',
                          ],
                          onTap: () => _editSet(context, stages, artists, s),
                          trailing: <Widget>[
                            _DeleteButton(
                              onDelete: () => repository.deleteContent(
                                festival.id,
                                'sets',
                                s.id,
                              ),
                            ),
                          ],
                        );
                        Widget setGroup(String title, List<FestivalSet> sets) =>
                            Padding(
                              padding: const EdgeInsets.only(bottom: 24),
                              child: AdminListCard(
                                title: title,
                                children: <Widget>[
                                  for (final FestivalSet s in sets) setRow(s),
                                ],
                              ),
                            );
                        return ListView(
                          padding: _pagePadding(context),
                          children: <Widget>[
                            _Section(
                              title: 'Stages',
                              children: <Widget>[
                                Wrap(
                                  spacing: 8,
                                  runSpacing: 8,
                                  children: <Widget>[
                                    for (final FestivalStage stage in stages)
                                      InputChip(
                                        avatar: CircleAvatar(
                                          backgroundColor: stage.color,
                                          radius: 6,
                                        ),
                                        label: Text(stage.name),
                                        onPressed: () =>
                                            _editStage(context, stage),
                                        deleteButtonTooltipMessage:
                                            'Delete ${stage.name}',
                                        onDeleted: () async {
                                          if (await confirmAdminDelete(
                                            context,
                                            title: 'Delete ${stage.name}?',
                                            body:
                                                'Sets on this stage stay in the schedule without a stage until you move them.',
                                          )) {
                                            await repository.deleteContent(
                                              festival.id,
                                              'stages',
                                              stage.id,
                                            );
                                          }
                                        },
                                      ),
                                    ActionChip(
                                      avatar: const Icon(Icons.add, size: 18),
                                      label: const Text('Add stage'),
                                      onPressed: () => _editStage(context),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                            Row(
                              children: <Widget>[
                                Expanded(
                                  child: Text(
                                    sets.isEmpty
                                        ? ''
                                        : _countWithDrafts(
                                            sets.length,
                                            sets
                                                .where(
                                                  (FestivalSet s) =>
                                                      !s.isPublished,
                                                )
                                                .length,
                                            'set',
                                            'sets',
                                          ),
                                    style: const TextStyle(
                                      color: PlutoColors.muted,
                                    ),
                                  ),
                                ),
                                FilledButton.icon(
                                  onPressed: () =>
                                      _editSet(context, stages, artists),
                                  icon: const Icon(Icons.add),
                                  label: const Text('Add set'),
                                ),
                              ],
                            ),
                            const SizedBox(height: 16),
                            if (sets.isEmpty)
                              const AdminEmptyState(
                                icon: Icons.schedule,
                                title: 'No sets yet',
                                body:
                                    'Add your stages first, then place each artist on one.',
                              ),
                            for (final FestivalScheduleDay day
                                in groupSetsByDay(sets))
                              setGroup(
                                '${festivalWeekday(day.day)}, ${festivalShortDate(day.day)}',
                                day.sets,
                              ),
                            if (untimed.isNotEmpty)
                              setGroup('No time yet', untimed),
                          ],
                        );
                      },
                ),
          ),
    );
  }
}

class _StageDialog extends StatefulWidget {
  const _StageDialog({this.stage});

  final FestivalStage? stage;

  @override
  State<_StageDialog> createState() => _StageDialogState();
}

class _StageDialogState extends State<_StageDialog> {
  late final TextEditingController _name = TextEditingController(
    text: widget.stage?.name,
  );
  late String _color = widget.stage == null
      ? _accentPresets.first
      : festivalColorHex(widget.stage!.color);
  late final TextEditingController _order = TextEditingController(
    text: '${widget.stage?.sortOrder ?? 0}',
  );

  @override
  Widget build(BuildContext context) {
    return _FormDialog(
      title: widget.stage == null ? 'Add stage' : 'Edit stage',
      onSave: () => _name.text.trim().isEmpty
          ? null
          : <String, dynamic>{
              'name': _name.text.trim(),
              'color': _color,
              'sortOrder': int.tryParse(_order.text.trim()) ?? 0,
            },
      children: <Widget>[
        _field(_name, 'Stage name', hint: 'Main Stage'),
        Wrap(
          spacing: 8,
          children: <Widget>[
            for (final String hex in _accentPresets)
              ChoiceChip(
                label: const SizedBox(width: 8),
                avatar: CircleAvatar(backgroundColor: parseFestivalColor(hex)),
                selected: _color == hex,
                onSelected: (_) => setState(() => _color = hex),
              ),
          ],
        ),
        _field(_order, 'Order (lower comes first)', number: true),
      ],
    );
  }
}

class _SetDialog extends StatefulWidget {
  const _SetDialog({
    required this.stages,
    required this.artists,
    this.set,
    this.defaultDay,
  });

  final FestivalSet? set;
  final List<FestivalStage> stages;
  final List<FestivalArtist> artists;
  final DateTime? defaultDay;

  @override
  State<_SetDialog> createState() => _SetDialogState();
}

class _SetDialogState extends State<_SetDialog> {
  late final TextEditingController _title = TextEditingController(
    text: widget.set?.title,
  );
  late final TextEditingController _notes = TextEditingController(
    text: widget.set?.notes,
  );
  late Set<String> _artistIds = (widget.set?.artistIds ?? <String>[]).toSet();
  final TextEditingController _artistSearch = TextEditingController();

  @override
  void dispose() {
    _title.dispose();
    _notes.dispose();
    _artistSearch.dispose();
    super.dispose();
  }
  late String _stageId =
      widget.stages.any((FestivalStage s) => s.id == widget.set?.stageId)
      ? widget.set!.stageId
      : widget.stages.first.id;
  late DateTime? _startAt = widget.set?.startAt;
  late DateTime? _endAt = widget.set?.endAt;
  late bool _published = widget.set?.isPublished ?? false;
  String _error = '';

  @override
  Widget build(BuildContext context) {
    return _FormDialog(
      title: widget.set == null ? 'Add set' : 'Edit set',
      error: _error,
      onSave: () {
        if (_title.text.trim().isEmpty && _artistIds.isEmpty) {
          setState(() => _error = 'Pick an artist or give the set a title.');
          return null;
        }
        if (_startAt != null && _endAt != null && !_endAt!.isAfter(_startAt!)) {
          setState(() => _error = 'The set must end after it starts.');
          return null;
        }
        return <String, dynamic>{
          'title': _title.text.trim(),
          'artistIds': _artistIds.toList(),
          'stageId': _stageId,
          'startAt': _startAt,
          'endAt': _endAt,
          'notes': _notes.text.trim(),
          'isPublished': _published,
        };
      },
      children: <Widget>[
        // Pick from a searchable menu; picked artists show as chips (more
        // than one makes a b2b set).
        LayoutBuilder(
          builder: (BuildContext context, BoxConstraints constraints) =>
              DropdownMenu<String>(
                key: ValueKey<int>(_artistIds.length),
                width: constraints.maxWidth,
                controller: _artistSearch,
                enableFilter: true,
                requestFocusOnTap: true,
                menuHeight: 320,
                label: Text(
                  _artistIds.isEmpty ? 'Artist' : 'Add another artist (b2b)',
                ),
                leadingIcon: const Icon(Icons.person_search_outlined),
                dropdownMenuEntries: <DropdownMenuEntry<String>>[
                  for (final FestivalArtist a in widget.artists)
                    if (!_artistIds.contains(a.id))
                      DropdownMenuEntry<String>(value: a.id, label: a.name),
                ],
                onSelected: (String? id) {
                  if (id == null) return;
                  setState(() => _artistIds = <String>{..._artistIds, id});
                  _artistSearch.clear();
                },
              ),
        ),
        if (_artistIds.isNotEmpty) ...<Widget>[
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: <Widget>[
              for (final FestivalArtist a in widget.artists)
                if (_artistIds.contains(a.id))
                  InputChip(
                    label: Text(a.name),
                    onDeleted: () => setState(
                      () => _artistIds = _artistIds.toSet()..remove(a.id),
                    ),
                  ),
            ],
          ),
        ],
        _field(_title, 'Title (optional)', hint: 'Sunrise sound bath'),
        DropdownButtonFormField<String>(
          initialValue: _stageId,
          decoration: const InputDecoration(labelText: 'Stage'),
          items: <DropdownMenuItem<String>>[
            for (final FestivalStage s in widget.stages)
              DropdownMenuItem<String>(value: s.id, child: Text(s.name)),
          ],
          onChanged: (String? v) => setState(() => _stageId = v ?? _stageId),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          children: <Widget>[
            _DateTimeButton(
              label: 'Starts',
              value: _startAt,
              initialDate: widget.defaultDay,
              onChanged: (DateTime v) => setState(() {
                _startAt = v;
                _endAt ??= v.add(const Duration(hours: 1));
              }),
            ),
            _DateTimeButton(
              label: 'Ends',
              value: _endAt,
              initialDate: _startAt ?? widget.defaultDay,
              onChanged: (DateTime v) => setState(() => _endAt = v),
            ),
          ],
        ),
        const Padding(
          padding: EdgeInsets.only(top: 6),
          child: Text(
            'Sets before 6 AM show under the previous night.',
            style: TextStyle(fontSize: 12),
          ),
        ),
        _field(_notes, 'Notes', lines: 2),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Published'),
          value: _published,
          onChanged: (bool v) => setState(() => _published = v),
        ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// Info

class _VendorsTab extends StatefulWidget {
  const _VendorsTab({required this.festival, required this.repository});

  final Festival festival;
  final FestivalRepository repository;

  @override
  State<_VendorsTab> createState() => _VendorsTabState();
}

class _VendorsTabState extends State<_VendorsTab> {
  late final Stream<List<FestivalVendor>> _vendors = widget.repository
      .watchVendors(widget.festival.id, includeDrafts: true);
  late final Stream<List<FestivalMapPin>> _pins = widget.repository
      .watchMapPins(widget.festival.id, includeDrafts: true);
  List<FestivalMapPin> _pinList = const <FestivalMapPin>[];
  StreamSubscription<List<FestivalMapPin>>? _pinSub;

  @override
  void initState() {
    super.initState();
    _pinSub = _pins.listen((List<FestivalMapPin> pins) {
      if (mounted) setState(() => _pinList = pins);
    }, onError: (Object _) {});
  }

  @override
  void dispose() {
    _pinSub?.cancel();
    super.dispose();
  }

  Future<void> _edit([FestivalVendor? vendor]) async {
    final Map<String, dynamic>? result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (BuildContext context) => _VendorDialog(
        festivalId: widget.festival.id,
        vendor: vendor,
        pins: _pinList,
      ),
    );
    if (result == null) return;
    if (result['_delete'] == true && vendor != null) {
      await widget.repository.deleteContent(
        widget.festival.id,
        'vendors',
        vendor.id,
      );
      return;
    }
    await widget.repository.saveContent(
      widget.festival.id,
      'vendors',
      vendor?.id,
      result,
    );
  }

  @override
  Widget build(BuildContext context) {
    return _ContentList<FestivalVendor>(
      stream: _vendors,
      addLabel: 'Add vendor',
      onAdd: _edit,
      icon: Icons.storefront_outlined,
      empty: 'No vendors yet',
      emptyHint:
          'Turn on "Food & vendors" in Settings when the list is ready.',
      countLabel: (List<FestivalVendor> all) => _countWithDrafts(
        all.length,
        all.where((FestivalVendor v) => !v.isPublished).length,
        'vendor',
        'vendors',
      ),
      itemBuilder: (FestivalVendor v) => AdminRow(
        leading: AdminThumb(
          icon: v.category.icon,
          image: v.imageUrl.isEmpty ? null : NetworkImage(v.imageUrl),
        ),
        title: v.name,
        pill: v.isPublished ? null : const AdminPill.published(published: false),
        details: <String>[
          <String>[
            v.category.label,
            if (v.hours.isNotEmpty) v.hours,
            if (v.mapPinId.isNotEmpty) 'on the map',
          ].join(', '),
        ],
        onTap: () => _edit(v),
        trailing: <Widget>[_DeleteButton(
          onDelete: () => widget.repository.deleteContent(
            widget.festival.id,
            'vendors',
            v.id,
          ),
        )],
      ),
    );
  }
}

class _VendorDialog extends StatefulWidget {
  const _VendorDialog({
    required this.festivalId,
    required this.pins,
    this.vendor,
  });

  final String festivalId;
  final FestivalVendor? vendor;
  final List<FestivalMapPin> pins;

  @override
  State<_VendorDialog> createState() => _VendorDialogState();
}

class _VendorDialogState extends State<_VendorDialog> {
  late final TextEditingController _name = TextEditingController(
    text: widget.vendor?.name,
  );
  late final TextEditingController _description = TextEditingController(
    text: widget.vendor?.description,
  );
  late final TextEditingController _menu = TextEditingController(
    text: widget.vendor?.menu,
  );
  late final TextEditingController _hours = TextEditingController(
    text: widget.vendor?.hours,
  );
  late final TextEditingController _image = TextEditingController(
    text: widget.vendor?.imageUrl,
  );
  late final TextEditingController _order = TextEditingController(
    text: '${widget.vendor?.sortOrder ?? 0}',
  );
  late FestivalVendorCategory _category =
      widget.vendor?.category ?? FestivalVendorCategory.food;
  late final Set<String> _dietary = <String>{...?widget.vendor?.dietary};
  late String _pinId = widget.vendor?.mapPinId ?? '';
  late bool _published = widget.vendor?.isPublished ?? false;

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    _menu.dispose();
    _hours.dispose();
    _image.dispose();
    _order.dispose();
    super.dispose();
  }

  Future<void> _upload() async {
    final String? url = await _pickAndUpload(
      context,
      festivalId: widget.festivalId,
      folder: 'vendors',
    );
    if (url != null) setState(() => _image.text = url);
  }

  @override
  Widget build(BuildContext context) {
    final bool pinKnown =
        _pinId.isEmpty || widget.pins.any((FestivalMapPin p) => p.id == _pinId);
    return _FormDialog(
      title: widget.vendor == null ? 'Add vendor' : 'Edit vendor',
      deleteLabel: widget.vendor == null ? null : 'Delete vendor',
      onSave: () {
        if (_name.text.trim().isEmpty) return null;
        return <String, dynamic>{
          'name': _name.text.trim(),
          'category': _category.name,
          'description': _description.text.trim(),
          'menu': _menu.text.trim(),
          'hours': _hours.text.trim(),
          'imageUrl': _image.text.trim(),
          'mapPinId': pinKnown ? _pinId : '',
          'dietary': <String>[
            for (final String tag in festivalDietaryTags)
              if (_dietary.contains(tag)) tag,
          ],
          'isPublished': _published,
          'sortOrder': int.tryParse(_order.text.trim()) ?? 0,
        };
      },
      children: <Widget>[
        _field(_name, 'Name', hint: 'Taco Truck'),
        DropdownButtonFormField<FestivalVendorCategory>(
          initialValue: _category,
          decoration: const InputDecoration(labelText: 'Type'),
          items: <DropdownMenuItem<FestivalVendorCategory>>[
            for (final FestivalVendorCategory c
                in FestivalVendorCategory.values)
              DropdownMenuItem<FestivalVendorCategory>(
                value: c,
                child: Row(
                  children: <Widget>[
                    Icon(c.icon, size: 20),
                    const SizedBox(width: 10),
                    Text(c.label),
                  ],
                ),
              ),
          ],
          onChanged: (FestivalVendorCategory? c) =>
              setState(() => _category = c ?? _category),
        ),
        const SizedBox(height: 10),
        _field(_hours, 'Hours', hint: 'Fri–Sun, noon to 2 AM'),
        _field(_description, 'About', lines: 3),
        _field(
          _menu,
          'Menu',
          hint: 'One item per line, e.g.\nVeggie burrito – \$12\nHorchata – \$5',
          lines: 5,
        ),
        const Padding(
          padding: EdgeInsets.only(bottom: 6),
          child: Text('Dietary options'),
        ),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: <Widget>[
            for (final String tag in festivalDietaryTags)
              FilterChip(
                label: Text(tag),
                selected: _dietary.contains(tag),
                onSelected: (bool on) => setState(() {
                  if (on) {
                    _dietary.add(tag);
                  } else {
                    _dietary.remove(tag);
                  }
                }),
              ),
          ],
        ),
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(
          initialValue: pinKnown ? _pinId : '',
          decoration: const InputDecoration(
            labelText: 'Map pin',
            helperText: 'Adds "Show on map". Place the pin in the Map tab.',
          ),
          items: <DropdownMenuItem<String>>[
            const DropdownMenuItem<String>(value: '', child: Text('None')),
            for (final FestivalMapPin pin in widget.pins)
              DropdownMenuItem<String>(
                value: pin.id,
                child: Row(
                  children: <Widget>[
                    Icon(pin.type.icon, color: pin.type.color, size: 20),
                    const SizedBox(width: 10),
                    Flexible(
                      child: Text(pin.title, overflow: TextOverflow.ellipsis),
                    ),
                  ],
                ),
              ),
          ],
          onChanged: (String? id) => setState(() => _pinId = id ?? ''),
        ),
        const SizedBox(height: 10),
        Row(
          children: <Widget>[
            Expanded(child: _field(_image, 'Photo or logo URL')),
            const SizedBox(width: 8),
            IconButton(
              tooltip: 'Upload photo',
              onPressed: _upload,
              icon: const Icon(Icons.upload),
            ),
          ],
        ),
        _field(_order, 'Order (lower comes first)', number: true),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Published'),
          subtitle: const Text('Drafts are only visible to admins.'),
          value: _published,
          onChanged: (bool v) => setState(() => _published = v),
        ),
      ],
    );
  }
}

class _InfoTab extends StatelessWidget {
  const _InfoTab({required this.festival, required this.repository});

  final Festival festival;
  final FestivalRepository repository;

  Future<void> _edit(
    BuildContext context, [
    FestivalInfoSection? section,
  ]) async {
    final Map<String, dynamic>? result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (BuildContext context) => _InfoDialog(section: section),
    );
    if (result == null) return;
    await repository.saveContent(festival.id, 'info', section?.id, result);
  }

  @override
  Widget build(BuildContext context) {
    return _ContentList<FestivalInfoSection>(
      stream: repository.watchInfo(
        festival.id,
        access: FestivalAccessLevel.admin,
      ),
      addLabel: 'Add section',
      onAdd: () => _edit(context),
      icon: Icons.menu_book_outlined,
      empty: 'No info sections yet',
      emptyHint: 'Try "Import 2026 guide copy" in Settings.',
      countLabel: (List<FestivalInfoSection> all) => _countWithDrafts(
        all.length,
        all.where((FestivalInfoSection s) => !s.isPublished).length,
        'section',
        'sections',
      ),
      itemBuilder: (FestivalInfoSection s) => AdminRow(
        leading: AdminThumb(icon: s.category.icon),
        title: s.title,
        pill: s.isPublished ? null : const AdminPill.published(published: false),
        details: <String>[
          '${s.category.label}${s.holdersOnly ? ', ticket holders only' : ''}',
        ],
        onTap: () => _edit(context, s),
        trailing: <Widget>[_DeleteButton(
          onDelete: () => repository.deleteContent(festival.id, 'info', s.id),
        )],
      ),
    );
  }
}

class _InfoDialog extends StatefulWidget {
  const _InfoDialog({this.section});

  final FestivalInfoSection? section;

  @override
  State<_InfoDialog> createState() => _InfoDialogState();
}

class _InfoDialogState extends State<_InfoDialog> {
  late final TextEditingController _title = TextEditingController(
    text: widget.section?.title,
  );
  late final TextEditingController _body = TextEditingController(
    text: widget.section?.body,
  );
  late final TextEditingController _order = TextEditingController(
    text: '${widget.section?.sortOrder ?? 0}',
  );
  late FestivalInfoCategory _category =
      widget.section?.category ?? FestivalInfoCategory.essentials;
  late bool _holdersOnly = widget.section?.holdersOnly ?? false;
  late bool _published = widget.section?.isPublished ?? false;

  @override
  Widget build(BuildContext context) {
    return _FormDialog(
      title: widget.section == null ? 'Add info section' : 'Edit info section',
      onSave: () => _title.text.trim().isEmpty
          ? null
          : <String, dynamic>{
              'title': _title.text.trim(),
              'body': _body.text.trim(),
              'category': _category.name,
              'holdersOnly': _holdersOnly,
              'isPublished': _published,
              'sortOrder': int.tryParse(_order.text.trim()) ?? 0,
            },
      children: <Widget>[
        _field(_title, 'Title'),
        DropdownButtonFormField<FestivalInfoCategory>(
          initialValue: _category,
          decoration: const InputDecoration(labelText: 'Category'),
          items: <DropdownMenuItem<FestivalInfoCategory>>[
            for (final FestivalInfoCategory c in FestivalInfoCategory.values)
              DropdownMenuItem<FestivalInfoCategory>(
                value: c,
                child: Text(c.label),
              ),
          ],
          onChanged: (FestivalInfoCategory? v) =>
              setState(() => _category = v ?? _category),
        ),
        _field(_body, 'Text', lines: 8),
        _field(_order, 'Order (lower comes first)', number: true),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Ticket holders only'),
          subtitle: const Text(
            'Use for exact venue, directions and crew details.',
          ),
          value: _holdersOnly,
          onChanged: (bool v) => setState(() => _holdersOnly = v),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Published'),
          value: _published,
          onChanged: (bool v) => setState(() => _published = v),
        ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// Updates

class _UpdatesTab extends StatelessWidget {
  const _UpdatesTab({required this.festival, required this.repository});

  final Festival festival;
  final FestivalRepository repository;

  Future<void> _edit(BuildContext context, [FestivalUpdate? update]) async {
    final Map<String, dynamic>? result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (BuildContext context) => _UpdateDialog(update: update),
    );
    if (result == null) return;
    await repository.saveContent(festival.id, 'updates', update?.id, result);
  }

  @override
  Widget build(BuildContext context) {
    return _ContentList<FestivalUpdate>(
      stream: repository.watchUpdates(festival.id, includeDrafts: true),
      addLabel: 'Post update',
      onAdd: () => _edit(context),
      icon: Icons.campaign_outlined,
      empty: 'No updates yet',
      emptyHint:
          'Turn on "Send as push notification" to reach phones when you publish.',
      countLabel: (List<FestivalUpdate> all) => _countWithDrafts(
        all.length,
        all.where((FestivalUpdate u) => !u.isPublished).length,
        'update',
        'updates',
      ),
      itemBuilder: (FestivalUpdate u) => AdminRow(
        leading: AdminThumb(
          icon: u.isUrgent ? Icons.priority_high : Icons.campaign_outlined,
          color: u.isUrgent ? PlutoColors.orange : PlutoColors.lilac,
        ),
        title: u.title,
        pill: !u.isPublished
            ? const AdminPill.published(published: false)
            : u.isPinned
            ? const AdminPill('Pinned')
            : null,
        details: <String>[
          <String>[
            if (u.publishedAt != null)
              '${festivalShortDate(u.publishedAt!)}, ${festivalTimeLabel(u.publishedAt!)}',
            if (u.isUrgent) 'urgent',
            if (u.pushSentAt != null)
              'push sent${u.pushRecipients == null ? '' : ' to ${u.pushRecipients} devices'}'
            else if (u.sendPush && u.isPublished)
              'push sending'
            else if (u.sendPush)
              'push goes out when published',
          ].join(', '),
        ],
        onTap: () => _edit(context, u),
        trailing: <Widget>[_DeleteButton(
          onDelete: () =>
              repository.deleteContent(festival.id, 'updates', u.id),
        )],
      ),
    );
  }
}

class _UpdateDialog extends StatefulWidget {
  const _UpdateDialog({this.update});

  final FestivalUpdate? update;

  @override
  State<_UpdateDialog> createState() => _UpdateDialogState();
}

class _UpdateDialogState extends State<_UpdateDialog> {
  late final TextEditingController _title = TextEditingController(
    text: widget.update?.title,
  );
  late final TextEditingController _body = TextEditingController(
    text: widget.update?.body,
  );
  late bool _urgent = widget.update?.isUrgent ?? false;
  late bool _pinned = widget.update?.isPinned ?? false;
  late bool _published = widget.update?.isPublished ?? true;
  late bool _push = widget.update?.sendPush ?? false;
  bool get _pushSent => widget.update?.pushSentAt != null;

  @override
  Widget build(BuildContext context) {
    return _FormDialog(
      title: widget.update == null ? 'Post update' : 'Edit update',
      onSave: () => _title.text.trim().isEmpty
          ? null
          : <String, dynamic>{
              'title': _title.text.trim(),
              'body': _body.text.trim(),
              'isUrgent': _urgent,
              'isPinned': _pinned,
              'isPublished': _published,
              if (!_pushSent) 'sendPush': _push,
              // First publish stamps the time shown to attendees.
              if (_published && widget.update?.publishedAt == null)
                'publishedAt': DateTime.now(),
            },
      children: <Widget>[
        _field(_title, 'Headline', hint: 'Gates open at 2 PM'),
        _field(_body, 'Details', lines: 5),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Urgent'),
          subtitle: const Text('Highlighted in the festival accent color.'),
          value: _urgent,
          onChanged: (bool v) => setState(() => _urgent = v),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Pin to top'),
          value: _pinned,
          onChanged: (bool v) => setState(() => _pinned = v),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Published'),
          value: _published,
          onChanged: (bool v) => setState(() => _published = v),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Send as push notification'),
          subtitle: Text(
            _pushSent
                ? 'Already sent. Edits won’t send it again.'
                : 'Goes to ticket holders (and followers when Updates are public) the moment it’s published. Sent once.',
          ),
          value: _pushSent || _push,
          onChanged: _pushSent ? null : (bool v) => setState(() => _push = v),
        ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// Access

class _AccessTab extends StatefulWidget {
  const _AccessTab({required this.festival, required this.repository});

  final Festival festival;
  final FestivalRepository repository;

  @override
  State<_AccessTab> createState() => _AccessTabState();
}

class _AccessTabState extends State<_AccessTab> {
  final TextEditingController _uid = TextEditingController();
  String _message = '';

  @override
  void dispose() {
    _uid.dispose();
    super.dispose();
  }

  Future<void> _grant() async {
    final String uid = _uid.text.trim();
    if (uid.isEmpty) return;
    try {
      await widget.repository.grantManualAccess(widget.festival.id, uid);
      _uid.clear();
      setState(() => _message = 'Access granted.');
    } catch (error) {
      setState(() => _message = 'Could not grant access: $error');
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: _pagePadding(context),
      children: <Widget>[
        _Section(
          title: 'Crew, artists and volunteers',
          subtitle: 'Ticket holders get access automatically. Add people here by their Pluto account ID to unlock the hub without a ticket.',
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(child: _field(_uid, 'Account ID')),
                const SizedBox(width: 8),
                FilledButton(onPressed: _grant, child: const Text('Grant')),
              ],
            ),
            if (_message.isNotEmpty) Text(_message),
            const SizedBox(height: 8),
            StreamBuilder<List<String>>(
              stream: widget.repository.watchManualAccessUids(
                widget.festival.id,
              ),
              builder:
                  (BuildContext context, AsyncSnapshot<List<String>> snap) {
                    final List<String> uids = snap.data ?? const <String>[];
                    if (uids.isEmpty)
                      return const Text('No manual grants yet.');
                    return Column(
                      children: <Widget>[
                        for (final String uid in uids)
                          ListTile(
                            dense: true,
                            leading: const Icon(Icons.badge_outlined),
                            title: SelectableText(uid),
                            trailing: TextButton(
                              onPressed: () => widget.repository
                                  .revokeManualAccess(widget.festival.id, uid),
                              child: const Text('Revoke'),
                            ),
                          ),
                      ],
                    );
                  },
            ),
          ],
        ),
      ],
    );
  }
}

// -----------------------------------------------------------------------------
// Shared admin widgets

class _ContentList<T> extends StatelessWidget {
  const _ContentList({
    required this.stream,
    required this.addLabel,
    required this.onAdd,
    required this.icon,
    required this.empty,
    required this.countLabel,
    required this.itemBuilder,
    this.emptyHint,
  });

  final Stream<List<T>> stream;
  final String addLabel;
  final VoidCallback onAdd;
  final IconData icon;
  final String empty;
  final String? emptyHint;
  final String Function(List<T> items) countLabel;
  final Widget Function(T item) itemBuilder;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<List<T>>(
      stream: stream,
      builder: (BuildContext context, AsyncSnapshot<List<T>> snap) {
        if (snap.hasError) {
          return Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text('This list could not be loaded: ${snap.error}'),
            ),
          );
        }
        if (!snap.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        final List<T> items = snap.data!;
        return ListView(
          padding: _pagePadding(context),
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    items.isEmpty ? '' : countLabel(items),
                    style: const TextStyle(color: PlutoColors.muted),
                  ),
                ),
                const SizedBox(width: 12),
                FilledButton.icon(
                  onPressed: onAdd,
                  icon: const Icon(Icons.add),
                  label: Text(addLabel),
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (items.isEmpty)
              AdminEmptyState(icon: icon, title: empty, body: emptyHint)
            else
              AdminListCard(
                children: <Widget>[
                  for (final T item in items) itemBuilder(item),
                ],
              ),
          ],
        );
      },
    );
  }
}

/// "27 artists, 3 drafts"
String _countWithDrafts(int count, int drafts, String one, String many) =>
    '$count ${count == 1 ? one : many}'
    '${drafts == 0 ? '' : ', $drafts ${drafts == 1 ? 'draft' : 'drafts'}'}';

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.children, this.subtitle});

  final String title;
  final String? subtitle;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              title,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
            ),
            if (subtitle != null) ...<Widget>[
              const SizedBox(height: 4),
              Text(
                subtitle!,
                style: const TextStyle(color: PlutoColors.muted, height: 1.45),
              ),
            ],
            const SizedBox(height: 16),
            ...children,
          ],
        ),
      ),
    );
  }
}

class _FormDialog extends StatelessWidget {
  const _FormDialog({
    required this.title,
    required this.children,
    required this.onSave,
    this.error = '',
    this.deleteLabel,
  });

  final String title;
  final List<Widget> children;
  final Map<String, dynamic>? Function() onSave;
  final String error;

  /// When set, shows a delete button that asks first, then closes the
  /// dialog with `{'_delete': true}`.
  final String? deleteLabel;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(title),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              ...children,
              if (error.isNotEmpty)
                Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        if (deleteLabel != null)
          TextButton.icon(
            style: TextButton.styleFrom(
              foregroundColor: Theme.of(context).colorScheme.error,
            ),
            onPressed: () async {
              final NavigatorState navigator = Navigator.of(context);
              final bool ok = await confirmAdminDelete(
                context,
                title: '$deleteLabel?',
                body: 'This can’t be undone.',
              );
              if (ok) {
                navigator.pop(<String, dynamic>{'_delete': true});
              }
            },
            icon: const Icon(Icons.delete_outline),
            label: Text(deleteLabel!),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            final Map<String, dynamic>? result = onSave();
            if (result != null) Navigator.of(context).pop(result);
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}

class _NameDialog extends StatefulWidget {
  const _NameDialog();

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  final TextEditingController _name = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('New festival'),
      content: TextField(
        controller: _name,
        autofocus: true,
        decoration: const InputDecoration(
          labelText: 'Name',
          hintText: 'Manafest 2027',
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_name.text),
          child: const Text('Create'),
        ),
      ],
    );
  }
}

class _DateTimeButton extends StatelessWidget {
  const _DateTimeButton({
    required this.label,
    required this.value,
    required this.onChanged,
    this.initialDate,
  });

  final String label;
  final DateTime? value;
  final DateTime? initialDate;
  final ValueChanged<DateTime> onChanged;

  Future<void> _pick(BuildContext context) async {
    final DateTime seed = value ?? initialDate ?? DateTime.now();
    final DateTime? date = await showDatePicker(
      context: context,
      initialDate: seed,
      firstDate: DateTime(2024),
      lastDate: DateTime(2035),
    );
    if (date == null || !context.mounted) return;
    final TimeOfDay? time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(seed),
    );
    if (time == null) return;
    onChanged(
      DateTime(date.year, date.month, date.day, time.hour, time.minute),
    );
  }

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      onPressed: () => _pick(context),
      icon: const Icon(Icons.event),
      label: Text(
        value == null
            ? '$label: not set'
            : '$label: ${festivalWeekday(value!)} ${festivalShortDate(value!)}, ${festivalTimeLabel(value!)}',
      ),
    );
  }
}

class _DeleteButton extends StatelessWidget {
  const _DeleteButton({required this.onDelete});

  final Future<void> Function() onDelete;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      tooltip: 'Delete',
      icon: const Icon(Icons.delete_outline, color: PlutoColors.muted),
      onPressed: () async {
        final bool ok = await confirmAdminDelete(
          context,
          title: 'Delete this?',
          body: 'This can’t be undone.',
        );
        if (ok) await onDelete();
      },
    );
  }
}

Widget _field(
  TextEditingController controller,
  String label, {
  String? hint,
  int lines = 1,
  bool number = false,
}) {
  return Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: TextField(
      controller: controller,
      minLines: lines,
      maxLines: lines == 1 ? 1 : lines + 4,
      keyboardType: number ? TextInputType.number : null,
      decoration: InputDecoration(labelText: label, hintText: hint),
    ),
  );
}

Future<bool?> _confirm(
  BuildContext context, {
  required String title,
  required String body,
  required String action,
}) {
  return showDialog<bool>(
    context: context,
    builder: (BuildContext context) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(action),
        ),
      ],
    ),
  );
}

/// Picks an image and uploads it to public storage; returns its URL.
Future<String?> _pickAndUpload(
  BuildContext context, {
  required String festivalId,
  required String folder,
  ValueChanged<double>? onAspect,
}) async {
  final FilePickerResult? result = await FilePicker.platform.pickFiles(
    type: FileType.custom,
    allowedExtensions: <String>['png', 'jpg', 'jpeg', 'webp'],
    withData: true,
  );
  final PlatformFile? file = result?.files.firstOrNull;
  final Uint8List? bytes = file?.bytes;
  if (file == null || bytes == null) return null;
  if (bytes.lengthInBytes > PublicMediaRepository.maxImageBytes) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Images must be 5 MB or smaller.')),
      );
    }
    return null;
  }
  if (onAspect != null) {
    try {
      final ui.Codec codec = await ui.instantiateImageCodec(bytes);
      final ui.Image image = (await codec.getNextFrame()).image;
      if (image.height > 0) onAspect(image.width / image.height);
      image.dispose();
      codec.dispose();
    } catch (_) {
      // Unknown shape: the map measures it when it loads instead.
    }
  }
  final String extension = (file.extension ?? 'jpg').toLowerCase();
  final String mimeType = switch (extension) {
    'png' => 'image/png',
    'webp' => 'image/webp',
    _ => 'image/jpeg',
  };
  try {
    final PublicMediaUpload upload = await PublicMediaRepository()
        .uploadFestivalImage(
          festivalId: festivalId,
          folder: folder,
          dataUrl: encodeDataUrl(bytes: bytes, mimeType: mimeType),
        );
    return upload.downloadUrl;
  } catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Upload failed: $error')));
    }
    return null;
  }
}

// -----------------------------------------------------------------------------
// Map

class _MapTab extends StatefulWidget {
  const _MapTab({required this.festival, required this.repository});

  final Festival festival;
  final FestivalRepository repository;

  @override
  State<_MapTab> createState() => _MapTabState();
}

class _MapTabState extends State<_MapTab> {
  late final TextEditingController _directions = TextEditingController(
    text: widget.festival.directionsUrl,
  );
  late final TextEditingController _topLeft = TextEditingController(
    text: widget.festival.mapBounds == null
        ? ''
        : '${widget.festival.mapBounds!.north}, ${widget.festival.mapBounds!.west}',
  );
  late final TextEditingController _bottomRight = TextEditingController(
    text: widget.festival.mapBounds == null
        ? ''
        : '${widget.festival.mapBounds!.south}, ${widget.festival.mapBounds!.east}',
  );
  late final Stream<List<FestivalMapPin>> _pins = widget.repository
      .watchMapPins(widget.festival.id, includeDrafts: true);

  /// The pin that moves on the next tap, if any.
  String? _movingId;
  String _message = '';
  bool _showOverlay = false;

  @override
  void dispose() {
    _directions.dispose();
    _topLeft.dispose();
    _bottomRight.dispose();
    super.dispose();
  }

  Future<void> _saveBounds() async {
    if (_topLeft.text.trim().isEmpty && _bottomRight.text.trim().isEmpty) {
      await widget.repository.saveFestival(
        widget.festival.id,
        <String, dynamic>{'mapBounds': FieldValue.delete()},
      );
      if (mounted) setState(() => _message = 'GPS dot turned off.');
      return;
    }
    final ({double lat, double lng})? a = parseLatLng(_topLeft.text);
    final ({double lat, double lng})? b = parseLatLng(_bottomRight.text);
    final FestivalMapBounds? bounds = a == null || b == null
        ? null
        : FestivalMapBounds.tryCreate(
            north: a.lat,
            west: a.lng,
            south: b.lat,
            east: b.lng,
          );
    if (bounds == null) {
      setState(
        () => _message =
            'Check the corners: top-left must be north-west of bottom-right, '
            'written like 35.6012, -82.5543.',
      );
      return;
    }
    await widget.repository.saveFestival(
      widget.festival.id,
      <String, dynamic>{'mapBounds': bounds.toJson()},
    );
    if (mounted) setState(() => _message = 'GPS corners saved.');
  }

  Future<void> _uploadMap() async {
    double aspect = 0;
    final String? url = await _pickAndUpload(
      context,
      festivalId: widget.festival.id,
      folder: 'map',
      onAspect: (double value) => aspect = value,
    );
    if (url == null) return;
    await widget.repository.saveFestival(widget.festival.id, <String, dynamic>{
      'mapImageUrl': url,
      // The satellite photo sets the shape when there is one.
      if (widget.festival.satelliteImageUrl.isEmpty && aspect > 0)
        'mapAspect': aspect,
    });
    if (mounted) setState(() => _message = 'Map image saved.');
  }

  Future<void> _uploadSatellite() async {
    double aspect = 0;
    final String? url = await _pickAndUpload(
      context,
      festivalId: widget.festival.id,
      folder: 'map',
      onAspect: (double value) => aspect = value,
    );
    if (url == null) return;
    await widget.repository.saveFestival(widget.festival.id, <String, dynamic>{
      'satelliteImageUrl': url,
      if (aspect > 0) 'mapAspect': aspect,
    });
    if (mounted) setState(() => _message = 'Satellite image saved.');
  }

  Future<void> _removeSatellite() async {
    await widget.repository.saveFestival(widget.festival.id, <String, dynamic>{
      'satelliteImageUrl': '',
      'mapAspect': 0,
    });
    if (mounted) setState(() => _message = 'Satellite image removed.');
  }

  Future<void> _removeMap() async {
    await widget.repository.saveFestival(widget.festival.id, <String, dynamic>{
      'mapImageUrl': '',
      if (widget.festival.satelliteImageUrl.isEmpty) 'mapAspect': 0,
    });
    if (mounted) setState(() => _message = 'Back to the placeholder map.');
  }

  Future<void> _saveDirections() async {
    final String url = _directions.text.trim();
    if (url.isNotEmpty && !url.startsWith('https://')) {
      setState(() => _message = 'Directions must be an https:// link.');
      return;
    }
    await widget.repository.saveFestival(widget.festival.id, <String, dynamic>{
      'directionsUrl': url,
    });
    if (mounted) setState(() => _message = 'Directions link saved.');
  }

  Future<void> _tapMap(Offset at) async {
    final String? moving = _movingId;
    if (moving != null) {
      await widget.repository.saveContent(widget.festival.id, 'mapPins', moving,
          <String, dynamic>{'x': at.dx, 'y': at.dy});
      if (mounted) {
        setState(() {
          _movingId = null;
          _message = 'Pin moved.';
        });
      }
      return;
    }
    await _edit(at: at);
  }

  Future<void> _edit({FestivalMapPin? pin, Offset? at}) async {
    final Map<String, dynamic>? result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (BuildContext context) => _PinDialog(pin: pin),
    );
    if (result == null) return;
    if (result['_delete'] == true && pin != null) {
      await widget.repository.deleteContent(
        widget.festival.id,
        'mapPins',
        pin.id,
      );
      if (mounted) setState(() => _message = 'Pin deleted.');
      return;
    }
    await widget.repository.saveContent(
      widget.festival.id,
      'mapPins',
      pin?.id,
      <String, dynamic>{
        ...result,
        if (pin == null) ...<String, dynamic>{
          'x': at?.dx ?? .5,
          'y': at?.dy ?? .5,
          'sortOrder': DateTime.now().millisecondsSinceEpoch ~/ 1000,
        },
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final Festival festival = widget.festival;
    return StreamBuilder<List<FestivalMapPin>>(
      stream: _pins,
      builder: (BuildContext context, AsyncSnapshot<List<FestivalMapPin>> snap) {
        if (snap.hasError) return Center(child: Text('${snap.error}'));
        final List<FestivalMapPin> pins = snap.data ?? const <FestivalMapPin>[];
        FestivalMapPin? moving;
        for (final FestivalMapPin p in pins) {
          if (p.id == _movingId) moving = p;
        }
        return ListView(
          padding: _pagePadding(context),
          children: <Widget>[
            _Section(
              title: 'Site map',
              subtitle:
                  'The map opens on the satellite photo; people can switch the drawn map on over it. Crop both images to the same area and shape so they line up (PNG, JPG or WebP, up to 5 MB). Without a satellite photo the drawn map (or placeholder art) is shown alone. Tap the map to add a pin.',
              children: <Widget>[
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: <Widget>[
                    ElevatedButton.icon(
                      onPressed: _uploadSatellite,
                      icon: const Icon(Icons.satellite_alt_outlined),
                      label: Text(
                        festival.satelliteImageUrl.isEmpty
                            ? 'Upload satellite image'
                            : 'Replace satellite image',
                      ),
                    ),
                    if (festival.satelliteImageUrl.isNotEmpty)
                      TextButton(
                        onPressed: _removeSatellite,
                        child: const Text('Remove satellite'),
                      ),
                    ElevatedButton.icon(
                      onPressed: _uploadMap,
                      icon: const Icon(Icons.upload),
                      label: Text(
                        festival.mapImageUrl.isEmpty
                            ? 'Upload drawn map'
                            : 'Replace drawn map',
                      ),
                    ),
                    if (festival.mapImageUrl.isNotEmpty)
                      TextButton(
                        onPressed: _removeMap,
                        child: const Text('Use placeholder'),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                if (moving != null)
                  Card(
                    color: PlutoColors.orange.withValues(alpha: .18),
                    child: ListTile(
                      leading: const Icon(Icons.open_with),
                      title: Text('Tap the map to move "${moving.title}"'),
                      trailing: TextButton(
                        onPressed: () => setState(() => _movingId = null),
                        child: const Text('Cancel'),
                      ),
                    ),
                  ),
                ClipRRect(
                  borderRadius: BorderRadius.circular(18),
                  child: AspectRatio(
                    aspectRatio: festivalPlaceholderMapAspect,
                    child: Stack(
                      children: <Widget>[
                        Positioned.fill(
                          child: FestivalMapCanvas(
                            festival: festival,
                            pins: pins,
                            selectedId: _movingId,
                            showOverlay: _showOverlay,
                            onPinTap: (FestivalMapPin pin) => _edit(pin: pin),
                            onBackgroundTap: _tapMap,
                          ),
                        ),
                        if (festival.satelliteImageUrl.isNotEmpty)
                          Positioned(
                            left: 10,
                            top: 10,
                            child: FestivalMapLayerToggle(
                              showOverlay: _showOverlay,
                              onChanged: (bool value) =>
                                  setState(() => _showOverlay = value),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                if (_message.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 8),
                  Text(_message),
                ],
              ],
            ),
            _Section(
              title: 'Directions',
              subtitle:
                  'A Google Maps link shown under the map as "Directions to the venue".',
              children: <Widget>[
                TextField(
                  controller: _directions,
                  keyboardType: TextInputType.url,
                  decoration: const InputDecoration(
                    labelText: 'Directions link',
                    hintText: 'https://maps.app.goo.gl/...',
                  ),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton(
                    onPressed: _saveDirections,
                    child: const Text('Save link'),
                  ),
                ),
              ],
            ),
            _Section(
              title: 'You are here (GPS)',
              subtitle:
                  'Lets people see a blue dot for where they are. In Google Maps, long-press the spot that matches the top-left corner of your satellite photo and copy the numbers, then do the same for the bottom-right corner. The photo must be north-up. Leave both empty to turn it off.',
              children: <Widget>[
                _field(
                  _topLeft,
                  'Top-left corner',
                  hint: '35.6012, -82.5543',
                ),
                _field(
                  _bottomRight,
                  'Bottom-right corner',
                  hint: '35.5968, -82.5487',
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton(
                    onPressed: _saveBounds,
                    child: const Text('Save corners'),
                  ),
                ),
              ],
            ),
            _Section(
              title: 'Pins',
              children: <Widget>[
                if (pins.isEmpty)
                  const Text('No pins yet. Tap the map to add one.'),
                if (pins.isNotEmpty)
                  AdminListCard(
                    children: <Widget>[
                      for (final FestivalMapPin pin in pins)
                        AdminRow(
                          leading: AdminThumb(
                            icon: pin.type.icon,
                            color: pin.type.color,
                          ),
                          title: pin.title,
                          pill: pin.isPublished
                              ? null
                              : const AdminPill.published(published: false),
                          details: <String>[pin.type.label],
                          selected: _movingId == pin.id,
                          onTap: () => _edit(pin: pin),
                          trailing: <Widget>[
                            IconButton(
                              tooltip: 'Move on map',
                              icon: const Icon(
                                Icons.open_with,
                                color: PlutoColors.muted,
                              ),
                              onPressed: () =>
                                  setState(() => _movingId = pin.id),
                            ),
                            _DeleteButton(
                              onDelete: () => widget.repository.deleteContent(
                                festival.id,
                                'mapPins',
                                pin.id,
                              ),
                            ),
                          ],
                        ),
                    ],
                  ),
              ],
            ),
          ],
        );
      },
    );
  }
}

class _PinDialog extends StatefulWidget {
  const _PinDialog({this.pin});

  final FestivalMapPin? pin;

  @override
  State<_PinDialog> createState() => _PinDialogState();
}

class _PinDialogState extends State<_PinDialog> {
  late final TextEditingController _title = TextEditingController(
    text: widget.pin?.title,
  );
  late final TextEditingController _description = TextEditingController(
    text: widget.pin?.description,
  );
  late FestivalPinType _type = widget.pin?.type ?? FestivalPinType.stage;
  late bool _published = widget.pin?.isPublished ?? true;

  @override
  void dispose() {
    _title.dispose();
    _description.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _FormDialog(
      title: widget.pin == null ? 'New pin' : 'Edit pin',
      deleteLabel: widget.pin == null ? null : 'Delete pin',
      onSave: () => _title.text.trim().isEmpty
          ? null
          : <String, dynamic>{
              'title': _title.text.trim(),
              'type': _type.name,
              'description': _description.text.trim(),
              'isPublished': _published,
            },
      children: <Widget>[
        DropdownButtonFormField<FestivalPinType>(
          initialValue: _type,
          decoration: const InputDecoration(labelText: 'Type'),
          items: <DropdownMenuItem<FestivalPinType>>[
            for (final FestivalPinType t in FestivalPinType.values)
              DropdownMenuItem<FestivalPinType>(
                value: t,
                child: Row(
                  children: <Widget>[
                    Icon(t.icon, color: t.color, size: 20),
                    const SizedBox(width: 10),
                    Text(t.label),
                  ],
                ),
              ),
          ],
          onChanged: (FestivalPinType? t) =>
              setState(() => _type = t ?? _type),
        ),
        const SizedBox(height: 8),
        _field(
          _title,
          'Name',
          hint: 'For stages, use the stage name so the map shows what’s on',
        ),
        _field(_description, 'Details', lines: 3),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Published'),
          value: _published,
          onChanged: (bool v) => setState(() => _published = v),
        ),
      ],
    );
  }
}
