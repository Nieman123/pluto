import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../theme/pluto_ui.dart';
import 'festival_image_cache.dart';
import 'festival_models.dart';

/// Placeholder art keeps a 4:3 frame until a real site map is uploaded.
const double festivalPlaceholderMapAspect = 4 / 3;

/// Site map with zoom and pan, tappable pins, type filters, a pin list and
/// directions. Used by the hub (read only) and by admin (tap to place).
class FestivalMapView extends StatefulWidget {
  const FestivalMapView({
    super.key,
    required this.festival,
    required this.pins,
    this.describeStage,
  });

  final Festival festival;
  final List<FestivalMapPin> pins;

  /// For stage pins: what is playing there now, if anything.
  final String? Function(FestivalMapPin pin)? describeStage;

  @override
  State<FestivalMapView> createState() => _FestivalMapViewState();
}

class _FestivalMapViewState extends State<FestivalMapView> {
  final FestivalMapController _controller = FestivalMapController();
  final Set<FestivalPinType> _hidden = <FestivalPinType>{};
  String? _selectedId;

  /// Satellite first; the drawn map is an overlay people switch on.
  bool _showOverlay = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  List<FestivalPinType> get _types => <FestivalPinType>{
    for (final FestivalMapPin pin in widget.pins) pin.type,
  }.toList()..sort((a, b) => a.index.compareTo(b.index));

  List<FestivalMapPin> get _visiblePins => widget.pins
      .where((FestivalMapPin p) => !_hidden.contains(p.type))
      .toList(growable: false);

  FestivalMapPin? get _selected {
    for (final FestivalMapPin pin in widget.pins) {
      if (pin.id == _selectedId) return pin;
    }
    return null;
  }

  void _select(FestivalMapPin? pin, {bool focus = false}) {
    if (!kIsWeb && pin != null) HapticFeedback.selectionClick();
    setState(() => _selectedId = pin?.id);
    if (focus && pin != null) _controller.focus(pin);
  }

  void _toggleType(FestivalPinType type) {
    setState(() {
      if (!_hidden.remove(type)) _hidden.add(type);
      if (_selected != null && _hidden.contains(_selected!.type)) {
        _selectedId = null;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final Festival festival = widget.festival;
    final FestivalMapPin? selected = _selected;
    final List<FestivalPinType> types = _types;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (types.length > 1)
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: <Widget>[
                for (final FestivalPinType type in types)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: FilterChip(
                      avatar: Icon(type.icon, size: 18, color: type.color),
                      label: Text(type.label),
                      selected: !_hidden.contains(type),
                      showCheckmark: false,
                      onSelected: (_) => _toggleType(type),
                    ),
                  ),
              ],
            ),
          ),
        const SizedBox(height: 10),
        ClipRRect(
          borderRadius: BorderRadius.circular(24),
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border.all(color: PlutoColors.lilac.withValues(alpha: .2)),
              borderRadius: BorderRadius.circular(24),
            ),
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints constraints) {
                // Tall enough to really read the site: most of the screen
                // on a phone, panning sideways for the rest of the map.
                final double height = math.min(
                  math.max(
                    constraints.maxWidth / festivalPlaceholderMapAspect,
                    constraints.maxWidth * 1.3,
                  ),
                  math.max(320, MediaQuery.sizeOf(context).height * .74),
                );
                return SizedBox(
                  height: height,
                  child: Stack(
                    children: <Widget>[
                      Positioned.fill(
                        child: FestivalMapCanvas(
                          festival: festival,
                          pins: _visiblePins,
                          selectedId: _selectedId,
                          controller: _controller,
                          onPinTap: (FestivalMapPin pin) => _select(
                            pin.id == _selectedId ? null : pin,
                          ),
                          onBackgroundTap: (_) => _select(null),
                          showOverlay: _showOverlay,
                        ),
                      ),
                      Positioned(
                        right: 10,
                        top: 10,
                        child: _ZoomControls(controller: _controller),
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
                );
              },
            ),
          ),
        ),
        AnimatedSize(
          duration: MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
          child: AnimatedSwitcher(
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 220),
            child: selected == null
                ? const SizedBox(width: double.infinity)
                : Padding(
                    key: ValueKey<String>(selected.id),
                    padding: const EdgeInsets.only(top: 12),
                    child: _PinDetails(
                      pin: selected,
                      nowPlaying: selected.type == FestivalPinType.stage
                          ? widget.describeStage?.call(selected)
                          : null,
                      onClose: () => _select(null),
                    ),
                  ),
          ),
        ),
        if (festival.directionsUrl.isNotEmpty) ...<Widget>[
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: () => launchUrl(
              Uri.parse(festival.directionsUrl),
              mode: LaunchMode.externalApplication,
            ),
            icon: const Icon(Icons.directions),
            label: Text(
              festival.locationLabel.isEmpty
                  ? 'Directions to the venue'
                  : 'Directions to ${festival.locationLabel}',
            ),
          ),
        ],
        const SizedBox(height: 18),
        // The same pins as a list: easier with a screen reader, and a quick
        // way to find "where is water" without hunting on the map.
        for (final FestivalPinType type in types)
          if (!_hidden.contains(type)) ...<Widget>[
            Padding(
              padding: const EdgeInsets.only(top: 6, bottom: 4),
              child: Text(
                type.label.toUpperCase(),
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                  color: PlutoColors.muted,
                  letterSpacing: 1.1,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            for (final FestivalMapPin pin in widget.pins.where(
              (FestivalMapPin p) => p.type == type,
            ))
              Card(
                margin: const EdgeInsets.only(bottom: 6),
                color: pin.id == _selectedId
                    ? type.color.withValues(alpha: .16)
                    : null,
                child: ListTile(
                  leading: _PinBadge(type: type, size: 34),
                  title: Text(pin.title),
                  subtitle: pin.description.isEmpty
                      ? null
                      : Text(
                          pin.description,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                  trailing: const Icon(Icons.my_location, size: 20),
                  onTap: () => _select(pin, focus: true),
                ),
              ),
          ],
      ],
    );
  }
}

