import 'package:flutter/material.dart';

import '../theme/pluto_ui.dart';
import 'festival_image_cache.dart';
import 'festival_models.dart';

/// Food, drinks and merch on site, filterable by category and diet.
class FestivalVendorList extends StatefulWidget {
  const FestivalVendorList({
    super.key,
    required this.vendors,
    required this.accent,
    this.showDrafts = false,
    this.onShowOnMap,
  });

  final List<FestivalVendor> vendors;
  final Color accent;
  final bool showDrafts;

  /// Null hides "Show on map" (no map, or the viewer can't open it).
  final ValueChanged<FestivalVendor>? onShowOnMap;

  @override
  State<FestivalVendorList> createState() => _FestivalVendorListState();
}

class _FestivalVendorListState extends State<FestivalVendorList> {
  FestivalVendorCategory? _category;
  final Set<String> _diets = <String>{};
  String? _openId;

  @override
  Widget build(BuildContext context) {
    final List<FestivalVendorCategory> categories = <FestivalVendorCategory>{
      for (final FestivalVendor v in widget.vendors) v.category,
    }.toList()..sort((a, b) => a.index.compareTo(b.index));
    final List<String> diets = <String>[
      for (final String tag in festivalDietaryTags)
        if (widget.vendors.any((FestivalVendor v) => v.dietary.contains(tag)))
          tag,
    ];
    final FestivalVendorCategory? category = categories.contains(_category)
        ? _category
        : null;
    final List<FestivalVendor> visible = widget.vendors
        .where(
          (FestivalVendor v) =>
              (category == null || v.category == category) &&
              _diets.every(v.dietary.contains),
        )
        .toList(growable: false);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (categories.length > 1 || diets.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: <Widget>[
                  if (categories.length > 1) ...<Widget>[
                    _chip(
                      label: 'All',
                      selected: category == null,
                      onTap: () => setState(() => _category = null),
                    ),
                    for (final FestivalVendorCategory c in categories)
                      _chip(
                        label: c.label,
                        icon: c.icon,
                        selected: category == c,
                        onTap: () => setState(
                          () => _category = category == c ? null : c,
                        ),
                      ),
                  ],
                  for (final String tag in diets)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: FilterChip(
                        label: Text(tag),
                        selected: _diets.contains(tag),
                        selectedColor: widget.accent.withValues(alpha: .28),
                        onSelected: (bool on) => setState(() {
                          if (on) {
                            _diets.add(tag);
                          } else {
                            _diets.remove(tag);
                          }
                        }),
                      ),
                    ),
                ],
              ),
            ),
          ),
        if (visible.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 24),
            child: Text(
              'No vendors match these filters.',
              textAlign: TextAlign.center,
              style: TextStyle(color: PlutoColors.muted),
            ),
          ),
        for (final FestivalVendor vendor in visible)
          Padding(
            key: ValueKey<String>(vendor.id),
            padding: const EdgeInsets.only(bottom: 12),
            child: _VendorCard(
              vendor: vendor,
              accent: widget.accent,
              open: _openId == vendor.id,
              isDraft: widget.showDrafts && !vendor.isPublished,
              onToggle: () => setState(
                () => _openId = _openId == vendor.id ? null : vendor.id,
              ),
              onShowOnMap: vendor.mapPinId.isEmpty || widget.onShowOnMap == null
                  ? null
                  : () => widget.onShowOnMap!(vendor),
            ),
          ),
      ],
    );
  }

  Widget _chip({
    required String label,
    required bool selected,
    required VoidCallback onTap,
    IconData? icon,
  }) => Padding(
    padding: const EdgeInsets.only(right: 8),
    child: ChoiceChip(
      avatar: icon == null ? null : Icon(icon, size: 18),
      label: Text(label),
      selected: selected,
      selectedColor: widget.accent.withValues(alpha: .28),
      onSelected: (_) => onTap(),
    ),
  );
}

class _VendorCard extends StatelessWidget {
  const _VendorCard({
    required this.vendor,
    required this.accent,
    required this.open,
    required this.isDraft,
    required this.onToggle,
    this.onShowOnMap,
  });

  final FestivalVendor vendor;
  final Color accent;
  final bool open;
  final bool isDraft;
  final VoidCallback onToggle;
  final VoidCallback? onShowOnMap;

