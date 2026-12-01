import 'dart:convert';
import 'dart:typed_data';

import 'package:app/core/diary_entry.dart';
import 'package:image/image.dart' as img;

Uint8List pngFixture({int width = 2, int height = 3, int level = 6}) {
  final source = img.Image(width: width, height: height, numChannels: 3);
  for (final p in source) {
    p.setRgb((p.x * 37 + p.y * 17) % 256, p.y % 256, 255 - p.x % 256);
  }
  return Uint8List.fromList(img.encodePng(source, level: level));
}

DiaryImage photoFixture({String id = 'image'}) =>
    DiaryImage(id: id, mimeType: 'image/png', data: base64Encode(pngFixture()));
