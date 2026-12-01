import 'dart:convert';
import 'dart:typed_data';

import 'package:app/core/archive_crypto.dart';
import 'package:app/core/encoded_data.dart';
import 'package:app/core/record_crypto.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

class ObservedCrypto extends ArchiveCrypto {
  ObservedCrypto() : super(memoryPower: 12);
  final plainBuffers = <Uint8List>[];
  @override
  Future<Uint8List> openFixed(
    List<int> bytes,
    List<int> key, {
    List<int> aad = const [],
  }) async {
    final result = await super.openFixed(bytes, key, aad: aad);
    plainBuffers.add(result);
    return result;
  }
}

void main() {
  test(
    'fixed encryption borrows keys and returns no aliased plaintext',
    () async {
      final crypto = ArchiveCrypto(memoryPower: 12);
      final key = Uint8List.fromList(List.filled(32, 9));
      final plain = Uint8List.fromList([1, 2, 3]);
      final encrypted = await crypto.sealFixed(plain, key, 256);
      expect(key, List.filled(32, 9));
      expect(plain, [1, 2, 3]);
      expect(await crypto.openFixed(encrypted, key), [1, 2, 3]);
      expect(await crypto.openFixed(encrypted, key), [1, 2, 3]);
      expect(key, List.filled(32, 9));
    },
  );
  test(
    'record requires source endorsement and always clears owned plaintext',
    () async {
      final crypto = ObservedCrypto();
      final records = RecordCrypto(crypto, recordBytes: 8192);
      final pair = await crypto.exchange.newKeyPair();
      final private = Uint8List.fromList(await pair.extractPrivateKeyBytes());
      final code = encodeBytes((await pair.extractPublicKey()).bytes);
      final recipient = RecordRecipient(private, code);
      final key = crypto.bytes(32);
      final seed = crypto.bytes(32);
      try {
        final encoded = await records.seal(
          {'body': 'secret'},
          key,
          [code],
          2,
          seed,
          private,
        );
        final opened = (await records.open(encoded, recipient.pair, 2))!;
        expect(opened.content['body'], 'secret');
        expect(opened.authorCode, await crypto.authorCode(private));
        expect(
          crypto.plainBuffers.every((b) => b.every((v) => v == 0)),
          isTrue,
        );
        expect(await records.open(encoded, recipient.pair, 3), isNull);
        final plain = await crypto.openFixed(
          encoded.sublist(RecordCrypto.envelopeArea),
          key,
        );
        final json = jsonDecode(utf8.decode(plain)) as Map<String, dynamic>;
        plain.fillRange(0, plain.length, 0);
        json.remove('authorKey');
        json.remove('authorSignature');
        final obsolete = Uint8List.fromList([
          ...encoded.sublist(0, RecordCrypto.envelopeArea),
          ...await crypto.sealFixed(
            utf8.encode(jsonEncode(json)),
            key,
            8192 - RecordCrypto.envelopeArea,
          ),
        ]);
        expect(await records.open(obsolete, recipient.pair, 2), isNull);
        expect(
          crypto.plainBuffers.every((b) => b.every((v) => v == 0)),
          isTrue,
        );
      } finally {
        recipient.dispose();
        pair.destroy();
        private.fillRange(0, private.length, 0);
        key.fillRange(0, key.length, 0);
        seed.fillRange(0, seed.length, 0);
      }
    },
  );
  test(
    'low-order recipients and malformed frames do not create readable records',
    () async {
      final crypto = ArchiveCrypto(memoryPower: 12);
      final records = RecordCrypto(crypto, recordBytes: 8192);
      final pair = await crypto.exchange.newKeyPair();
      final private = Uint8List.fromList(await pair.extractPrivateKeyBytes());
      final key = crypto.bytes(32);
      final seed = crypto.bytes(32);
      try {
        await expectLater(
          records.seal(
            {},
            key,
            [encodeBytes(List.filled(32, 0))],
            0,
            seed,
            private,
          ),
          throwsA(isA<VaultException>()),
        );
        await expectLater(
          records.open([1], pair, 0),
          throwsA(isA<VaultException>()),
        );
        expect(await records.open(await records.empty(), pair, 0), isNull);
      } finally {
        pair.destroy();
        private.fillRange(0, private.length, 0);
        key.fillRange(0, key.length, 0);
        seed.fillRange(0, seed.length, 0);
      }
    },
  );
  test(
    'secret buffers have independent ownership and reject reuse after disposal',
    () {
      final input = Uint8List.fromList([1, 2, 3]);
      final owned = SecretBytes(input);
      final copy = owned.clone();
      input[0] = 9;
      owned.dispose();
      expect(() => owned.copyBytes(), throwsA(isA<VaultException>()));
      expect(copy.copyBytes(), [1, 2, 3]);
      copy.dispose();
    },
  );
}