  @override
  Widget build(BuildContext context) {
    final bool reduceMotion = MediaQuery.disableAnimationsOf(context);
    final List<String> menu = vendor.menuLines;
    final bool expandable = menu.isNotEmpty || vendor.description.length > 90;
    return PlutoSurface(
      padding: EdgeInsets.zero,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(22),
          onTap: expandable ? onToggle : null,
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    _VendorThumb(vendor: vendor, accent: accent),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            vendor.name,
                            style: const TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            <String>[
                              vendor.category.label,
                              if (vendor.hours.isNotEmpty) vendor.hours,
                            ].join(' · '),
                            style: const TextStyle(
                              color: PlutoColors.muted,
                              fontSize: 13,
                            ),
                          ),
                          if (vendor.dietary.isNotEmpty || isDraft) ...<Widget>[
                            const SizedBox(height: 6),
                            Wrap(
                              spacing: 6,
                              runSpacing: 6,
                              children: <Widget>[
                                if (isDraft)
                                  const _Tag(
                                    label: 'Draft',
                                    color: PlutoColors.orange,
                                  ),
                                for (final String tag in vendor.dietary)
                                  _Tag(label: tag, color: accent),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                    if (expandable)
                      AnimatedRotation(
                        turns: open ? .5 : 0,
                        duration: reduceMotion
                            ? Duration.zero
                            : const Duration(milliseconds: 200),
                        child: const Icon(
                          Icons.expand_more,
                          color: PlutoColors.muted,
                        ),
                      ),
                  ],
                ),
                if (vendor.description.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 10),
                  Text(
                    vendor.description,
                    maxLines: open ? null : 2,
                    overflow: open ? null : TextOverflow.ellipsis,
                    style: const TextStyle(height: 1.4),
                  ),
                ],
                AnimatedSize(
                  duration: reduceMotion
                      ? Duration.zero
                      : const Duration(milliseconds: 220),
                  curve: Curves.easeOutCubic,
                  alignment: Alignment.topCenter,
                  child: !open || menu.isEmpty
                      ? const SizedBox(width: double.infinity)
                      : Padding(
                          padding: const EdgeInsets.only(top: 12),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: <Widget>[
                              Text(
                                'Menu',
                                style: TextStyle(
                                  color: accent,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                              const SizedBox(height: 6),
                              for (final String line in menu)
                                Padding(
                                  padding: const EdgeInsets.only(bottom: 4),
                                  child: _MenuLine(line: line),
                                ),
                            ],
                          ),
                        ),
                ),
                if (onShowOnMap != null) ...<Widget>[
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: onShowOnMap,
                      icon: const Icon(Icons.place_outlined, size: 20),
                      label: const Text('Show on map'),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// "Burrito — $12" shows the price on the right.
class _MenuLine extends StatelessWidget {
  const _MenuLine({required this.line});

  final String line;

  @override
  Widget build(BuildContext context) {
    final RegExpMatch? match = RegExp(
      r'^(.*?)\s*(?:[-–—:]|\.{2,})\s*(\$\s?\d+(?:\.\d{2})?)$',
    ).firstMatch(line);
    if (match == null) return Text(line, style: const TextStyle(height: 1.3));
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Expanded(
          child: Text(match.group(1)!, style: const TextStyle(height: 1.3)),
        ),
        const SizedBox(width: 12),
        Text(
          match.group(2)!.replaceAll(' ', ''),
          style: const TextStyle(
            fontWeight: FontWeight.w700,
            fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }
}

class _VendorThumb extends StatelessWidget {
  const _VendorThumb({required this.vendor, required this.accent});

  final FestivalVendor vendor;
  final Color accent;

  @override
  Widget build(BuildContext context) {
    final Widget icon = ColoredBox(
      color: accent.withValues(alpha: .18),
      child: Center(child: Icon(vendor.category.icon, color: accent)),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: SizedBox.square(
        dimension: 56,
        child: vendor.imageUrl.isEmpty
            ? icon
            : Image(
                image: festivalImage(vendor.imageUrl),
                fit: BoxFit.cover,
                errorBuilder: (_, _, _) => icon,
              ),
      ),
    );
  }
}

class _Tag extends StatelessWidget {
  const _Tag({required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: color.withValues(alpha: .16),
      borderRadius: BorderRadius.circular(999),
      border: Border.all(color: color.withValues(alpha: .4)),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      child: Text(
        label,
        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
      ),
    ),
  );
}
