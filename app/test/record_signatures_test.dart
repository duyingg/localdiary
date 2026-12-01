import 'dart:typed_data';

import 'package:app/core/record_signatures.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List hex(String value) => Uint8List.fromList([
  for (var i = 0; i < value.length; i += 2)
    int.parse(value.substring(i, i + 2), radix: 16),
]);

// Public test vectors from RFC 8032 section 7.1. Expected signatures are not
// produced by the implementation under test.
const vectors = [
  (
    message: '',
    key: 'd75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a',
    signature:
        'e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e06522490155'
        '5fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b',
  ),
  (
    message: '72',
    key: '3d4017c3e843895a92b70aa74d1b7ebc9c982ccf2ec4968cc0cd55f12af4660c',
    signature:
        '92a009a9f0d4cab8720e820b5f642540a2b27b5416503f8fb3762223ebdb69da'
        '085ac1e43e15996e458f3613d0f11d8c387b2eaeb4302aeeb00d291612bb0c00',
  ),
  (
    message: 'af82',
    key: 'fc51cd8e6218a1a38da47ed00230f0580816ed13ba3303ac5deb911548908025',
    signature:
        '6291d657deec24024827e69c3abe01a30ce548a284743a445e3680d7db5ac3ac'
        '18ff9b538d16f290ae67f760984dc6594a7c15e9716ed28dc027beceea1ec40a',
  ),
];

// A permissive provider proves rejection belongs to the application's input
// boundary and does not depend on the selected platform's verification policy.
class PermissiveProvider extends Fake implements Ed25519 {
  int calls = 0;
  @override
  Future<bool> verify(List<int> message, {required Signature signature}) async {
    calls++;
    return true;
  }
}

void main() {
  for (var i = 0; i < vectors.length; i++) {
    final vector = vectors[i];
    test(
      'RFC 8032 vector ${i + 1} accepts only the authenticated message',
      () async {
        final policy = RecordSignatures(Ed25519());
        final message = hex(vector.message), key = hex(vector.key);
        final signature = hex(vector.signature);
        expect(
          await policy.verify(message, publicKey: key, signature: signature),
          isTrue,
        );
        expect(
          await policy.verify(
            [...message, 0],
            publicKey: key,
            signature: signature,
          ),
          isFalse,
        );
        signature[0] ^= 1;
        expect(
          await policy.verify(message, publicKey: key, signature: signature),
          isFalse,
        );
      },
    );
  }

  // libsodium ge25519_has_small_order: the eight torsion points, invalid sign
  // aliases, and noncanonical p/p+1 representations. Both A and R are checked.
  const points = [
    '0000000000000000000000000000000000000000000000000000000000000000',
    '0100000000000000000000000000000000000000000000000000000000000000',
    '26e8958fc2b227b045c3f489f2ef98f0d5dfac05d3c63339b13802886d53fc05',
    'c7176a703d4dd84fba3c0b760d10670f2a2053fa2c39ccc64ec7fd7792ac037a',
    'ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f',
    'edffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f',
    'eeffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f',
  ];
  for (var i = 0; i < points.length; i++) {
    for (final sign in [0, 0x80]) {
      test(
        'weak point $i sign $sign is rejected in public key and R before provider',
        () async {
          final point = hex(points[i])..[31] |= sign;
          final provider = PermissiveProvider();
          final policy = RecordSignatures(provider);
          final vector = vectors.first;
          expect(
            await policy.verify(
              [],
              publicKey: point,
              signature: hex(vector.signature),
            ),
            isFalse,
          );
          final signature = hex(vector.signature)..setRange(0, 32, point);
          expect(
            await policy.verify(
              [],
              publicKey: hex(vector.key),
              signature: signature,
            ),
            isFalse,
          );
          expect(provider.calls, 0);
        },
      );
    }
  }

  test(
    'noncanonical scalars and malformed byte inputs never reach provider',
    () async {
      final provider = PermissiveProvider();
      final policy = RecordSignatures(provider);
      final vector = vectors.first;
      final order = hex(
        'edd3f55c1a631258d69cf7a2def9de1400000000000000000000000000000010',
      );
      final orderPlusOne = Uint8List.fromList(order)..[0] += 1;
      for (final scalar in [
        order,
        orderPlusOne,
        Uint8List.fromList(List.filled(32, 255)),
      ]) {
        final signature = hex(vector.signature)..setRange(32, 64, scalar);
        expect(
          await policy.verify(
            [],
            publicKey: hex(vector.key),
            signature: signature,
          ),
          isFalse,
        );
      }
      for (final key in [
        <int>[],
        List.filled(31, 0),
        List.filled(33, 0),
        List.filled(32, -1),
        List.filled(32, 256),
      ]) {
        expect(
          await policy.verify(
            [],
            publicKey: key,
            signature: hex(vector.signature),
          ),
          isFalse,
        );
      }
      for (final signature in [
        <int>[],
        List.filled(63, 0),
        List.filled(65, 0),
        List.filled(64, -1),
        List.filled(64, 256),
      ]) {
        expect(
          await policy.verify(
            [],
            publicKey: hex(vector.key),
            signature: signature,
          ),
          isFalse,
        );
      }
      expect(provider.calls, 0);
    },
  );

  test(
    'normal encodings delegate the actual equation to the provider',
    () async {
      final provider = PermissiveProvider();
      final vector = vectors.first;
      expect(
        await RecordSignatures(provider).verify(
          [],
          publicKey: hex(vector.key),
          signature: hex(vector.signature),
        ),
        isTrue,
      );
      expect(provider.calls, 1);
    },
  );
}
