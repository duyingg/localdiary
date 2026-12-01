import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Limits apply before a decoder sees any compressed pixels or metadata.
class ImageLimits {
  static const inputBytes = 12 * 1024 * 1024;
  static const storedBytes = 4 * 1024 * 1024;
  static const storedEncodedChars = ((storedBytes + 2) ~/ 3) * 4;
  static const inputPixels = 24 * 1024 * 1024;
  static const inputSide = 16384;
  static const storedSide = 2048;
  static const maxSections = 4096;
}

Uint8List decodeImageData(String text) {
  if (text.isEmpty || text.length > ImageLimits.storedEncodedChars) {
    throw const FormatException('图片编码超过容量');
  }
  final bytes = base64Decode(text);
  if (bytes.isEmpty ||
      bytes.length > ImageLimits.storedBytes ||
      base64Encode(bytes) != text) {
    throw const FormatException('图片编码无效');
  }
  return bytes;
}

class ImageShape {
  const ImageShape(this.width, this.height, this.mimeType);
  final int width;
  final int height;
  final String mimeType;
}

/// Container inspection does no decompression. A prepared envelope excludes
/// metadata/animation chunks and checks CRCs before any library decoder runs.
class ImageEnvelope {
  ImageEnvelope(
    this.shape,
    this.bytes, {
    this.orientation = 1,
    this.pngData = const [],
    this.inflatedBytes = 0,
  });
  final ImageShape shape;
  final Uint8List bytes;
  final int orientation;
  final List<Uint8List> pngData;
  final int inflatedBytes;

  static ImageEnvelope inspect(
    Uint8List bytes, {
    required bool stored,
    bool prepare = false,
  }) {
    if (bytes.isEmpty ||
        bytes.length >
            (stored ? ImageLimits.storedBytes : ImageLimits.inputBytes)) {
      throw const FormatException('图片文件为空或超过容量');
    }
    final reader = _PictureReader(bytes, stored, prepare);
    if (bytes.length >= 8 &&
        _pngSignature.asMap().entries.every((e) => bytes[e.key] == e.value)) {
      return reader.png();
    }
    if (bytes.length >= 4 && bytes[0] == 255 && bytes[1] == 216) {
      return reader.jpeg();
    }
    throw const FormatException('只支持 JPEG 或 PNG 图片');
  }

  void checkInflation() {
    if (pngData.isEmpty) return;
    final counter = _InflatedSize(inflatedBytes);
    final sink = ZLibDecoder().startChunkedConversion(counter);
    for (final part in pngData) {
      // Count native zlib's output chunks without accumulating the decoded data.
      for (var offset = 0; offset < part.length; offset += 16384) {
        sink.add(
          Uint8List.sublistView(
            part,
            offset,
            offset + 16384 < part.length ? offset + 16384 : part.length,
          ),
        );
      }
    }
    sink.close();
    if (counter.total != inflatedBytes) {
      throw const FormatException('PNG 像素数据长度无效');
    }
  }
}

class _InflatedSize implements Sink<List<int>> {
  _InflatedSize(this.limit);
  final int limit;
  int total = 0;
  @override
  void add(List<int> chunk) {
    total += chunk.length;
    if (total > limit) throw const FormatException('PNG 展开数据超过声明尺寸');
  }

  @override
  void close() {}
}

const _pngSignature = [137, 80, 78, 71, 13, 10, 26, 10];
final _crcTable = List<int>.generate(256, (value) {
  var crc = value;
  for (var i = 0; i < 8; i++) {
    crc = crc & 1 != 0 ? 0xedb88320 ^ (crc >> 1) : crc >> 1;
  }
  return crc;
});
int _crc(Uint8List data, int start, int end) {
  var crc = 0xffffffff;
  for (var i = start; i < end; i++) {
    crc = _crcTable[(crc ^ data[i]) & 255] ^ (crc >> 8);
  }
  return crc ^ 0xffffffff;
}

class _PictureReader {
  _PictureReader(this.data, this.stored, this.prepare)
    : view = ByteData.sublistView(data);
  final Uint8List data;
  final ByteData view;
  final bool stored;
  final bool prepare;
  int u16(int offset) => view.getUint16(offset);
  int u32(int offset) => view.getUint32(offset);
  Never bad() => throw const FormatException('图片结构无效');
  ImageShape dimensions(int width, int height, String mime) {
    final side = stored ? ImageLimits.storedSide : ImageLimits.inputSide;
    final pixels = stored
        ? ImageLimits.storedSide * ImageLimits.storedSide
        : ImageLimits.inputPixels;
    if (width < 1 ||
        height < 1 ||
        width > side ||
        height > side ||
        width * height > pixels) {
      throw const FormatException('图片尺寸无效或过大');
    }
    return ImageShape(width, height, mime);
  }

