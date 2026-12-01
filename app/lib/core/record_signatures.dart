import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// Application admission policy for both record and author signatures.
/// Mathematical verification alone can accept universally forgeable signatures
/// under small-order keys (in particular the Edwards identity). Reject these
/// encodings before delegating the curve equation to the existing library.
///
/// This performs no secret-key arithmetic and is not a subgroup-membership or
/// constant-time implementation. Only public encodings are inspected here.
class RecordSignatures {
  RecordSignatures(this.algorithm);
  final Ed25519 algorithm;

  // RFC 8032: canonical y < 2^255 - 19 and signature scalar S < L.
  static final _fieldPrime = _hex(
    'edffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f',
  );
  static final _scalarOrder = _hex(
    'edd3f55c1a631258d69cf7a2def9de1400000000000000000000000000000010',
  );

  // The five y coordinates of all eight small-order Edwards25519 points.
  // Both sign bits are rejected, including the invalid x=0 sign aliases.
  // Constants cross-checked against libsodium 1.0.18:
  // src/libsodium/crypto_core/ed25519/ref10/ed25519_ref10.c,
  // ge25519_has_small_order. The p/p+1 aliases fail the canonical bound below.
  static final _smallOrderY = [
    Uint8List(32),
    Uint8List(32)..[0] = 1,
    _hex('26e8958fc2b227b045c3f489f2ef98f0d5dfac05d3c63339b13802886d53fc05'),
    _hex('c7176a703d4dd84fba3c0b760d10670f2a2053fa2c39ccc64ec7fd7792ac037a'),
    _hex('ecffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff7f'),
  ];

  Future<bool> verify(
    List<int> message, {
    required List<int> publicKey,
    required List<int> signature,
  }) async {
    if (publicKey.length != 32 ||
        signature.length != 64 ||
        publicKey.any((v) => v < 0 || v > 255) ||
        signature.any((v) => v < 0 || v > 255)) {
      return false;
    }
    // Freeze the small public inputs before the first asynchronous boundary.
    final key = Uint8List.fromList(publicKey);
    final bytes = Uint8List.fromList(signature);
    if (!_pointAllowed(key) ||
        !_pointAllowed(Uint8List.sublistView(bytes, 0, 32)) ||
        !_lessThan(Uint8List.sublistView(bytes, 32), _scalarOrder)) {
      return false;
    }
    return algorithm.verify(
      message,
      signature: Signature(
        bytes,
        publicKey: SimplePublicKey(key, type: KeyPairType.ed25519),
      ),
    );
  }

  static bool _pointAllowed(Uint8List point) {
    final y = Uint8List.fromList(point)..[31] &= 0x7f;
    if (!_lessThan(y, _fieldPrime)) return false;
    for (final forbidden in _smallOrderY) {
      var difference = 0;
      for (var i = 0; i < 32; i++) {
        difference |= y[i] ^ forbidden[i];
      }
      if (difference == 0) return false;
    }
    return true;
  }

  static bool _lessThan(Uint8List value, Uint8List limit) {
    for (var i = 31; i >= 0; i--) {
      if (value[i] != limit[i]) return value[i] < limit[i];
    }
    return false;
  }

  static Uint8List _hex(String value) => Uint8List.fromList([
    for (var i = 0; i < value.length; i += 2)
      int.parse(value.substring(i, i + 2), radix: 16),
  ]);
}
