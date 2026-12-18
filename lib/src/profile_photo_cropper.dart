import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import 'theme/pluto_ui.dart';

/// A square crop of a photo as fractions of its upright size: [x] and
/// [size] of the width, [y] of the height. The server applies it.
class PhotoCrop {
  const PhotoCrop(this.x, this.y, this.size);
  final double x;
  final double y;
  final double size;
  Map<String, double> toJson() =>
      <String, double>{'x': x, 'y': y, 'size': size};
}

/// The visible square, in fractions of the photo, for a viewport of
/// [viewport] px showing a photo laid out at [child] size and moved by
/// [matrix] (pan and pinch-zoom).
PhotoCrop cropFromView(Matrix4 matrix, Size child, double viewport) {
  final double scale = matrix.getMaxScaleOnAxis();
  final double left = -matrix.storage[12] / scale;
  final double top = -matrix.storage[13] / scale;
  final double side = viewport / scale;
  double clamp(double v) => v.isNaN ? 0 : v.clamp(0, 1).toDouble();
  return PhotoCrop(clamp(left / child.width), clamp(top / child.height),
      clamp(side / child.width));
}

/// Lets the person drag and pinch their photo inside a round frame.
/// Returns the chosen square, or null if they cancel.
Future<PhotoCrop?> showProfilePhotoCropper(
    BuildContext context, Uint8List bytes) async {
  final ui.Codec codec = await ui.instantiateImageCodec(bytes);
  final ui.Image image = (await codec.getNextFrame()).image;
  final Size size = Size(image.width.toDouble(), image.height.toDouble());
  image.dispose();
  if (!context.mounted) return null;
  return showDialog<PhotoCrop>(
    context: context,
    builder: (BuildContext context) =>
        _CropDialog(bytes: bytes, imageSize: size),
  );
}

class _CropDialog extends StatefulWidget {
  const _CropDialog({required this.bytes, required this.imageSize});
  final Uint8List bytes;
  final Size imageSize;
  @override
  State<_CropDialog> createState() => _CropDialogState();
}

class _CropDialogState extends State<_CropDialog> {
  final TransformationController _view = TransformationController();
  double? _viewport;
  late Size _child;

  void _layout(double viewport) {
    if (_viewport == viewport) return;
    _viewport = viewport;
    // Cover the square, then start centered.
    final double cover = viewport /
        math.min(widget.imageSize.width, widget.imageSize.height);
    _child = Size(widget.imageSize.width * cover, widget.imageSize.height * cover);
    _view.value = Matrix4.translationValues(
        -(_child.width - viewport) / 2, -(_child.height - viewport) / 2, 0);
  }

  @override
  void dispose() {
    _view.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final double viewport =
        math.min(320, MediaQuery.sizeOf(context).width - 96).toDouble();
    _layout(viewport);
    return AlertDialog(
      backgroundColor: PlutoColors.surface,
      title: const Text('Position your photo'),
      content: Column(mainAxisSize: MainAxisSize.min, children: <Widget>[
        ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: SizedBox.square(
            dimension: viewport,
            child: Stack(children: <Widget>[
              InteractiveViewer(
                transformationController: _view,
                constrained: false,
                minScale: 1,
                maxScale: 6,
                child: SizedBox.fromSize(
                  size: _child,
                  child: Image.memory(widget.bytes,
                      fit: BoxFit.fill, gaplessPlayback: true),
                ),
              ),
              IgnorePointer(
                child: CustomPaint(
                  size: Size.square(viewport),
                  painter: _RoundMask(),
                ),
              ),
            ]),
          ),
        ),
        const SizedBox(height: 14),
        const Text('Drag to move. Pinch or scroll to zoom.',
            style: TextStyle(color: PlutoColors.muted, fontSize: 13)),
      ]),
      actions: <Widget>[
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel')),
        FilledButton(
            onPressed: () => Navigator.pop(
                context, cropFromView(_view.value, _child, viewport)),
            child: const Text('Use photo')),
      ],
    );
  }
}

/// Dims everything outside the round avatar frame.
class _RoundMask extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final Path outside = Path()
      ..fillType = PathFillType.evenOdd
      ..addRect(Offset.zero & size)
      ..addOval(Offset.zero & size);
    canvas.drawPath(outside, Paint()..color = const Color(0x99000000));
    canvas.drawOval(
        (Offset.zero & size).deflate(1),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = const Color(0xCCFFFFFF));
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
