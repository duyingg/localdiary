import 'dart:io';
import 'dart:typed_data';

import 'vault_exception.dart';

Future<Uint8List> readExactFile(File file, int expected, String message) async {
  final input = await file.open();
  try {
    if (await input.length() != expected) throw VaultException(message);
    final bytes = Uint8List(expected);
    var position = 0;
    while (position < expected) {
      final count = await input.readInto(bytes, position, expected);
      if (count == 0) throw VaultException(message);
      position += count;
    }
    if ((await input.read(1)).isNotEmpty) throw VaultException(message);
    return bytes;
  } finally {
    await input.close();
  }
}

/// Enforces the bound on bytes actually read, even if the file grows or is
/// replaced after selection. The extra byte distinguishes exact-limit files.
Future<Uint8List> readBoundedFile(File file, {required int maxBytes}) async {
  if (maxBytes < 0) throw ArgumentError.value(maxBytes, 'maxBytes');
  final result = BytesBuilder(copy: false);
  await for (final chunk in file.openRead(0, maxBytes + 1)) {
    if (result.length + chunk.length > maxBytes) {
      throw const FormatException('文件超过允许的大小');
    }
    result.add(chunk);
  }
  return result.takeBytes();
}
