import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:app/core/diary_entry.dart';
import 'package:app/core/image_envelope.dart';
import 'package:app/core/image_processing.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'support/image_fixtures.dart';

// Table-free CRC reference, also checked indirectly against image's encoder.
Uint8List chunk(String kind, List<int> bytes) {
  final payload = [...ascii.encode(kind), ...bytes];
  var crc = 0xffffffff;
  for (final byte in payload) {
    crc ^= byte;
    for (var i = 0; i < 8; i++) {
      crc = crc & 1 == 0 ? crc >> 1 : (crc >> 1) ^ 0xedb88320;
    }
  }
  final result = Uint8List(bytes.length + 12);
  final view = ByteData.sublistView(result)..setUint32(0, bytes.length);
  result.setRange(4, result.length - 4, payload);
  view.setUint32(result.length - 4, crc ^ 0xffffffff);
  return result;
}

Uint8List customPng({
  int width = 1,
  int height = 1,
  int interlace = 0,
  List<int> raw = const [0, 17, 34, 51],
  List<int> metadata = const [],
}) {
  final header = Uint8List(13);
  ByteData.sublistView(header)
    ..setUint32(0, width)
    ..setUint32(4, height);
  header[8] = 8;
  header[9] = 2;
  header[12] = interlace;
  return Uint8List.fromList([
    137,
    80,
    78,
    71,
    13,
    10,
    26,
    10,
    ...chunk('IHDR', header),
    ...metadata,
    ...chunk('IDAT', ZLibEncoder().convert(raw)),
    ...chunk('IEND', []),
  ]);
}

Uint8List jpegSegment(int type, List<int> payload) => Uint8List.fromList([
  255,
  type,
  (payload.length + 2) >> 8,
  (payload.length + 2) & 255,
  ...payload,
]);

