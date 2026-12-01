import 'dart:math' as math;
import 'dart:typed_data';

import 'image_envelope.dart';

/// Physical pixels available to a view. The encoded record is never resized.
class ImageDecodeSize {
  const ImageDecodeSize._(this.width, this.height);
  factory ImageDecodeSize(int width, int height) {
    if (width < 1 ||
        height < 1 ||
        width > ImageLimits.storedSide ||
        height > ImageLimits.storedSide) {
      throw ArgumentError('图片预览尺寸无效');
    }
    return ImageDecodeSize._(width, height);
  }
  static const full = ImageDecodeSize._(
    ImageLimits.storedSide,
    ImageLimits.storedSide,
  );
  final int width, height;

  factory ImageDecodeSize.forDisplay({
    required double width,
    required double height,
    required double pixelRatio,
  }) {
    if (!pixelRatio.isFinite ||
        pixelRatio <= 0 ||
        width.isNaN ||
        height.isNaN ||
        width < 0 ||
        height < 0) {
      throw ArgumentError('图片显示约束无效');
    }
    int edge(double value) {
      if (!value.isFinite) return ImageLimits.storedSide;
      final pixels = math.max(
        1,
        math.min(ImageLimits.storedSide.toDouble(), value * pixelRatio).ceil(),
      );
      // Round upward to avoid restarting a decoder for every window-drag pixel.
      return math.min(ImageLimits.storedSide, ((pixels + 63) ~/ 64) * 64);
    }

    return ImageDecodeSize(edge(width), edge(height));
  }

  ({int width, int height}) fit(int sourceWidth, int sourceHeight) {
    if (sourceWidth < 1 ||
        sourceHeight < 1 ||
        sourceWidth > ImageLimits.storedSide ||
        sourceHeight > ImageLimits.storedSide) {
      throw ArgumentError('图片原始尺寸无效');
    }
    final scale = math.min(
      1.0,
      math.min(width / sourceWidth, height / sourceHeight),
    );
    return (
      width: math.max(1, (sourceWidth * scale).round()),
      height: math.max(1, (sourceHeight * scale).round()),
    );
  }

  bool covers(ImageDecodeSize other) =>
      width >= other.width && height >= other.height;
  @override
  bool operator ==(Object other) =>
      other is ImageDecodeSize &&
      width == other.width &&
      height == other.height;
  @override
  int get hashCode => Object.hash(width, height);
}

/// Area average in 8-bit channel space. Weight colors by alpha so fully
/// transparent RGB values cannot tint visible edges; output remains straight RGBA.
({Uint8List bytes, int width, int height}) previewRgba(
  Uint8List input,
  int sourceWidth,
  int sourceHeight,
  ImageDecodeSize bounds,
) {
  if (sourceWidth < 1 ||
      sourceHeight < 1 ||
      sourceWidth > ImageLimits.storedSide ||
      sourceHeight > ImageLimits.storedSide ||
      input.length != sourceWidth * sourceHeight * 4) {
    throw const FormatException('图片像素缓冲无效');
  }
  final size = bounds.fit(sourceWidth, sourceHeight);
  if (size.width == sourceWidth && size.height == sourceHeight) {
    return (bytes: input, width: sourceWidth, height: sourceHeight);
  }
  final output = Uint8List(size.width * size.height * 4);
  final dx = sourceWidth / size.width, dy = sourceHeight / size.height;
  for (var y = 0; y < size.height; y++) {
    final top = y * dy,
        bottom = math.min(sourceHeight.toDouble(), (y + 1) * dy);
    for (var x = 0; x < size.width; x++) {
      final left = x * dx,
          right = math.min(sourceWidth.toDouble(), (x + 1) * dx);
      var alpha = 0.0, red = 0.0, green = 0.0, blue = 0.0;
      for (var sy = top.floor(); sy < bottom.ceil(); sy++) {
        final wy = math.min(sy + 1.0, bottom) - math.max(sy.toDouble(), top);
        for (var sx = left.floor(); sx < right.ceil(); sx++) {
          final weight =
              wy * (math.min(sx + 1.0, right) - math.max(sx.toDouble(), left));
          final offset = (sy * sourceWidth + sx) * 4;
          final a = input[offset + 3] * weight;
          alpha += a;
          red += input[offset] * a;
          green += input[offset + 1] * a;
          blue += input[offset + 2] * a;
        }
      }
      if (alpha == 0) continue;
      final outAlpha = (alpha / ((right - left) * (bottom - top)))
          .round()
          .clamp(0, 255);
      if (outAlpha == 0) continue;
      final out = (y * size.width + x) * 4;
      output[out] = (red / alpha).round().clamp(0, 255);
      output[out + 1] = (green / alpha).round().clamp(0, 255);
      output[out + 2] = (blue / alpha).round().clamp(0, 255);
      output[out + 3] = outAlpha;
    }
  }
  return (bytes: output, width: size.width, height: size.height);
}