  ImageEnvelope png() {
    ImageShape? shape;
    var bits = 0, channels = 0, interlace = 0, color = 0, palette = 0;
    var count = 0;
    var hasData = false, dataEnded = false, transparency = false;
    final output = prepare
        ? (BytesBuilder(copy: false)..add(_pngSignature))
        : null;
    final compressed = <Uint8List>[];
    for (var offset = 8; offset < data.length;) {
      if (++count > ImageLimits.maxSections || offset + 12 > data.length) bad();
      final length = u32(offset), start = offset + 8;
      final end = start + length;
      if (end + 4 > data.length) bad();
      final type = String.fromCharCodes(data.sublist(offset + 4, start));
      if (!RegExp(r'^[A-Za-z]{4}$').hasMatch(type)) bad();
      if (count == 1 && type != 'IHDR') bad();
      if ((prepare || type == 'IHDR') &&
          _crc(data, offset + 4, end) != u32(end)) {
        bad();
      }
      switch (type) {
        case 'IHDR':
          if (shape != null || length != 13) bad();
          shape = dimensions(u32(start), u32(start + 4), 'image/png');
          bits = data[start + 8];
          color = data[start + 9];
          interlace = data[start + 12];
          const depths = {
            0: [1, 2, 4, 8, 16],
            2: [8, 16],
            3: [1, 2, 4, 8],
            4: [8, 16],
            6: [8, 16],
          };
          if (!(depths[color]?.contains(bits) ?? false) ||
              data[start + 10] != 0 ||
              data[start + 11] != 0 ||
              interlace > 1) {
            bad();
          }
          // image 4.10.1 reads a filter byte for zero-width Adam7 passes.
          // Refuse these valid-but-unsupported files before its decoder runs.
          if (interlace == 1 && shape.width < 5) {
            throw const FormatException('暂不支持宽度小于 5 像素的交错 PNG');
          }
          channels = switch (color) {
            0 || 3 => 1,
            2 => 3,
            4 => 2,
            _ => 4,
          };
        case 'PLTE':
          if (hasData ||
              palette != 0 ||
              length == 0 ||
              length > 768 ||
              length % 3 != 0) {
            bad();
          }
          palette = length ~/ 3;
        case 'tRNS':
          if (hasData ||
              transparency ||
              !(color == 0 && length == 2 ||
                  color == 2 && length == 6 ||
                  color == 3 && length > 0 && length <= palette)) {
            bad();
          }
          transparency = true;
        case 'gAMA':
          if (length != 4 || u32(start) == 0) bad();
        case 'IDAT':
          if (dataEnded || (color == 3 && palette == 0)) bad();
          hasData = true;
          if (prepare) compressed.add(Uint8List.sublistView(data, start, end));
        case 'IEND':
          if (length != 0 || !hasData || end + 4 != data.length) bad();
          output?.add(Uint8List.sublistView(data, offset, end + 4));
          final size = shape!;
          var expected = 0;
          final passes = interlace == 0
              ? [(0, 0, 1, 1)]
              : [
                  (0, 0, 8, 8),
                  (4, 0, 8, 8),
                  (0, 4, 4, 8),
                  (2, 0, 4, 4),
                  (0, 2, 2, 4),
                  (1, 0, 2, 2),
                  (0, 1, 1, 2),
                ];
          for (final p in passes) {
            if (size.width <= p.$1 || size.height <= p.$2) continue;
            final width = (size.width - p.$1 + p.$3 - 1) ~/ p.$3;
            final height = (size.height - p.$2 + p.$4 - 1) ~/ p.$4;
            expected += (((width * channels * bits + 7) ~/ 8) + 1) * height;
          }
          return ImageEnvelope(
            size,
            output?.takeBytes() ?? data,
            pngData: compressed,
            inflatedBytes: expected,
          );
        default:
          if (type.codeUnitAt(0) & 32 == 0) bad(); // Unknown critical chunk.
      }
      if (hasData && type != 'IDAT') dataEnded = true;
      if (const {'IHDR', 'PLTE', 'tRNS', 'gAMA', 'IDAT'}.contains(type)) {
        output?.add(Uint8List.sublistView(data, offset, end + 4));
      }
      offset = end + 4;
    }
    bad();
  }

