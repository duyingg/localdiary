import 'dart:convert';
import 'dart:typed_data';

import 'package:app/core/image_processing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

void main() {
  test('import rebuilds pixels without source PNG text metadata', () {
    final source = img.Image(width: 4, height: 4)
      ..textData = {'Comment': 'GPS-SECRET-METADATA'};
    final input = Uint8List.fromList(img.encodePng(source));
    expect(latin1.decode(input), contains('GPS-SECRET-METADATA'));

    final clean = sanitizeImageBytes(input);
    expect(clean.mimeType, 'image/png');
    expect(clean.width, 4);
    expect(latin1.decode(clean.bytes), isNot(contains('GPS-SECRET-METADATA')));
    expect(img.decodePng(clean.bytes), isNotNull);
  });

  test('import rejects unsupported data', () {
    expect(
      () => sanitizeImageBytes(Uint8List.fromList([1, 2, 3])),
      throwsFormatException,
    );
  });
}
