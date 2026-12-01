import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/helpers.dart' show fillBytesWithSecureRandom;

import 'credential_input.dart';
import 'encoded_data.dart';
import 'key_derivation.dart';
import 'space_context.dart';
import 'vault_exception.dart';

/// Cipher/KDF operations with no filesystem, session, or metadata ownership.
class ArchiveCrypto {
  ArchiveCrypto({required this.memoryPower, KeyDerivationQueue? derivations})
    : derivationQueue = derivations ?? KeyDerivationQueue.shared {
    if (memoryPower < 12 || memoryPower > 20) throw ArgumentError('KDF 内存参数无效');
  }
  final int memoryPower;
  final KeyDerivationQueue derivationQueue;
  static const nonceBytes = 12;
  static const macBytes = 16;
  static const tagBytes = 16;
  static const spaceKeySaltBytes = 32;
  static const overhead = nonceBytes + macBytes;
  final random = Random.secure();
  final cipher = AesGcm.with256bits();
  final exchange = X25519();
  final signature = Ed25519();
  final _spaceKdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);

  Uint8List bytes(int count) {
    final result = Uint8List(count);
    // Keep the system CSPRNG; the existing helper reads four bytes per call.
    fillBytesWithSecureRandom(result, random: random);
    return result;
  }

  Future<Uint8List> derive(
    String password,
    List<int> salt, {
    void Function()? ensureCurrent,
  }) async => derivationQueue.derive(
    CredentialInput.password(password),
    salt,
    memoryPower: memoryPower,
    ensureCurrent: ensureCurrent,
  );

  Future<Uint8List> tag(List<int> bytes) async {
    final key = SecretKeyData(
      Uint8List.fromList(bytes),
      overwriteWhenDestroyed: true,
    );
    try {
      final mac = await Hmac.sha256().calculateMac(
        utf8.encode('sengmao-space-locator-v2'),
        secretKey: key,
      );
      return Uint8List.fromList(mac.bytes.sublist(0, tagBytes));
    } finally {
      key.destroy();
    }
  }

  // Public bootstrap material for a daily-only archive. It must never wrap an
  // active private space, and all reservations must be replaced on activation.
  Future<Uint8List> pendingCreationRoot(List<int> archiveId) async =>
      Uint8List.fromList(
        (await Sha256().hash([
          ...ascii.encode('sengmao-daily-only-bootstrap-v1'),
          ...archiveId,
        ])).bytes,
      );

  /// Separate credentials for allocation, never an active-space login key.
  Future<Uint8List> creationRoot(
    String password,
    List<int> archiveId, {
    void Function()? ensureCurrent,
  }) => derivationQueue.derive(
    jsonEncode([
      'sengmao-creation-credential-v1',
      CredentialInput.password(password, creating: true),
    ]),
    archiveId,
    memoryPower: memoryPower,
    ensureCurrent: ensureCurrent,
  );

  /// Per-position keys prevent equal locator tags from revealing reservations.
  Future<Uint8List> creationSlotKey(
    List<int> root,
    SpaceContext context,
  ) async {
    final master = SecretKeyData(
      Uint8List.fromList(root),
      overwriteWhenDestroyed: true,
    );
    SecretKey? key;
    try {
      key = await _spaceKdf.deriveKey(
        secretKey: master,
        nonce: context.archiveId,
        info: [...ascii.encode('sengmao-create-slot-v1'), ...context.aad],
      );
      return Uint8List.fromList(await key.extractBytes());
    } finally {
      key?.destroy();
      master.destroy();
    }
  }

  Future<Uint8List> encrypt(
    List<int> plain,
    List<int> keyBytes, {
    List<int> aad = const [],
  }) async {
    final key = SecretKeyData(
      Uint8List.fromList(keyBytes),
      overwriteWhenDestroyed: true,
    );
    try {
      final box = await cipher.encrypt(
        plain,
        secretKey: key,
        nonce: bytes(nonceBytes),
        aad: aad,
      );
      final result = Uint8List(overhead + box.cipherText.length);
      result.setRange(0, nonceBytes, box.nonce);
      result.setRange(nonceBytes, overhead, box.mac.bytes);
      result.setRange(overhead, result.length, box.cipherText);
      return result;
    } finally {
      key.destroy();
    }
  }

  Future<Uint8List> decrypt(
    List<int> encoded,
    List<int> keyBytes, {
    List<int> aad = const [],
  }) async {
    if (encoded.length < overhead) throw VaultException('密文格式无效');
    final key = SecretKeyData(
      Uint8List.fromList(keyBytes),
      overwriteWhenDestroyed: true,
    );
    try {
      final view = encoded is Uint8List ? encoded : Uint8List.fromList(encoded);
      final plain = await cipher.decrypt(
        SecretBox(
          Uint8List.sublistView(view, overhead),
          nonce: encoded.sublist(0, nonceBytes),
          mac: Mac(encoded.sublist(nonceBytes, overhead)),
        ),
        secretKey: key,
        aad: aad,
      );
      return plain is Uint8List ? plain : Uint8List.fromList(plain);
    } finally {
      key.destroy();
    }
  }

  Future<Uint8List> sealFixed(
    List<int> value,
    List<int> key,
    int encodedBytes, {
    List<int> aad = const [],
  }) async {
    final plainSize = encodedBytes - overhead;
    if (plainSize < 4 || value.length > plainSize - 4) {
      throw VaultException('档案空间容量不足');
    }
    final plain = bytes(plainSize);
    try {
      ByteData.sublistView(plain).setUint32(0, value.length);
      plain.setRange(4, value.length + 4, value);
      return await encrypt(plain, key, aad: aad);
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
  }

  Future<Uint8List> openFixed(
    List<int> encoded,
    List<int> key, {
    List<int> aad = const [],
  }) async {
    final plain = await decrypt(encoded, key, aad: aad);
    try {
      if (plain.length < 4) throw VaultException('档案数据已损坏');
      final length = ByteData.sublistView(plain).getUint32(0);
      if (length > plain.length - 4) throw VaultException('档案数据已损坏');
      return Uint8List.fromList(Uint8List.sublistView(plain, 4, 4 + length));
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
  }

  // Fixed framing for all positions, including public and unused positions.
  // Absence of recovery is random padding, not a visible enabled flag.
  static const wrappedRootBytes = overhead + 32;
  static const spaceHeaderBytes =
      tagBytes + spaceKeySaltBytes + 2 * wrappedRootBytes;

  List<int> _spaceAad(
    SpaceContext context,
    String purpose, [
    List<int> extra = const [],
  ]) => [
    ...ascii.encode('sengmao-space-v5-$purpose'),
    ...context.aad,
    ...extra,
  ];

  Future<Uint8List> sealSpace(
    Map<String, dynamic> value,
    List<int> key,
    SpaceContext context,
  ) async {
    final plain = utf8.encode(jsonEncode(value));
    final root = bytes(32);
    Uint8List? loginKey;
    Uint8List? recoveryKey;
    Uint8List? recoveryWrappingKey;
    try {
      final salt = bytes(spaceKeySaltBytes);
      loginKey = await _spaceKey(key, salt, context);
      final login = await encrypt(
        root,
        loginKey,
        aad: _spaceAad(context, 'login', salt),
      );
      Uint8List recovery;
      if (value['recoveryKey'] == null) {
        recovery = bytes(wrappedRootBytes);
      } else {
        recoveryKey = decodeFixed(value['recoveryKey'], 32);
        recoveryWrappingKey = await _spaceKey(
          recoveryKey,
          salt,
          context,
          purpose: 'recovery',
        );
        recovery = await encrypt(
          root,
          recoveryWrappingKey,
          aad: _spaceAad(context, 'recovery', salt),
        );
      }
      final header = Uint8List.fromList([
        ...await tag(key),
        ...salt,
        ...login,
        ...recovery,
      ]);
      final body = await sealFixed(
        plain,
        root,
        context.spaceBytes - spaceHeaderBytes,
        aad: _spaceAad(context, 'body', header),
      );
      return Uint8List.fromList([...header, ...body]);
    } finally {
      root.fillRange(0, root.length, 0);
      loginKey?.fillRange(0, loginKey.length, 0);
      recoveryKey?.fillRange(0, recoveryKey.length, 0);
      recoveryWrappingKey?.fillRange(0, recoveryWrappingKey.length, 0);
      plain.fillRange(0, plain.length, 0);
    }
  }

  Future<Map<String, dynamic>> openSpace(
    List<int> value,
    List<int> key,
    SpaceContext context,
  ) async {
    if (value.length != context.spaceBytes) throw VaultException('空间密文长度无效');
    final salt = value.sublist(tagBytes, tagBytes + spaceKeySaltBytes);
    final loginKey = await _spaceKey(key, salt, context);
    Uint8List? root;
    try {
      root = await decrypt(
        value.sublist(48, 48 + wrappedRootBytes),
        loginKey,
        aad: _spaceAad(context, 'login', salt),
      );
      return await _openSpaceBody(value, root, context);
    } finally {
      root?.fillRange(0, root.length, 0);
      loginKey.fillRange(0, loginKey.length, 0);
    }
  }

  Future<Map<String, dynamic>> openSpaceWithRecovery(
    List<int> value,
    List<int> recoveryKey,
    SpaceContext context,
  ) async {
    if (value.length != context.spaceBytes || recoveryKey.length != 32) {
      throw VaultException('恢复授权无效');
    }
    final salt = value.sublist(tagBytes, tagBytes + spaceKeySaltBytes);
    final wrappingKey = await _spaceKey(
      recoveryKey,
      salt,
      context,
      purpose: 'recovery',
    );
    Uint8List? root;
    Uint8List? expected;
    try {
      root = await decrypt(
        value.sublist(48 + wrappedRootBytes, spaceHeaderBytes),
        wrappingKey,
        aad: _spaceAad(context, 'recovery', salt),
      );
      final result = await _openSpaceBody(value, root, context);
      expected = decodeFixed(result['recoveryKey'], 32);
      if (!sameBytes(expected, recoveryKey)) throw VaultException('恢复授权不匹配');
      return result;
    } finally {
      root?.fillRange(0, root.length, 0);
      wrappingKey.fillRange(0, wrappingKey.length, 0);
      expected?.fillRange(0, expected.length, 0);
    }
  }

  Future<Map<String, dynamic>> _openSpaceBody(
    List<int> value,
    List<int> root,
    SpaceContext context,
  ) async {
    if (root.length != 32) throw VaultException('空间密钥长度无效');
    final plain = await openFixed(
      value.sublist(spaceHeaderBytes),
      root,
      aad: _spaceAad(context, 'body', value.sublist(0, spaceHeaderBytes)),
    );
    try {
      return dataMap(jsonDecode(utf8.decode(plain)));
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
  }

  Future<Uint8List> _spaceKey(
    List<int> key,
    List<int> salt,
    SpaceContext context, {
    String purpose = 'login',
  }) async {
    if (key.length != 32 || key.any((value) => value < 0 || value > 255)) {
      throw ArgumentError('空间主密钥无效');
    }
    final master = SecretKeyData(
      Uint8List.fromList(key),
      overwriteWhenDestroyed: true,
    );
    SecretKey? derived;
    try {
      derived = await _spaceKdf.deriveKey(
        secretKey: master,
        nonce: salt,
        info: [
          ...ascii.encode('sengmao-space-$purpose-key-v5'),
          ...context.aad,
        ],
      );
      return Uint8List.fromList(await derived.extractBytes());
    } finally {
      derived?.destroy();
      master.destroy();
    }
  }

  Future<Uint8List> authorSeed(List<int> privateKey) async {
    final domain = utf8.encode('sengmao-author-identity-v1');
    final input = Uint8List(domain.length + privateKey.length)
      ..setRange(0, domain.length, domain)
      ..setRange(domain.length, domain.length + privateKey.length, privateKey);
    try {
      return Uint8List.fromList((await Sha256().hash(input)).bytes);
    } finally {
      input.fillRange(0, input.length, 0);
    }
  }

  Future<String> signingCode(List<int> seed) async {
    final pair = await signature.newKeyPairFromSeed(seed);
    try {
      return encodeBytes((await pair.extractPublicKey()).bytes);
    } finally {
      pair.destroy();
    }
  }

  Future<String> authorCode(List<int> privateKey) async {
    final seed = await authorSeed(privateKey);
    try {
      return await signingCode(seed);
    } finally {
      seed.fillRange(0, seed.length, 0);
    }
  }

  Future<bool> validPair(List<int> privateKey, String publicKey) async {
    final pair = await exchange.newKeyPairFromSeed(privateKey);
    try {
      return encodeBytes((await pair.extractPublicKey()).bytes) == publicKey;
    } finally {
      pair.destroy();
    }
  }

  Future<Uint8List> sealPackage(
    Map<String, dynamic> payload,
    String password,
    String purpose, {
    void Function()? ensureCurrent,
  }) async {
    ensureCurrent?.call();
    final material = CredentialInput.material(password);
    if (material.runes.length < 12) {
      throw VaultException('独立密码至少 12 个字符');
    }
    final salt = bytes(16);
    final plain = utf8.encode(jsonEncode(payload));
    Uint8List? key;
    try {
      if (plain.length > 128 * 1024 * 1024 - 44) {
        throw VaultException('资料包超过允许的大小');
      }
      key = await derivationQueue.derive(
        material,
        salt,
        memoryPower: memoryPower,
        ensureCurrent: ensureCurrent,
      );
      ensureCurrent?.call();
      final sealed = await encrypt(plain, key, aad: utf8.encode(purpose));
      ensureCurrent?.call();
      final result = Uint8List(16 + sealed.length)..setRange(0, 16, salt);
      result.setRange(16, result.length, sealed);
      return result;
    } finally {
      key?.fillRange(0, key.length, 0);
      plain.fillRange(0, plain.length, 0);
    }
  }

  Future<Map<String, dynamic>> openPackage(
    List<int> bytes,
    String password,
    String purpose, {
    void Function()? ensureCurrent,
  }) async {
    ensureCurrent?.call();
    final material = CredentialInput.material(password);
    if (bytes.length < 44 || bytes.length > 128 * 1024 * 1024) {
      throw VaultException('资料包格式无效');
    }
    final key = await derivationQueue.derive(
      material,
      bytes.sublist(0, 16),
      memoryPower: memoryPower,
      ensureCurrent: ensureCurrent,
    );
    Uint8List? plain;
    try {
      ensureCurrent?.call();
      final view = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
      plain = await decrypt(
        Uint8List.sublistView(view, 16),
        key,
        aad: utf8.encode(purpose),
      );
      ensureCurrent?.call();
      return dataMap(jsonDecode(utf8.decode(plain)));
    } on SecretBoxAuthenticationError {
      throw VaultException('口令错误或文件损坏');
    } on FormatException {
      throw VaultException('口令错误或文件损坏');
    } finally {
      key.fillRange(0, key.length, 0);
      plain?.fillRange(0, plain.length, 0);
    }
  }
}
