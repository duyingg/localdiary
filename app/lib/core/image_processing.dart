import 'dart:typed_data';

import 'package:image/image.dart' as img;

import 'image_envelope.dart';
import 'image_preview.dart';

class SanitizedImage {
  final String mimeType;
  final Uint8List bytes;
  final int width;
  final int height;
  final int sourceWidth, sourceHeight;

  const SanitizedImage(
    this.mimeType,
    this.bytes,
    this.width,
    this.height, {
    int? sourceWidth,
    int? sourceHeight,
  }) : sourceWidth = sourceWidth ?? width,
       sourceHeight = sourceHeight ?? height;
}

// Rebuild only the decoded pixels in a fresh image before encoding. In
// particular, no source EXIF, ICC, text chunks, filename or animation frames
// are copied into the encrypted diary entry.
SanitizedImage sanitizeImageBytes(Uint8List input) {
  final envelope = ImageEnvelope.inspect(input, stored: false, prepare: true);
  final oriented = _decode(envelope);
  final isJpeg = envelope.shape.mimeType == 'image/jpeg';
  final maxSide = oriented.width > oriented.height
      ? oriented.width
      : oriented.height;
  final resized = maxSide > ImageLimits.storedSide
      ? img.copyResize(
          oriented,
          width: oriented.width >= oriented.height
              ? ImageLimits.storedSide
              : null,
          height: oriented.height > oriented.width
              ? ImageLimits.storedSide
              : null,
          interpolation: img.Interpolation.average,
        )
      : oriented;
  final channels = isJpeg ? 3 : 4;
  final normalized = _eightBit(resized, channels);
  final clean = img.Image(
    width: resized.width,
    height: resized.height,
    numChannels: channels,
  );
  img.compositeImage(clean, normalized, blend: img.BlendMode.direct);
  final output = Uint8List.fromList(
    isJpeg ? img.encodeJpg(clean, quality: 85) : img.encodePng(clean),
  );
  if (output.length > ImageLimits.storedBytes) {
    throw const FormatException('处理后的图片超过 4 MB');
  }
  return SanitizedImage(
    isJpeg ? 'image/jpeg' : 'image/png',
    output,
    clean.width,
    clean.height,
  );
}

// Direct compositing does not scale channel ranges. Normalize before copying
// 1/2/4/16-bit or indexed pixels into the fresh metadata-free uint8 image.
img.Image _eightBit(img.Image source, int channels) =>
    source.format == img.Format.uint8 &&
        !source.hasPalette &&
        source.numChannels == channels
    ? source
    : source.convert(format: img.Format.uint8, numChannels: channels);

img.Image _decode(ImageEnvelope envelope) {
  envelope.checkInflation();
  final img.Image? decoded = envelope.shape.mimeType == 'image/png'
      ? img.PngDecoder().decode(envelope.bytes, frame: 0)
      : img.JpegDecoder().decode(envelope.bytes, frame: 0);
  if (decoded == null ||
      decoded.width != envelope.shape.width ||
      decoded.height != envelope.shape.height) {
    throw const FormatException('图片无法解码或尺寸不一致');
  }
  decoded.exif.imageIfd.orientation = envelope.orientation;
  return img.bakeOrientation(decoded);
}

/// Display never hands untrusted encoded bytes to the Flutter/native codec.
/// The worker returns one bounded RGBA plane and the view owns its lifetime.
SanitizedImage decodeStoredPixels(
  Uint8List bytes,
  String mimeType, {
  ImageDecodeSize size = ImageDecodeSize.full,
}) {
  final envelope = ImageEnvelope.inspect(bytes, stored: true, prepare: true);
  if (envelope.shape.mimeType != mimeType) {
    throw const FormatException('图片类型与内容不一致');
  }
  final decoded = _decode(envelope);
  final rgba = _eightBit(decoded, 4);
  final preview = previewRgba(
    rgba.getBytes(order: img.ChannelOrder.rgba),
    decoded.width,
    decoded.height,
    size,
  );
  return SanitizedImage(
    'raw/rgba',
    preview.bytes,
    preview.width,
    preview.height,
    sourceWidth: decoded.width,
    sourceHeight: decoded.height,
  );
}
