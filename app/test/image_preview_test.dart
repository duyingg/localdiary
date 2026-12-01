import 'dart:convert';
import 'dart:typed_data';

import 'package:app/core/image_jobs.dart';
import 'package:app/core/image_preview.dart';
import 'package:app/core/image_processing.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/image_fixtures.dart';

void main() {
  test(
    'display bounds include DPR, round upward, cap and allow unbounded axes',
    () {
      expect(
        ImageDecodeSize.forDisplay(width: 120, height: 70, pixelRatio: 2),
        ImageDecodeSize(256, 192),
      );
      expect(
        ImageDecodeSize.forDisplay(
          width: double.infinity,
          height: 0,
          pixelRatio: 1,
        ),
        ImageDecodeSize(2048, 64),
      );
      expect(
        ImageDecodeSize.forDisplay(
          width: 1e300,
          height: 1e300,
          pixelRatio: 1e300,
        ),
        ImageDecodeSize.full,
      );
      for (final ratio in [0.0, -1.0, double.nan, double.infinity]) {
        expect(
          () => ImageDecodeSize.forDisplay(
            width: 1,
            height: 1,
            pixelRatio: ratio,
          ),
          throwsArgumentError,
        );
      }
      expect(
        () => ImageDecodeSize.forDisplay(
          width: double.nan,
          height: 1,
          pixelRatio: 1,
        ),
        throwsArgumentError,
      );
      expect(() => ImageDecodeSize(0, 1), throwsArgumentError);
      expect(() => ImageDecodeSize(2049, 1), throwsArgumentError);
    },
  );

  test('aspect fit does not upscale and keeps thin images nonempty', () {
    expect(ImageDecodeSize(128, 128).fit(800, 600), (width: 128, height: 96));
    expect(ImageDecodeSize(128, 128).fit(1, 2048), (width: 1, height: 128));
    expect(ImageDecodeSize.full.fit(2, 3), (width: 2, height: 3));
    expect(() => ImageDecodeSize.full.fit(0, 3), throwsArgumentError);
    expect(() => ImageDecodeSize.full.fit(2, 2049), throwsArgumentError);
  });

  test(
    'unchanged size returns original pixels without allocating or mutating',
    () {
      final input = Uint8List.fromList([3, 5, 7, 9, 11, 13, 15, 17]);
      final result = previewRgba(input, 2, 1, ImageDecodeSize.full);
      expect(identical(result.bytes, input), isTrue);
      expect(result.bytes, [3, 5, 7, 9, 11, 13, 15, 17]);
      expect(
        () => previewRgba(input, 2, 2, ImageDecodeSize.full),
        throwsFormatException,
      );
    },
  );

  test('fractional area includes all pixels and exact edge contributions', () {
    // Three opaque columns: width 3 -> 2 integrates [0,1.5] and [1.5,3].
    final input = Uint8List.fromList([
      0,
      0,
      0,
      255,
      90,
      120,
      150,
      255,
      240,
      210,
      180,
      255,
    ]);
    final result = previewRgba(input, 3, 1, ImageDecodeSize(2, 1));
    expect(result.bytes, [30, 40, 50, 255, 190, 180, 170, 255]);
    expect(input.last, 255);
  });

  test('two dimensional averaging preserves alpha coverage without transparent color bleed', () {
    final input = Uint8List.fromList([
      255,
      0,
      0,
      255,
      0,
      255,
      0,
      0,
      0,
      0,
      255,
      255,
      0,
      255,
      0,
      0,
    ]);
    final result = previewRgba(input, 2, 2, ImageDecodeSize(1, 1));
    expect(result.bytes, [128, 0, 128, 128]);
    final empty = previewRgba(
      Uint8List.fromList([255, 0, 0, 0, 0, 255, 0, 0]),
      2,
      1,
      ImageDecodeSize(1, 1),
    );
    expect(empty.bytes, [0, 0, 0, 0]);
  });

  test(
    'partial alpha weights visible colors and zero rounded alpha clears RGB',
    () {
      final result = previewRgba(
        Uint8List.fromList([255, 0, 0, 64, 0, 0, 255, 192]),
        2,
        1,
        ImageDecodeSize(1, 1),
      );
      expect(result.bytes, [64, 0, 191, 128]);
      final almostEmpty = Uint8List(12)..setRange(0, 4, [255, 0, 0, 1]);
      expect(previewRgba(almostEmpty, 3, 1, ImageDecodeSize(1, 1)).bytes, [
        0,
        0,
        0,
        0,
      ]);
    },
  );

  test('stored decode retains original dimensions and leaves encoded source intact', () {
    final source = pngFixture(width: 300, height: 200);
    final before = List<int>.of(source);
    final full = decodeStoredPixels(source, 'image/png');
    final small = decodeStoredPixels(
      source,
      'image/png',
      size: ImageDecodeSize(120, 120),
    );
    expect((small.width, small.height), (120, 80));
    expect((small.sourceWidth, small.sourceHeight), (300, 200));
    expect(small.bytes.length, 120 * 80 * 4);
    expect((full.sourceWidth, full.sourceHeight), (300, 200));
    expect(source, before);
  });

  test('worker transfers preview shape and source shape and still checks entire container', () async {
    final jobs = ImageJobs();
    final source = pngFixture(width: 300, height: 200);
    final job = jobs.decode(
      base64Encode(source),
      'image/png',
      size: ImageDecodeSize(120, 120),
    );
    final result = await job.result;
    await job.released;
    expect(
      (result.width, result.height, result.sourceWidth, result.sourceHeight),
      (120, 80, 300, 200),
    );
    expect(
      result.bytes,
      decodeStoredPixels(
        source,
        'image/png',
        size: ImageDecodeSize(120, 120),
      ).bytes,
    );
    source[source.length - 1] ^= 1;
    final bad = jobs.decode(
      base64Encode(source),
      'image/png',
      size: ImageDecodeSize(1, 1),
    );
    await expectLater(bad.result, throwsA(isA<Exception>()));
    await bad.released;
  });
}
