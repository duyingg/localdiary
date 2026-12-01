import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:app/core/deniable_store.dart';
import 'package:argon2/argon2.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'worker KDF preserves v3 locator and NFC password compatibility',
    () async {
      final dir = await Directory.systemTemp.createTemp('kdf_compat_');
      addTearDown(() => dir.delete(recursive: true));
      final store = DeniableStore(
        File('${dir.path}/diary.spaces'),
        memoryPower: 12,

        spaceSlots: 4,
        recordSlots: 8,
        spaceBytes: 4096,
        recordBytes: 8192,
      );
      const decomposed = 'cafe\u0301-independent-password-123456';
      const normalized = 'caf\u00e9-independent-password-123456';
      await store.initialize(
        creationPassword: 'synthetic-creation-credential-v5',
        initialPassword: decomposed,
      );
      final session = (await store.open(normalized))!;
      final bytes = await store.file.readAsBytes();
      // Independently apply the pre-worker v3 KDF contract to the stored salt.
      final generator = Argon2BytesGenerator()
        ..init(
          Argon2Parameters(
            Argon2Parameters.ARGON2_id,
            Uint8List.sublistView(bytes, 0, 16),
            version: Argon2Parameters.ARGON2_VERSION_13,
            iterations: 3,
            memoryPowerOf2: 12,
          ),
        );
      final key = Uint8List(32);
      generator.generateBytes(
        Uint8List.fromList(utf8.encode(normalized)),
        key,
        0,
        32,
      );
      final mac = await Hmac.sha256().calculateMac(
        utf8.encode('sengmao-space-locator-v2'),
        secretKey: SecretKey(key),
      );
      final offset = 16 + session.slot * store.spaceBytes;
      expect(bytes.sublist(offset, offset + 16), mac.bytes.sublist(0, 16));
      session.dispose();
      key.fillRange(0, key.length, 0);
    },
  );
}
