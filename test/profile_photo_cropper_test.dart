import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pluto/src/profile_photo_cropper.dart';

void main() {
  // A 3000x2000 photo laid out to cover a 300px square: 450x300.
  const Size child = Size(450, 300);

  test('centered and unzoomed: the middle square of the photo', () {
    final PhotoCrop crop =
        cropFromView(Matrix4.translationValues(-75, 0, 0), child, 300);
    expect(crop.x, closeTo(75 / 450, 1e-9));
    expect(crop.y, 0);
    expect(crop.size, closeTo(300 / 450, 1e-9));
  });

  test('zoomed 2x into the bottom-right corner', () {
    final Matrix4 view = Matrix4.identity()
      ..translateByDouble(-600, -300, 0, 1)
      ..scaleByDouble(2, 2, 1, 1);
    final PhotoCrop crop = cropFromView(view, child, 300);
    expect(crop.x, closeTo(300 / 450, 1e-9));
    expect(crop.y, closeTo(0.5, 1e-9));
    expect(crop.size, closeTo(150 / 450, 1e-9));
  });
}