/// Drives zoom from buttons and from the pin list.
class FestivalMapController extends ChangeNotifier {
  _FestivalMapCanvasState? _canvas;

  void zoomBy(double factor) => _canvas?._zoomBy(factor);
  void reset() => _canvas?._reset();
  void focus(FestivalMapPin pin) => _canvas?._focus(pin);
}

/// The map itself: image (or placeholder art) plus pins, zoomable.
class FestivalMapCanvas extends StatefulWidget {
  const FestivalMapCanvas({
    super.key,
    required this.festival,
    required this.pins,
    this.selectedId,
    this.controller,
    this.onPinTap,
    this.onBackgroundTap,
    this.showOverlay = false,
  });

  final Festival festival;
  final List<FestivalMapPin> pins;
  final String? selectedId;

  /// With a satellite base, also shows the drawn map on top of it.
  final bool showOverlay;
  final FestivalMapController? controller;
  final ValueChanged<FestivalMapPin>? onPinTap;

  /// Tap on the map, as fractions (0 to 1) of its width and height.
  final ValueChanged<Offset>? onBackgroundTap;

  @override
  State<FestivalMapCanvas> createState() => _FestivalMapCanvasState();
}

class _FestivalMapCanvasState extends State<FestivalMapCanvas>
    with SingleTickerProviderStateMixin {
  final TransformationController _transform = TransformationController();
  late final AnimationController _animation = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 420),
  );
  Animation<Matrix4>? _tween;
  double _aspect = festivalPlaceholderMapAspect;
  Size _viewport = Size.zero;
  double _homeAspect = 0;
  bool _placed = false;
  ImageStream? _stream;
  ImageStreamListener? _listener;

  @override
  void initState() {
    super.initState();
    widget.controller?._canvas = this;
    _animation.addListener(() {
      if (_tween != null) _transform.value = _tween!.value;
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _resolveAspect();
  }

  @override
  void didUpdateWidget(FestivalMapCanvas oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?._canvas = null;
      widget.controller?._canvas = this;
    }
    if (_baseUrl(oldWidget.festival) != _baseUrl(widget.festival) ||
        oldWidget.festival.mapAspect != widget.festival.mapAspect) {
      _resolveAspect();
    }
  }

  /// The bottom layer: the satellite photo when there is one, else the
  /// drawn map. Pins are placed as fractions of this layer.
  static String _baseUrl(Festival festival) =>
      festival.satelliteImageUrl.isNotEmpty
      ? festival.satelliteImageUrl
      : festival.mapImageUrl;

  void _resolveAspect() {
    final String url = _baseUrl(widget.festival);
    _stopListening();
    if (url.isEmpty) {
      _aspect = festivalPlaceholderMapAspect;
      return;
    }
    if (widget.festival.mapAspect > 0) {
      _aspect = widget.festival.mapAspect;
      return;
    }
    final ImageStream stream = festivalImage(
      url,
    ).resolve(createLocalImageConfiguration(context));
    _listener = ImageStreamListener((ImageInfo info, bool _) {
      final double ratio;
      try {
        ratio = info.image.width / math.max(1, info.image.height);
      } catch (_) {
        // A web <img> fallback has no readable pixels; keep the default.
        return;
      }
      if (mounted && (ratio - _aspect).abs() > .001) {
        setState(() => _aspect = ratio);
      }
    }, onError: (Object _, StackTrace? _) {});
    _stream = stream..addListener(_listener!);
  }

  void _stopListening() {
    if (_stream != null && _listener != null) {
      _stream!.removeListener(_listener!);
    }
    _stream = null;
    _listener = null;
  }

  @override
  void dispose() {
    _stopListening();
    if (widget.controller?._canvas == this) widget.controller?._canvas = null;
    _animation.dispose();
    _transform.dispose();
    super.dispose();
  }

  void _animateTo(Matrix4 target) {
    if (MediaQuery.disableAnimationsOf(context)) {
      _transform.value = target;
      return;
    }
    _tween = Matrix4Tween(begin: _transform.value, end: target).animate(
      CurvedAnimation(parent: _animation, curve: Curves.easeInOutCubic),
    );
    _animation.forward(from: 0);
  }

  double get _scale => _transform.value.getMaxScaleOnAxis();

  void _zoomBy(double factor) {
    final double scale = (_scale * factor).clamp(_minScale, 5.0);
    final Offset center = _viewport.center(Offset.zero);
    // Keep the point under the middle of the view where it is.
    final Offset scene = _transform.toScene(center);
    _animateTo(_clamp(scale, center - scene * scale));
  }

  void _focus(FestivalMapPin pin) {
    final Size map = _mapSize(_viewport);
    final double scale = math.max(_scale, 2.4);
    final Offset point = Offset(pin.x * map.width, pin.y * map.height);
    _animateTo(
      _clamp(scale, _viewport.center(Offset.zero) - point * scale),
    );
  }

  /// The opening view: the map fills the frame, centered.
  Matrix4 get _home {
    final Size map = _mapSize(_viewport);
    return Matrix4.identity()..translateByDouble(
      (_viewport.width - map.width) / 2,
      (_viewport.height - map.height) / 2,
      0,
      1,
    );
  }

  void _reset() => _animateTo(_home);

  /// Pinching out can go as far as showing the whole map.
  double get _minScale {
    final Size map = _mapSize(_viewport);
    if (map.isEmpty) return 1;
    return math.min(
      1,
      math.min(_viewport.width / map.width, _viewport.height / map.height),
    );
  }

  /// Room around the map so the whole of it can sit centered when zoomed
  /// all the way out.
  EdgeInsets get _margin {
    final Size map = _mapSize(_viewport);
    final double fit = _minScale;
    return EdgeInsets.symmetric(
      horizontal: math.max(0, (_viewport.width / fit - map.width) / 2),
      vertical: math.max(0, (_viewport.height / fit - map.height) / 2),
    );
  }

  /// Keeps the view inside the map plus its margin, like InteractiveViewer.
  Matrix4 _clamp(double scale, Offset translation) {
    final Size map = _mapSize(_viewport);
    final EdgeInsets margin = _margin;
    double axis(double t, double view, double content, double m) {
      final double low = view - (content + m) * scale;
      final double high = m * scale;
      if (low > high) return (view - content * scale) / 2;
      return t.clamp(low, high);
    }

    return Matrix4.identity()
      ..translateByDouble(
        axis(translation.dx, _viewport.width, map.width, margin.horizontal / 2),
        axis(translation.dy, _viewport.height, map.height, margin.vertical / 2),
        0,
        1,
      )
      ..scaleByDouble(scale, scale, 1, 1);
  }

  /// The map covers the frame (no empty bands); the rest is a pan away.
  Size _mapSize(Size viewport) {
    if (viewport.isEmpty) return Size.zero;
    if (viewport.width / viewport.height > _aspect) {
      return Size(viewport.width, viewport.width / _aspect);
    }
    return Size(viewport.height * _aspect, viewport.height);
  }

  Widget _drawnMap() {
    final String url = widget.festival.mapImageUrl;
    if (url.isEmpty) {
      return const CustomPaint(painter: FestivalPlaceholderMapPainter());
    }
    return Image(
      image: festivalImage(url),
      fit: BoxFit.fill,
      errorBuilder: (_, _, _) =>
          const CustomPaint(painter: FestivalPlaceholderMapPainter()),
    );
  }

  Widget _layers(bool reduceMotion) {
    final String satellite = widget.festival.satelliteImageUrl;
    if (satellite.isEmpty) return _drawnMap();
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        Image(
          image: festivalImage(satellite),
          fit: BoxFit.fill,
          frameBuilder: (_, Widget child, int? frame, bool loadedSync) =>
              AnimatedOpacity(
                opacity: loadedSync || frame != null ? 1 : 0,
                duration: reduceMotion
                    ? Duration.zero
                    : const Duration(milliseconds: 300),
                child: child,
              ),
          errorBuilder: (_, _, _) =>
              const ColoredBox(color: Color(0xFF1D2A1F)),
        ),
        // The drawn map fades over the photo; it never takes taps.
        IgnorePointer(
          child: AnimatedOpacity(
            opacity: widget.showOverlay ? .92 : 0,
            duration: reduceMotion
                ? Duration.zero
                : const Duration(milliseconds: 320),
            curve: Curves.easeOutCubic,
            child: widget.festival.mapImageUrl.isEmpty && !widget.showOverlay
                ? const SizedBox.shrink()
                : _drawnMap(),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final bool reduceMotion = MediaQuery.disableAnimationsOf(context);
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final Size viewport = constraints.biggest;
        final Size previous = _viewport;
        _viewport = viewport;
        final Size map = _mapSize(_viewport);
        final double aspectKey = _aspect;
        if (previous != viewport || _homeAspect != aspectKey) {
          _homeAspect = aspectKey;
          // Center the map once the frame's size is known.
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            _transform.value = _home;
            if (!_placed) setState(() => _placed = true);
          });
        }
        const Offset origin = Offset.zero;
        return Semantics(
          label: 'Site map with ${widget.pins.length} places. '
              'The list below the map has the same places.',
          child: ColoredBox(
            color: const Color(0xFF151A16),
            child: AnimatedOpacity(
            opacity: _placed ? 1 : 0,
            duration: reduceMotion
                ? Duration.zero
                : const Duration(milliseconds: 260),
            child: InteractiveViewer(
            transformationController: _transform,
            constrained: false,
            minScale: _minScale,
            maxScale: 5,
            boundaryMargin: _margin,
            child: SizedBox.fromSize(
              size: map,
              child: Stack(
                clipBehavior: Clip.none,
                children: <Widget>[
                  Positioned(
                    left: origin.dx,
                    top: origin.dy,
                    width: map.width,
                    height: map.height,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTapUp: widget.onBackgroundTap == null
                          ? null
                          : (TapUpDetails d) => widget.onBackgroundTap!(
                              Offset(
                                (d.localPosition.dx / map.width).clamp(0, 1),
                                (d.localPosition.dy / map.height).clamp(0, 1),
                              ),
                            ),
                      child: _layers(reduceMotion),
                    ),
                  ),
                  // Pins counter-scale so they stay finger-sized while zoomed.
                  ValueListenableBuilder<Matrix4>(
                    valueListenable: _transform,
                    builder: (BuildContext context, Matrix4 value, _) {
                      final double inverse =
                          1 / value.getMaxScaleOnAxis().clamp(1.0, 5.0);
                      final List<FestivalMapPin> ordered =
                          List<FestivalMapPin>.of(widget.pins)..sort(
                            (a, b) => (a.id == widget.selectedId ? 1 : 0)
                                .compareTo(b.id == widget.selectedId ? 1 : 0),
                          );
                      return Stack(
                        clipBehavior: Clip.none,
                        children: <Widget>[
                          for (int i = 0; i < ordered.length; i++)
                            Positioned(
                              left: origin.dx + ordered[i].x * map.width - 24,
                              top: origin.dy + ordered[i].y * map.height - 48,
                              width: 48,
                              height: 48,
                              child: Transform.scale(
                                scale: inverse,
                                alignment: Alignment.bottomCenter,
                                child: _MapPinMarker(
                                  key: ValueKey<String>(ordered[i].id),
                                  pin: ordered[i],
                                  selected: ordered[i].id == widget.selectedId,
                                  delay: reduceMotion
                                      ? Duration.zero
                                      : Duration(milliseconds: 40 * i),
                                  onTap: widget.onPinTap == null
                                      ? null
                                      : () => widget.onPinTap!(ordered[i]),
                                ),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
          ),
          ),
        );
      },
    );
  }
}

/// A teardrop marker that drops in once, then grows when selected.
class _MapPinMarker extends StatefulWidget {
  const _MapPinMarker({
    super.key,
    required this.pin,
    required this.selected,
    required this.delay,
    this.onTap,
  });

  final FestivalMapPin pin;
  final bool selected;
  final Duration delay;
  final VoidCallback? onTap;

  @override
  State<_MapPinMarker> createState() => _MapPinMarkerState();
}

class _MapPinMarkerState extends State<_MapPinMarker>
    with SingleTickerProviderStateMixin {
  late final AnimationController _drop = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 520),
  );

  @override
  void initState() {
    super.initState();
    if (widget.delay == Duration.zero) {
      _drop.value = 1;
    } else {
      Future<void>.delayed(widget.delay, () {
        if (mounted) _drop.forward();
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) _drop.value = 1;
  }

  @override
  void dispose() {
    _drop.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final FestivalPinType type = widget.pin.type;
    final bool reduceMotion = MediaQuery.disableAnimationsOf(context);
    return Semantics(
      button: true,
      selected: widget.selected,
      label: '${widget.pin.title}, ${type.label}',
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        child: AnimatedBuilder(
          animation: _drop,
          builder: (BuildContext context, Widget? child) {
            final double t = Curves.easeOutBack.transform(_drop.value);
            return Opacity(
              opacity: _drop.value.clamp(0.0, 1.0),
              child: Transform.translate(
                offset: Offset(0, -18 * (1 - t)),
                child: child,
              ),
            );
          },
          child: AnimatedScale(
            scale: widget.selected ? 1.28 : 1,
            alignment: Alignment.bottomCenter,
            duration: reduceMotion
                ? Duration.zero
                : const Duration(milliseconds: 260),
            curve: Curves.easeOutBack,
            child: CustomPaint(
              painter: _PinShapePainter(
                color: type.color,
                selected: widget.selected,
              ),
              child: Align(
                alignment: const Alignment(0, -.42),
                child: Icon(type.icon, size: 18, color: const Color(0xFF1A1322)),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _PinShapePainter extends CustomPainter {
  const _PinShapePainter({required this.color, required this.selected});

  final Color color;
  final bool selected;

  @override
  void paint(Canvas canvas, Size size) {
    final double r = size.width * .36;
    final Offset c = Offset(size.width / 2, r + 3);
    final Path drop = Path()
      ..addOval(Rect.fromCircle(center: c, radius: r))
      ..moveTo(c.dx - r * .62, c.dy + r * .7)
      ..quadraticBezierTo(c.dx, size.height + 2, c.dx + r * .62, c.dy + r * .7)
      ..close();
    canvas.drawShadow(drop, Colors.black, 3, false);
    canvas.drawPath(drop, Paint()..color = color);
    canvas.drawPath(
      drop,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = selected ? 3 : 2
        ..color = selected ? Colors.white : const Color(0xFF1A1322),
    );
  }

  @override
  bool shouldRepaint(_PinShapePainter old) =>
      old.color != color || old.selected != selected;
}

class _PinBadge extends StatelessWidget {
  const _PinBadge({required this.type, this.size = 30});

  final FestivalPinType type;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: type.color.withValues(alpha: .2),
      shape: BoxShape.circle,
      border: Border.all(color: type.color.withValues(alpha: .6)),
    ),
    child: Icon(type.icon, size: size * .55, color: type.color),
  );
}

class _PinDetails extends StatelessWidget {
  const _PinDetails({
    required this.pin,
    required this.nowPlaying,
    required this.onClose,
  });

  final FestivalMapPin pin;
  final String? nowPlaying;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final TextTheme text = Theme.of(context).textTheme;
    return PlutoSurface(
      padding: const EdgeInsets.fromLTRB(18, 14, 8, 16),
      borderColor: pin.type.color.withValues(alpha: .45),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _PinBadge(type: pin.type, size: 40),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  pin.type.label.toUpperCase(),
                  style: text.labelSmall?.copyWith(
                    color: pin.type.color,
                    letterSpacing: 1.1,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  pin.title,
                  style: text.titleMedium?.copyWith(fontWeight: FontWeight.w800),
                ),
                if (nowPlaying != null) ...<Widget>[
                  const SizedBox(height: 6),
                  Text(
                    nowPlaying!,
                    style: text.bodyMedium?.copyWith(color: PlutoColors.mint),
                  ),
                ],
                if (pin.description.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 6),
                  Text(pin.description, style: text.bodyMedium),
                ],
              ],
            ),
          ),
          IconButton(
            tooltip: 'Close',
            onPressed: onClose,
            icon: const Icon(Icons.close),
          ),
        ],
      ),
    );
  }
}

class _ZoomControls extends StatelessWidget {
  const _ZoomControls({required this.controller});

  final FestivalMapController controller;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: const Color(0xFF21192C).withValues(alpha: .86),
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: PlutoColors.lilac.withValues(alpha: .25)),
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        IconButton(
          tooltip: 'Zoom in',
          onPressed: () => controller.zoomBy(1.6),
          icon: const Icon(Icons.add),
        ),
        IconButton(
          tooltip: 'Zoom out',
          onPressed: () => controller.zoomBy(1 / 1.6),
          icon: const Icon(Icons.remove),
        ),
        IconButton(
          tooltip: 'Show whole map',
          onPressed: controller.reset,
          icon: const Icon(Icons.fit_screen),
        ),
      ],
    ),
  );
}

/// Hand-drawn style stand-in for the real site map: a clearing in the woods
/// with a creek, paths and tree canopy. Painted once, no assets needed.
class FestivalPlaceholderMapPainter extends CustomPainter {
  const FestivalPlaceholderMapPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width, h = size.height;
    final Rect rect = Offset.zero & size;
    canvas.drawRect(
      rect,
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[Color(0xFF1C2A22), Color(0xFF14201A)],
        ).createShader(rect),
    );
    // Open meadow in the middle, where the stages and camps go.
    canvas.drawOval(
      Rect.fromCenter(
        center: Offset(w * .48, h * .55),
        width: w * .78,
        height: h * .7,
      ),
      Paint()
        ..shader = RadialGradient(
          colors: <Color>[
            const Color(0xFF3B4A2E).withValues(alpha: .95),
            const Color(0xFF263524).withValues(alpha: 0),
          ],
        ).createShader(
          Rect.fromCenter(
            center: Offset(w * .48, h * .55),
            width: w * .78,
            height: h * .7,
          ),
        ),
    );
    // Creek along the top right.
    final Path creek = Path()
      ..moveTo(w * .55, -10)
      ..cubicTo(w * .62, h * .12, w * .9, h * .1, w * .86, h * .34)
      ..cubicTo(w * .83, h * .5, w * .98, h * .55, w + 10, h * .6);
    canvas.drawPath(
      creek,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeCap = StrokeCap.round
        ..strokeWidth = w * .03
        ..color = const Color(0xFF4F87A8).withValues(alpha: .8),
    );
    canvas.drawPath(
      creek,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = w * .006
        ..color = const Color(0xFFBFE6FF).withValues(alpha: .45),
    );
    // Dirt paths from the entrance to each area.
    final Paint path = Paint()
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = w * .014
      ..color = const Color(0xFFB79A72).withValues(alpha: .55);
    final Offset gate = Offset(w * .5, h * .97);
    for (final Offset end in <Offset>[
      Offset(w * .5, h * .4),
      Offset(w * .78, h * .62),
      Offset(w * .2, h * .42),
      Offset(w * .25, h * .88),
    ]) {
      canvas.drawPath(
        Path()
          ..moveTo(gate.dx, gate.dy)
          ..quadraticBezierTo(
            (gate.dx + end.dx) / 2 + w * .05,
            (gate.dy + end.dy) / 2,
            end.dx,
            end.dy,
          ),
        path,
      );
    }
    // Tree canopy around the edges, from a fixed seed so it never shifts.
    final math.Random random = math.Random(2027);
    final Paint canopy = Paint();
    final Paint rim = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1
      ..color = PlutoColors.lilac.withValues(alpha: .18);
    for (int i = 0; i < 150; i++) {
      final Offset p = Offset(random.nextDouble() * w, random.nextDouble() * h);
      final double dx = (p.dx - w * .48) / (w * .4);
      final double dy = (p.dy - h * .55) / (h * .36);
      if (dx * dx + dy * dy < 1) continue; // Keep the meadow clear.
      final double r = w * (.018 + random.nextDouble() * .028);
      canopy.color = Color.lerp(
        const Color(0xFF203A2A),
        const Color(0xFF2F5A3A),
        random.nextDouble(),
      )!;
      canvas.drawCircle(p, r, canopy);
      canvas.drawCircle(p, r, rim);
    }
    // Label so nobody mistakes it for the real layout.
    final TextPainter label = TextPainter(
      text: TextSpan(
        text: 'Placeholder map · final layout coming soon',
        style: TextStyle(
          color: PlutoColors.ink.withValues(alpha: .7),
          fontSize: math.max(10, w * .022),
          fontWeight: FontWeight.w600,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: w * .9);
    label.paint(canvas, Offset(w * .03, h * .03));
  }

  @override
  bool shouldRepaint(FestivalPlaceholderMapPainter oldDelegate) => false;
}

/// Satellite / festival map switch shown on the map's corner.
class FestivalMapLayerToggle extends StatelessWidget {
  const FestivalMapLayerToggle({
    super.key,
    required this.showOverlay,
    required this.onChanged,
  });

  final bool showOverlay;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: PlutoColors.background.withValues(alpha: .78),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: PlutoColors.lilac.withValues(alpha: .22)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            _LayerOption(
              icon: Icons.satellite_alt_outlined,
              label: 'Satellite',
              selected: !showOverlay,
              onTap: () => onChanged(false),
            ),
            _LayerOption(
              icon: Icons.map_outlined,
              label: 'Fest map',
              selected: showOverlay,
              onTap: () => onChanged(true),
            ),
          ],
        ),
      ),
    );
  }
}

class _LayerOption extends StatelessWidget {
  const _LayerOption({
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final Duration duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 220);
    return Semantics(
      button: true,
      selected: selected,
      child: GestureDetector(
        onTap: onTap,
        behavior: HitTestBehavior.opaque,
        child: AnimatedContainer(
          duration: duration,
          curve: Curves.easeOutCubic,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: selected
                ? PlutoColors.lilac.withValues(alpha: .28)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                icon,
                size: 16,
                color: selected ? Colors.white : PlutoColors.muted,
              ),
              const SizedBox(width: 6),
              AnimatedDefaultTextStyle(
                duration: duration,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  color: selected ? Colors.white : PlutoColors.muted,
                ),
                child: Text(label),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
