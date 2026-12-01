import 'dart:convert';
import 'dart:typed_data';

import 'package:app/core/archive_crypto.dart';
import 'package:app/core/encoded_data.dart';
import 'package:app/core/record_crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';

// Public mathematical constants, not private keys: A = identity, R = B, S = 1.
// This signature satisfies the unchecked verification equation for ANY message.
final _identity = Uint8List(32)..[0] = 1;
final _universal = Uint8List.fromList([
  0x58,
  ...List.filled(31, 0x66),
  1,
  ...List.filled(31, 0),
]);

void main() {
  late ArchiveCrypto crypto;
  late RecordCrypto records;
  late SimpleKeyPair recipient;
  late Uint8List private, key, seed, original;
  const index = 2;
  const recordBytes = 8192;

  setUp(() async {
    crypto = ArchiveCrypto(memoryPower: 12);
    records = RecordCrypto(crypto, recordBytes: recordBytes);
    recipient = await crypto.exchange.newKeyPair();
    private = Uint8List.fromList(await recipient.extractPrivateKeyBytes());
    key = crypto.bytes(32);
    seed = crypto.bytes(32);
    original = await records.seal(
      {'body': 'synthetic signed text'},
      key,
      [encodeBytes((await recipient.extractPublicKey()).bytes)],
      index,
      seed,
      private,
    );
  });
  tearDown(() {
    recipient.destroy();
    for (final value in [private, key, seed]) {
      value.fillRange(0, value.length, 0);
    }
  });

  Future<Map<String, dynamic>> payload() async {
    final plain = await crypto.openFixed(
      original.sublist(RecordCrypto.envelopeArea),
      key,
    );
    try {
      return jsonDecode(utf8.decode(plain)) as Map<String, dynamic>;
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
  }

  Future<Uint8List> reseal(Map<String, dynamic> payload) async {
    final plain = Uint8List.fromList(utf8.encode(jsonEncode(payload)));
    try {
      return Uint8List.fromList([
        ...original.sublist(0, RecordCrypto.envelopeArea),
        ...await crypto.sealFixed(
          plain,
          key,
          recordBytes - RecordCrypto.envelopeArea,
        ),
      ]);
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
  }

  test(
    'normally generated record and author signatures remain readable',
    () async {
      final opened = await records.open(original, recipient, index);
      expect(opened?.content['body'], 'synthetic signed text');
      expect(opened?.authorCode, await crypto.authorCode(private));
    },
  );

  test('record rejects a universally forgeable identity author key', () async {
    final forged = await payload();
    forged['authorKey'] = encodeBytes(_identity);
    forged['authorSignature'] = encodeBytes(_universal);
    expect(await records.open(await reseal(forged), recipient, index), isNull);
  });

  test(
    'valid author endorsement cannot admit a universally forgeable record key',
    () async {
      final forged = await payload();
      final authorSeed = await crypto.authorSeed(private);
      final author = await crypto.signature.newKeyPairFromSeed(authorSeed);
      try {
        final endorsement = await crypto.signature.sign([
          ...utf8.encode('sengmao-author-endorsement-v1'),
          ...((ByteData(4)..setUint32(0, index)).buffer.asUint8List()),
          ..._identity,
        ], keyPair: author);
        forged['signingKey'] = encodeBytes(_identity);
        forged['signature'] = encodeBytes(_universal);
        forged['authorSignature'] = encodeBytes(endorsement.bytes);
        for (final body in [
          'first forged content',
          'changed without another signature',
        ]) {
          forged['contentJson'] = jsonEncode({'body': body});
          expect(
            await records.open(await reseal(forged), recipient, index),
            isNull,
          );
        }
      } finally {
        author.destroy();
        authorSeed.fillRange(0, authorSeed.length, 0);
      }
    },
  );
}
