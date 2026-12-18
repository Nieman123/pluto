import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../theme/pluto_ui.dart';
import 'festival_image_cache.dart';
import 'festival_location.dart';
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
    this.initialPinId,
    this.locator = const FestivalLocator(),
  });

  /// GPS access; swapped out in tests.
  final FestivalLocator locator;

  final Festival festival;
  final List<FestivalMapPin> pins;

  /// Selects and zooms to this pin when the map opens.
  final String? initialPinId;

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

  StreamSubscription<FestivalFix>? _location;
  FestivalUserDot? _dot;
  bool _locating = false;
  bool _centeredOnFix = false;
  String _locationNote = '';

  @override
  void initState() {
    super.initState();
    final String? id = widget.initialPinId;
    if (id == null || id.isEmpty) return;
    final FestivalMapPin? pin = widget.pins
        .where((FestivalMapPin p) => p.id == id)
        .firstOrNull;
    if (pin == null) return;
    _selectedId = pin.id;
    // The canvas centers itself on its first frame; zoom in after that.
    Future<void>.delayed(const Duration(milliseconds: 280), () {
      if (mounted) _controller.focus(pin);
    });
  }

  @override
  void dispose() {
    _location?.cancel();
    _controller.dispose();
    super.dispose();
  }

  bool get _canLocate => widget.festival.mapBounds != null;

  Future<void> _locate() async {
    final FestivalUserDot? dot = _dot;
    if (_location != null) {
      if (dot != null) _controller.focusAt(dot.x, dot.y);
      return;
    }
    setState(() {
      _locating = true;
      _locationNote = '';
    });
    final FestivalLocationProblem? problem = await widget.locator.prepare();
    if (!mounted) return;
    if (problem != null) {
      setState(() {
        _locating = false;
        _locationNote = switch (problem) {
          FestivalLocationProblem.servicesOff =>
            'Turn on location services to see where you are.',
          FestivalLocationProblem.denied =>
            'Allow location access to see where you are on the map.',
          FestivalLocationProblem.deniedForever =>
            'Location is off for Pluto. You can turn it on in Settings.',
          FestivalLocationProblem.failed => 'Couldn’t get your location.',
        };
      });
      return;
    }
    _location = widget.locator.watch().listen(
      _onFix,
      onError: (Object _) {
        if (!mounted) return;
        setState(() {
          _locating = false;
          _locationNote = 'Couldn’t get your location.';
        });
      },
    );
  }

  void _onFix(FestivalFix fix) {
    final FestivalMapBounds? bounds = widget.festival.mapBounds;
    if (!mounted || bounds == null) return;
    final ({double x, double y}) at = bounds.project(
      fix.latitude,
      fix.longitude,
    );
    const double slack = .03;
    final bool onMap =
        at.x >= -slack &&
        at.x <= 1 + slack &&
        at.y >= -slack &&
        at.y <= 1 + slack;
    setState(() {
      _locating = false;
      if (!onMap) {
        _dot = null;
        _locationNote =
            'You’re not on the site yet. The dot shows up once '
            'you’re here.';
        return;
      }
      _locationNote = '';
      _dot = FestivalUserDot(
        x: at.x.clamp(0, 1),
        y: at.y.clamp(0, 1),
        accuracy: (fix.accuracy / bounds.widthMeters).clamp(0, .25),
      );
    });
    if (onMap && !_centeredOnFix) {
      _centeredOnFix = true;
      _controller.focusAt(at.x.clamp(0, 1), at.y.clamp(0, 1));
    }
  }

  List<FestivalPinType> get _types =>
      <FestivalPinType>{for (final FestivalMapPin pin in widget.pins) pin.type}
          .toList()
        ..sort((a, b) => a.index.compareTo(b.index));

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
              border: Border.all(
                color: PlutoColors.lilac.withValues(alpha: .2),
              ),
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
                  math.max(320, MediaQuery.sizeOf(context).height * .64),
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
                          onPinTap: (FestivalMapPin pin) =>
                              _select(pin.id == _selectedId ? null : pin),
                          onBackgroundTap: (_) => _select(null),
                          showOverlay: _showOverlay,
                          userDot: _dot,
                        ),
                      ),
                      if (_canLocate)
                        Positioned(
                          right: 10,
                          bottom: 10,
                          child: _LocateButton(
                            active: _dot != null,
                            busy: _locating,
                            onPressed: _locate,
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
        if (_locationNote.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Row(
              children: <Widget>[
                const Icon(
                  Icons.location_off_outlined,
                  size: 18,
                  color: PlutoColors.muted,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _locationNote,
                    style: const TextStyle(color: PlutoColors.muted),
                  ),
                ),
                if (!kIsWeb &&
                    _locationNote.startsWith('Location is off for Pluto'))
                  TextButton(
                    onPressed: widget.locator.openSettings,
                    child: const Text('Settings'),
                  ),
              ],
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
        if (festival.directionsUrl.isNotEmpty) ...<Widget>[
          const SizedBox(height: 16),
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
  void focusAt(double x, double y) => _canvas?._focusAt(x, y, zoom: 2);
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
    this.userDot,
  });

  final Festival festival;
  final List<FestivalMapPin> pins;
  final String? selectedId;

  /// The viewer's GPS position on the map, when they shared it.
  final FestivalUserDot? userDot;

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
    final ImageStream stream = festivalImage(url)
        .resolve(createLocalImageConfiguration(context));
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

  void _animateTo(
    Matrix4 target, {
    Curve curve = Curves.easeInOutCubic,
    Duration duration = const Duration(milliseconds: 420),
  }) {
    if (MediaQuery.disableAnimationsOf(context)) {
      _transform.value = target;
      return;
    }
    _animation.duration = duration;
    _tween = Matrix4Tween(
      begin: _transform.value,
      end: target,
    ).animate(CurvedAnimation(parent: _animation, curve: curve));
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

  void _focus(FestivalMapPin pin) => _focusAt(pin.x, pin.y);

  void _focusAt(double x, double y, {double zoom = 2.4}) {
    final Size map = _mapSize(_viewport);
    final double scale = math.max(_scale, zoom);
    final Offset point = Offset(x * map.width, y * map.height);
    _animateTo(_clamp(scale, _viewport.center(Offset.zero) - point * scale));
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
          errorBuilder: (_, _, _) => const ColoredBox(color: Color(0xFF1D2A1F)),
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

  // ---- Gestures: drag to pan, pinch to zoom, double tap to zoom in. ----

  Matrix4 _gestureStart = Matrix4.identity();
  Offset _gestureFocal = Offset.zero;
  Offset _doubleTapAt = Offset.zero;

  void _onScaleStart(ScaleStartDetails details) {
    _animation.stop();
    _gestureStart = _transform.value.clone();
    _gestureFocal = details.localFocalPoint;
  }

  void _onScaleUpdate(ScaleUpdateDetails details) {
    final double startScale = _gestureStart.getMaxScaleOnAxis();
    final double scale = (startScale * details.scale).clamp(_minScale, 5.0);
    // The map point that was under the fingers stays under them.
    final Offset scene = MatrixUtils.transformPoint(
      Matrix4.inverted(_gestureStart),
      _gestureFocal,
    );
    _transform.value = _clamp(scale, details.localFocalPoint - scene * scale);
  }

  void _onScaleEnd(ScaleEndDetails details) {
    final Offset velocity = details.velocity.pixelsPerSecond;
    if (details.pointerCount > 0 || velocity.distance < 200) return;
    // A short glide after a flick.
    final Matrix4 m = _transform.value;
    final Offset now = Offset(m.storage[12], m.storage[13]);
    _animateTo(
      _clamp(_scale, now + velocity * .18),
      curve: Curves.decelerate,
      duration: const Duration(milliseconds: 520),
    );
  }

  void _onDoubleTap() {
    final Offset point = _doubleTapAt;
    if (_scale >= 2.2) {
      _reset();
      return;
    }
    final double scale = math.min(5, _scale * 2.2);
    // Zoom toward the tapped spot, keeping it under the finger.
    final Offset onScreen = MatrixUtils.transformPoint(_transform.value, point);
    _animateTo(_clamp(scale, onScreen - point * scale));
  }

  /// Ctrl or Cmd + scroll wheel (and trackpad pinch on the web) zooms.
  /// A plain wheel scrolls the page as usual.
  void _onPointerSignal(PointerSignalEvent event) {
    double factor = 1;
    if (event is PointerScaleEvent) {
      factor = event.scale;
    } else if (event is PointerScrollEvent &&
        (HardwareKeyboard.instance.isControlPressed ||
            HardwareKeyboard.instance.isMetaPressed)) {
      factor = math.exp(-event.scrollDelta.dy / 240);
    }
    if (factor == 1) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (_) {
      _animation.stop();
      final double scale = (_scale * factor).clamp(_minScale, 5.0);
      final Offset scene = _transform.toScene(event.localPosition);
      _transform.value = _clamp(scale, event.localPosition - scene * scale);
    });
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
        final Widget content = SizedBox.fromSize(
          size: map,
          child: Stack(
            clipBehavior: Clip.none,
            children: <Widget>[
              Positioned.fill(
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
                  onDoubleTapDown: (TapDownDetails d) =>
                      _doubleTapAt = d.localPosition,
                  onDoubleTap: _onDoubleTap,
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
                        (a, b) => (a.id == widget.selectedId ? 1 : 0).compareTo(
                          b.id == widget.selectedId ? 1 : 0,
                        ),
                      );
                  final FestivalUserDot? dot = widget.userDot;
                  return Stack(
                    clipBehavior: Clip.none,
                    children: <Widget>[
                      if (dot != null) ...<Widget>[
                        // Accuracy halo: real-world size, so it scales.
                        Positioned(
                          left: dot.x * map.width - dot.accuracy * map.width,
                          top: dot.y * map.height - dot.accuracy * map.width,
                          width: dot.accuracy * map.width * 2,
                          height: dot.accuracy * map.width * 2,
                          child: const IgnorePointer(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: Color(0x332F80ED),
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          left: dot.x * map.width - 14,
                          top: dot.y * map.height - 14,
                          width: 28,
                          height: 28,
                          child: Transform.scale(
                            scale: inverse,
                            child: const _UserDotMarker(),
                          ),
                        ),
                      ],
                      for (int i = 0; i < ordered.length; i++)
                        Positioned(
                          left: ordered[i].x * map.width - 24,
                          top: ordered[i].y * map.height - 48,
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
        );
        return Semantics(
          label:
              'Site map with ${widget.pins.length} places. '
              'The list below the map has the same places.',
          child: ColoredBox(
            color: const Color(0xFF151A16),
            child: AnimatedOpacity(
              opacity: _placed ? 1 : 0,
              duration: reduceMotion
                  ? Duration.zero
                  : const Duration(milliseconds: 260),
              child: Listener(
                onPointerSignal: _onPointerSignal,
                child: RawGestureDetector(
                  behavior: HitTestBehavior.opaque,
                  gestures: <Type, GestureRecognizerFactory>{
                    _MapPanZoomRecognizer:
                        GestureRecognizerFactoryWithHandlers<
                          _MapPanZoomRecognizer
                        >(() => _MapPanZoomRecognizer(debugOwner: this), (
                          _MapPanZoomRecognizer r,
                        ) {
                          r
                            ..onStart = _onScaleStart
                            ..onUpdate = _onScaleUpdate
                            ..onEnd = _onScaleEnd;
                        }),
                  },
                  child: ClipRect(
                    child: Stack(
                      clipBehavior: Clip.none,
                      children: <Widget>[
                        Positioned(
                          left: 0,
                          top: 0,
                          width: map.width,
                          height: map.height,
                          child: ValueListenableBuilder<Matrix4>(
                            valueListenable: _transform,
                            child: content,
                            builder: (
                              BuildContext context,
                              Matrix4 m,
                              Widget? child,
                            ) => Transform(transform: m, child: child),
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
      },
    );
  }
}

/// Pinch and drag on the map. It claims a one-finger drag after a short
/// move, before the page's scroll does, so dragging the map moves the map
/// rather than the page. Two fingers claim at once.
class _MapPanZoomRecognizer extends ScaleGestureRecognizer {
  _MapPanZoomRecognizer({super.debugOwner});

  final Map<int, Offset> _downs = <int, Offset>{};

  @override
  void addAllowedPointer(PointerDownEvent event) {
    super.addAllowedPointer(event);
    _downs[event.pointer] = event.position;
    if (_downs.length >= 2) resolve(GestureDisposition.accepted);
  }

  @override
  void handleEvent(PointerEvent event) {
    super.handleEvent(event);
    if (event is PointerMoveEvent) {
      final Offset? start = _downs[event.pointer];
      if (start != null && (event.position - start).distance > kTouchSlop / 2) {
        resolve(GestureDisposition.accepted);
      }
    } else if (event is PointerUpEvent || event is PointerCancelEvent) {
      _downs.remove(event.pointer);
    }
  }

  @override
  void rejectGesture(int pointer) {
    _downs.remove(pointer);
    super.rejectGesture(pointer);
  }

  @override
  String get debugDescription => 'map pan and zoom';
}

class _LocateButton extends StatelessWidget {
  const _LocateButton({
    required this.active,
    required this.busy,
    required this.onPressed,
  });

  final bool active;
  final bool busy;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: const Color(0xFF21192C).withValues(alpha: .86),
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: PlutoColors.lilac.withValues(alpha: .25)),
    ),
    child: IconButton(
      tooltip: 'Show where I am',
      onPressed: busy ? null : onPressed,
      icon: busy
          ? const SizedBox.square(
              dimension: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Icon(
              active ? Icons.my_location : Icons.location_searching,
              color: active ? const Color(0xFF5AA2FF) : null,
            ),
    ),
  );
}

/// Where the viewer is on the map, as fractions of its width and height.
@immutable
class FestivalUserDot {
  const FestivalUserDot({required this.x, required this.y, this.accuracy = 0});

  final double x;
  final double y;

  /// GPS accuracy radius as a fraction of the map's width.
  final double accuracy;
}

/// A blue dot with a slow pulse, like every maps app.
class _UserDotMarker extends StatefulWidget {
  const _UserDotMarker();

  @override
  State<_UserDotMarker> createState() => _UserDotMarkerState();
}

class _UserDotMarkerState extends State<_UserDotMarker>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1800),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _pulse.stop();
    } else if (!_pulse.isAnimating) {
      _pulse.repeat();
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'You are here',
      child: IgnorePointer(
        child: AnimatedBuilder(
          animation: _pulse,
          builder: (BuildContext context, _) => Stack(
            alignment: Alignment.center,
            children: <Widget>[
              Container(
                width: 14 + 14 * _pulse.value,
                height: 14 + 14 * _pulse.value,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: const Color(0xFF2F80ED)
                      .withValues(alpha: .35 * (1 - _pulse.value)),
                ),
              ),
              Container(
                width: 16,
                height: 16,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: const Color(0xFF2F80ED),
                  border: Border.all(color: Colors.white, width: 2.5),
                  boxShadow: const <BoxShadow>[
                    BoxShadow(color: Color(0x66000000), blurRadius: 6),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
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
                child: Icon(
                  type.icon,
                  size: 18,
                  color: const Color(0xFF1A1322),
                ),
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
                  style: text.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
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
        ..shader =
            RadialGradient(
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
