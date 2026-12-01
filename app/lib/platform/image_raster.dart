import 'dart:ui' as ui;

import '../core/image_envelope.dart';
import '../core/image_processing.dart';

typedef ImageRasterizer = Future<ui.Image?> Function(
  SanitizedImage pixels,
  bool Function() isCurrent,
);

/// Only a worker-validated, bounded RGBA plane crosses the native boundary.
/// The caller owns a returned image; all intermediate native handles end here.
Future<ui.Image?> createImageRaster(
  SanitizedImage pixels,
  bool Function() isCurrent,
) async {
  if (!isCurrent()) return null;
  if (pixels.mimeType != 'raw/rgba' ||
      pixels.width < 1 ||
      pixels.height < 1 ||
      pixels.width > ImageLimits.storedSide ||
      pixels.height > ImageLimits.storedSide ||
      pixels.sourceWidth < pixels.width ||
      pixels.sourceHeight < pixels.height ||
      pixels.sourceWidth > ImageLimits.storedSide ||
      pixels.sourceHeight > ImageLimits.storedSide ||
      pixels.bytes.length != pixels.width * pixels.height * 4) {
    throw const FormatException('图片像素缓冲无效');
  }
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(pixels.bytes);
    if (!isCurrent()) return null;
    descriptor = ui.ImageDescriptor.raw(
      buffer,
      width: pixels.width,
      height: pixels.height,
      pixelFormat: ui.PixelFormat.rgba8888,
    );
    codec = await descriptor.instantiateCodec();
    if (!isCurrent()) return null;
    final frame = await codec.getNextFrame();
    if (!isCurrent()) {
      frame.image.dispose();
      return null;
    }
    return frame.image;
  } finally {
    codec?.dispose();
    descriptor?.dispose();
    buffer?.dispose();
  }
}