void main() {
  test('stored boundary validates actual container, MIME and dimensions', () {
    final bytes = pngFixture();
    final photo = photoFixture();
    expect(photo.validate().width, 2);
    expect(identical(photo.validate(), photo.validate()), isTrue);
    for (final data in [
      Uint8List.fromList([0]),
      Uint8List.fromList([...bytes, 0]),
      customPng(width: 2049),
    ]) {
      expect(
        () => DiaryImage(
          id: 'i',
          mimeType: 'image/png',
          data: base64Encode(data),
        ).validate(),
        throwsA(isA<VaultException>()),
      );
    }
    expect(
      () => DiaryImage(
        id: 'i',
        mimeType: 'image/jpeg',
        data: photo.data,
      ).validate(),
      throwsA(isA<VaultException>()),
    );
  });

  test('input dimensions and byte caps are rejected before decoding', () {
    for (final bytes in [
      customPng(width: 0),
      customPng(width: 16385),
      customPng(width: 6000, height: 6000),
      Uint8List(ImageLimits.inputBytes + 1),
    ]) {
      expect(
        () => ImageEnvelope.inspect(bytes, stored: false),
        throwsFormatException,
      );
    }
  });

  test('PNG checks exact inflate length without accumulating a bomb', () {
    for (final raw in [
      <int>[],
      [0, 1],
      List<int>.filled(1024 * 1024, 0),
    ]) {
      final bytes = customPng(raw: raw);
      expect(bytes.length, lessThan(2000));
      final envelope = ImageEnvelope.inspect(
        bytes,
        stored: true,
        prepare: true,
      );
      expect(envelope.checkInflation, throwsFormatException);
      expect(() => sanitizeImageBytes(bytes), throwsFormatException);
    }
    final exact = ImageEnvelope.inspect(
      customPng(),
      stored: true,
      prepare: true,
    );
    exact.checkInflation();
    expect(exact.inflatedBytes, 4);
  });

  test('prepared PNG rejects invalid CRC and broken/truncated sections', () {
    final valid = pngFixture();
    final crc = Uint8List.fromList(valid)..[valid.length - 1] ^= 1;
    for (final data in [
      crc,
      Uint8List.sublistView(valid, 0, valid.length - 1),
      customPng(metadata: chunk('ABCD', [])),
    ]) {
      expect(
        () => ImageEnvelope.inspect(data, stored: true, prepare: true),
        throwsFormatException,
      );
    }
  });

  test('metadata and animation chunks never reach the PNG decoder', () {
    final bytes = customPng(
      metadata: [
        ...chunk('zTXt', [
          1,
          0,
          0,
          ...ZLibEncoder().convert(List.filled(100000, 65)),
        ]),
        ...chunk('acTL', List.filled(8, 255)),
        ...chunk('fcTL', List.filled(26, 255)),
      ],
    );
    final envelope = ImageEnvelope.inspect(bytes, stored: true, prepare: true);
    final text = latin1.decode(envelope.bytes);
    for (final kind in ['zTXt', 'acTL', 'fcTL']) {
      expect(text, isNot(contains(kind)));
    }
    final image = decodeStoredPixels(bytes, 'image/png');
    expect(image.bytes, [17, 34, 51, 255]);
  });

  test('Adam7 passes are counted correctly for small and uneven sizes', () {
    for (final size in [(5, 1), (5, 2), (9, 7)]) {
      final raw = <int>[];
      for (final p in [
        (0, 0, 8, 8),
        (4, 0, 8, 8),
        (0, 4, 4, 8),
        (2, 0, 4, 4),
        (0, 2, 2, 4),
        (1, 0, 2, 2),
        (0, 1, 1, 2),
      ]) {
        if (size.$1 <= p.$1 || size.$2 <= p.$2) continue;
        final w = (size.$1 - p.$1 + p.$3 - 1) ~/ p.$3;
        final h = (size.$2 - p.$2 + p.$4 - 1) ~/ p.$4;
        for (var y = 0; y < h; y++) {
          raw.addAll([
            0,
            ...List.generate(w * 3, (i) => [17, 34, 51][i % 3]),
          ]);
        }
      }
      final result = decodeStoredPixels(
        customPng(width: size.$1, height: size.$2, interlace: 1, raw: raw),
        'image/png',
      );
      expect(
        result.bytes,
        List.generate(size.$1 * size.$2 * 4, (i) => [17, 34, 51, 255][i % 4]),
      );
    }
  });

  test('16-bit and palette PNG produce an eight-bit RGBA plane', () {
    final sixteen = img.Image(
      width: 2,
      height: 1,
      format: img.Format.uint16,
      numChannels: 4,
    );
    for (final p in sixteen) {
      p.setRgba(65535, 0, 0, 32768);
    }
    final result = decodeStoredPixels(img.encodePng(sixteen), 'image/png');
    expect(result.bytes, [255, 0, 0, 128, 255, 0, 0, 128]);
    expect(
      decodeStoredPixels(
        sanitizeImageBytes(img.encodePng(sixteen)).bytes,
        'image/png',
      ).bytes,
      result.bytes,
    );
    final indexed = img.Image(
      width: 1,
      height: 1,
      withPalette: true,
      numChannels: 4,
    );
    indexed.palette!.setRgba(0, 7, 8, 9, 10);
    expect(
      decodeStoredPixels(
        sanitizeImageBytes(img.encodePng(indexed)).bytes,
        'image/png',
      ).bytes,
      [7, 8, 9, 10],
    );
    final monochrome = img.Image(
      width: 1,
      height: 1,
      format: img.Format.uint1,
      numChannels: 1,
    );
    monochrome.setPixelR(0, 0, 1);
    expect(
      decodeStoredPixels(
        sanitizeImageBytes(img.encodePng(monochrome)).bytes,
        'image/png',
      ).bytes,
      [255, 255, 255, 255],
    );
    expect(decodeStoredPixels(img.encodePng(indexed), 'image/png').bytes, [
      7,
      8,
      9,
      10,
    ]);
  });

  test('zero-width Adam7 passes are rejected before the affected decoder', () {
    for (var width = 1; width < 5; width++) {
      expect(
        () => ImageEnvelope.inspect(
          customPng(width: width, interlace: 1),
          stored: false,
          prepare: true,
        ),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'reason',
            contains('交错 PNG'),
          ),
        ),
      );
    }
  });

  test('large local picture is resized before becoming a stored image', () {
    final result = sanitizeImageBytes(pngFixture(width: 2050, height: 3));
    expect(result.width, 2048);
    expect(result.height, greaterThan(0));
    expect(ImageEnvelope.inspect(result.bytes, stored: true).shape.width, 2048);
  });

  test('JPEG preserves EXIF orientation but strips private APP metadata', () {
    final original = img.Image(width: 2, height: 3);
    original.exif.imageIfd.orientation = 6;
    final encoded = img.encodeJpg(original);
    final withXmp = Uint8List.fromList([
      ...encoded.take(encoded.length - 2),
      ...jpegSegment(225, ascii.encode('XMP-PRIVATE-LOCATION')),
      255,
      217,
    ]);
    final result = sanitizeImageBytes(withXmp);
    expect((result.width, result.height), (3, 2));
    expect(latin1.decode(result.bytes), isNot(contains('XMP-PRIVATE')));
    expect(latin1.decode(result.bytes), isNot(contains('Exif')));
    expect(decodeStoredPixels(result.bytes, 'image/jpeg').bytes.length, 24);
  });

  test('JPEG rejects bad sampling, dimensions, repeated frames and tails', () {
    final bytes = img.encodeJpg(img.Image(width: 2, height: 3));
    var sof = -1;
    for (var i = 2; i < bytes.length - 1; i++) {
      if (bytes[i] == 255 && bytes[i + 1] == 192) {
        sof = i;
        break;
      }
    }
    expect(sof, greaterThan(0));
    final sampling = Uint8List.fromList(bytes)..[sof + 11] = 0xff;
    final dimensions = Uint8List.fromList(bytes)..[sof + 7] = 255;
    final frameLength = (bytes[sof + 2] << 8) + bytes[sof + 3] + 2;
    final duplicate = Uint8List.fromList([
      ...bytes.take(sof),
      ...bytes.sublist(sof, sof + frameLength),
      ...bytes.skip(sof),
    ]);
    for (final bad in [
      sampling,
      dimensions,
      duplicate,
      Uint8List.fromList([...bytes, 0]),
      Uint8List.sublistView(bytes, 0, bytes.length - 2),
    ]) {
      expect(
        () => ImageEnvelope.inspect(bad, stored: true, prepare: true),
        throwsFormatException,
      );
    }
  });
}