  ImageEnvelope jpeg() {
    final output = prepare
        ? (BytesBuilder(copy: false)..add([255, 216]))
        : null;
    ImageShape? shape;
    var sections = 0, scans = 0, orientation = 1, components = 0;
    var offset = 2;
    while (offset < data.length) {
      if (++sections > ImageLimits.maxSections || data[offset] != 255) bad();
      final markerStart = offset;
      while (offset < data.length && data[offset] == 255) {
        offset++;
      }
      if (offset >= data.length) bad();
      final marker = data[offset++];
      if (marker == 217) {
        if (offset != data.length || shape == null || scans == 0) bad();
        output?.add([255, 217]);
        return ImageEnvelope(
          shape,
          output?.takeBytes() ?? data,
          orientation: orientation,
        );
      }
      if (offset + 2 > data.length) bad();
      final length = u16(offset), start = offset + 2, end = offset + length;
      if (length < 2 || end > data.length) bad();
      final app = marker >= 224 && marker <= 239;
      if (marker == 192 || marker == 193 || marker == 194) {
        if (shape != null || length < 8 || data[start] != 8) bad();
        shape = dimensions(u16(start + 3), u16(start + 1), 'image/jpeg');
        components = data[start + 5];
        if (!const {1, 3, 4}.contains(components) ||
            length != 8 + 3 * components) {
          bad();
        }
        final ids = <int>{};
        var blocks = 0;
        for (var i = 0; i < components; i++) {
          final position = start + 6 + i * 3;
          final h = data[position + 1] >> 4, v = data[position + 1] & 15;
          if (!ids.add(data[position]) ||
              h < 1 ||
              h > 4 ||
              v < 1 ||
              v > 4 ||
              data[position + 2] > 3) {
            bad();
          }
          blocks += h * v;
        }
        if (blocks > 10) bad();
      } else if (marker == 218) {
        if (shape == null || length < 6 || ++scans > 256) bad();
        final n = data[start];
        if (n < 1 || n > components || length != 6 + 2 * n) bad();
      } else if (!app &&
          marker != 254 &&
          marker != 196 &&
          marker != 219 &&
          marker != 221) {
        bad();
      }
      if (prepare && marker == 225) {
        orientation = _orientation(data, start, end) ?? orientation;
      }
      // Adobe's bounded color-transform marker affects pixels; all EXIF, ICC,
      // comments, thumbnails and other application metadata are excluded.
      if (marker == 238) {
        if (length != 14 ||
            String.fromCharCodes(data.sublist(start, start + 5)) != 'Adobe') {
          bad();
        }
      }
      if (!app && marker != 254 || marker == 238) {
        output?.add(Uint8List.sublistView(data, markerStart, end));
      }
      offset = end;
      if (marker != 218) continue;
      final entropyStart = offset;
      while (offset < data.length) {
        if (data[offset] != 255) {
          offset++;
          continue;
        }
        final beginning = offset;
        while (offset < data.length && data[offset] == 255) {
          offset++;
        }
        if (offset >= data.length) bad();
        final next = data[offset];
        if (next == 0 || next >= 208 && next <= 215) {
          offset++;
          continue;
        }
        output?.add(Uint8List.sublistView(data, entropyStart, beginning));
        offset = beginning;
        break;
      }
    }
    bad();
  }
}

int? _orientation(Uint8List bytes, int start, int end) {
  if (end - start < 14 ||
      String.fromCharCodes(bytes.sublist(start, start + 6)) !=
          'Exif\u0000\u0000') {
    return null;
  }
  final tiff = ByteData.sublistView(bytes, start + 6, end);
  final endian = tiff.getUint16(0) == 0x4949 ? Endian.little : Endian.big;
  if ((tiff.getUint16(0) != 0x4949 && tiff.getUint16(0) != 0x4d4d) ||
      tiff.getUint16(2, endian) != 42) {
    return null;
  }
  final offset = tiff.getUint32(4, endian);
  if (offset + 2 > tiff.lengthInBytes) return null;
  final count = tiff.getUint16(offset, endian);
  if (count > 1024 || offset + 2 + count * 12 > tiff.lengthInBytes) return null;
  for (var i = 0; i < count; i++) {
    final p = offset + 2 + i * 12;
    if (tiff.getUint16(p, endian) != 0x112 ||
        tiff.getUint16(p + 2, endian) != 3 ||
        tiff.getUint32(p + 4, endian) != 1) {
      continue;
    }
    final value = tiff.getUint16(p + 8, endian);
    return value >= 1 && value <= 8 ? value : null;
  }
  return null;
}
