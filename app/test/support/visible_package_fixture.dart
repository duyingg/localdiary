import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:app/core/archive_crypto.dart';
import 'package:app/core/visible_package_codec.dart';

/// Independently frames authenticated hostile payloads for semantic validation.
/// Production encoding accepts only validated immutable DiaryEntry values.
Future<Uint8List> visibleFixture(
  List<Map<String, dynamic>> entries,
  String password, {
  Uint8List? raw,
  int memoryPower = 12,
}) async {
  final crypto = ArchiveCrypto(memoryPower: memoryPower);
  final header = Uint8List(64);
  header.setRange(0, 8, ascii.encode('SMAVP004'));
  header.setRange(8, 24, crypto.bytes(16));
  ByteData.sublistView(header)
    ..setUint32(24, memoryPower)
    ..setUint32(28, VisiblePackageCodec.chunkBytes);
  final key = await crypto.derive(password, header.sublist(8, 24));
  final builder = BytesBuilder();
  void number(int n) =>
      builder.add(Uint8List(4)..buffer.asByteData().setUint32(0, n));
  number(entries.length);
  for (final entry in entries) {
    final bytes = utf8.encode(jsonEncode(entry));
    number(bytes.length);
    builder.add(bytes);
  }
  final plain = raw ?? builder.takeBytes();
  final output = BytesBuilder()..add(header);
  final domain = ascii.encode('sengmao-visible-package-v4');
  Uint8List aad(int i, int count) {
    final b = Uint8List(domain.length + 72);
    b.setRange(0, domain.length, domain);
    b.setRange(domain.length, domain.length + 64, header);
    ByteData.sublistView(b)
      ..setUint32(b.length - 8, i)
      ..setUint32(b.length - 4, count);
    return b;
  }

  var index = 0;
  try {
    for (
      var start = 0;
      start < plain.length;
      start += VisiblePackageCodec.chunkBytes
    ) {
      final end = min(start + VisiblePackageCodec.chunkBytes, plain.length);
      output.add(
        await crypto.encrypt(
          Uint8List.sublistView(plain, start, end),
          key,
          aad: aad(index++, end - start),
        ),
      );
    }
    output.add(await crypto.encrypt(const [], key, aad: aad(index, 0)));
    return output.takeBytes();
  } finally {
    key.fillRange(0, key.length, 0);
    plain.fillRange(0, plain.length, 0);
  }
}
