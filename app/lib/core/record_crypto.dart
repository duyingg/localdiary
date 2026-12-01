import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'archive_crypto.dart';
import 'encoded_data.dart';
import 'record_signatures.dart';
import 'vault_exception.dart';

class RecordRecipient {
  RecordRecipient._(this._bytes, this.pair);
  factory RecordRecipient(List<int> privateKey, String publicKey) {
    final bytes = Uint8List.fromList(privateKey);
    try {
      return RecordRecipient._(
        bytes,
        SimpleKeyPairData(
          bytes,
          publicKey: SimplePublicKey(
            decodeFixed(publicKey, 32),
            type: KeyPairType.x25519,
          ),
          type: KeyPairType.x25519,
        ),
      );
    } catch (_) {
      bytes.fillRange(0, bytes.length, 0);
      rethrow;
    }
  }
  final Uint8List _bytes;
  final SimpleKeyPairData pair;
  void dispose() {
    _bytes.fillRange(0, _bytes.length, 0);
    pair.destroy();
  }
}

class OpenedRecord {
  const OpenedRecord(this.content, this.signingCode, this.authorCode);
  final Map<String, dynamic> content;
  final String signingCode;
  final String authorCode;
}

/// Per-record envelopes and both signatures. Content keys never escape open().
class RecordCrypto {
  RecordCrypto(this.crypto, {required this.recordBytes});
  final ArchiveCrypto crypto;
  final int recordBytes;
  static const envelopeCount = 8;
  static const envelopeBytes = 92;
  static const envelopeArea = envelopeBytes * envelopeCount;
  static const marker = 'sengmao-independent-v3';
  final _hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
  late final _signatures = RecordSignatures(crypto.signature);

  Future<void> verifyOwner(
    OpenedRecord record,
    List<int> signingSeed,
    String author,
  ) async {
    if (await crypto.signingCode(signingSeed) != record.signingCode ||
        record.authorCode != author) {
      throw VaultException('记录管理密钥或来源身份不匹配');
    }
  }

  Future<Uint8List> empty() async {
    final result = crypto.bytes(recordBytes);
    for (var i = 0; i < envelopeCount; i++) {
      final pair = await crypto.exchange.newKeyPair();
      try {
        result.setRange(
          i * envelopeBytes,
          i * envelopeBytes + 32,
          (await pair.extractPublicKey()).bytes,
        );
      } finally {
        pair.destroy();
      }
    }
    return result;
  }

  Future<void> _contributory(SecretKey key) async {
    final bytes = await key.extractBytes();
    var combined = 0;
    for (final value in bytes) {
      combined |= value;
    }
    if (combined == 0) throw VaultException('共享码无效');
  }

  Future<Uint8List> _envelope(List<int> recipient, List<int> contentKey) async {
    final pair = await crypto.exchange.newKeyPair();
    SecretKey? shared;
    SecretKey? wrapping;
    try {
      final public = await pair.extractPublicKey();
      shared = await crypto.exchange.sharedSecretKey(
        keyPair: pair,
        remotePublicKey: SimplePublicKey(recipient, type: KeyPairType.x25519),
      );
      await _contributory(shared);
      final nonce = crypto.bytes(ArchiveCrypto.nonceBytes);
      wrapping = await _hkdf.deriveKey(
        secretKey: shared,
        nonce: nonce,
        info: utf8.encode('sengmao-record-envelope-v2'),
      );
      final box = await crypto.cipher.encrypt(
        contentKey,
        secretKey: wrapping,
        nonce: nonce,
      );
      return Uint8List.fromList([
        ...public.bytes,
        ...nonce,
        ...box.mac.bytes,
        ...box.cipherText,
      ]);
    } finally {
      wrapping?.destroy();
      shared?.destroy();
      pair.destroy();
    }
  }

  Future<Uint8List?> _unwrap(List<int> envelope, SimpleKeyPair pair) async {
    SecretKey? shared;
    SecretKey? wrapping;
    Uint8List? plain;
    var transferred = false;
    try {
      final nonce = envelope.sublist(32, 44);
      shared = await crypto.exchange.sharedSecretKey(
        keyPair: pair,
        remotePublicKey: SimplePublicKey(
          envelope.sublist(0, 32),
          type: KeyPairType.x25519,
        ),
      );
      await _contributory(shared);
      wrapping = await _hkdf.deriveKey(
        secretKey: shared,
        nonce: nonce,
        info: utf8.encode('sengmao-record-envelope-v2'),
      );
      final decoded = await crypto.cipher.decrypt(
        SecretBox(
          envelope.sublist(60),
          nonce: nonce,
          mac: Mac(envelope.sublist(44, 60)),
        ),
        secretKey: wrapping,
      );
      plain = decoded is Uint8List ? decoded : Uint8List.fromList(decoded);
      if (plain.length != 32) throw VaultException('内容密钥长度无效');
      transferred = true;
      return plain;
    } on SecretBoxAuthenticationError {
      return null;
    } on VaultException {
      return null;
    } on ArgumentError {
      return null;
    } finally {
      if (!transferred) plain?.fillRange(0, plain.length, 0);
      wrapping?.destroy();
      shared?.destroy();
    }
  }

  // The signature preimage contains the record plaintext. Its caller owns and
  // clears the returned bytes after the asynchronous sign/verify finishes.
  Uint8List _signedMessage(int index, List<int> envelopes, String json) {
    final domain = utf8.encode('sengmao-signed-record-v2');
    final content = utf8.encode(json);
    try {
      final offset = domain.length + 4;
      final result = Uint8List(offset + envelopes.length + content.length)
        ..setRange(0, domain.length, domain)
        ..setRange(offset, offset + envelopes.length, envelopes)
        ..setRange(
          offset + envelopes.length,
          offset + envelopes.length + content.length,
          content,
        );
      ByteData.sublistView(result).setUint32(domain.length, index);
      return result;
    } finally {
      content.fillRange(0, content.length, 0);
    }
  }

  List<int> _endorsement(int index, List<int> signingCode) => [
    ...utf8.encode('sengmao-author-endorsement-v1'),
    ...((ByteData(4)..setUint32(0, index)).buffer.asUint8List()),
    ...signingCode,
  ];

  void _requireIndex(int index) {
    if (index < 0 || index > 0xffffffff) throw VaultException('记录位置无效');
  }

  Future<Uint8List> seal(
    Map<String, dynamic> content,
    List<int> key,
    List<String> recipients,
    int index,
    List<int> signingSeed,
    List<int> authorPrivate,
  ) async {
    _requireIndex(index);
    if (recipients.isEmpty ||
        recipients.length > envelopeCount ||
        recipients.toSet().length != recipients.length) {
      throw VaultException('每篇记录需授权 1～$envelopeCount 个不同空间');
    }
    final codes = recipients.map((code) => decodeFixed(code, 32)).toList();
    while (codes.length < envelopeCount) {
      final fake = await crypto.exchange.newKeyPair();
      try {
        codes.add(Uint8List.fromList((await fake.extractPublicKey()).bytes));
      } finally {
        fake.destroy();
      }
    }
    codes.shuffle(crypto.random);
    final envelopes = <int>[];
    for (final code in codes) {
      envelopes.addAll(await _envelope(code, key));
    }
    final authorSeed = await crypto.authorSeed(authorPrivate);
    SimpleKeyPair? signer;
    SimpleKeyPair? author;
    Uint8List? plain;
    Uint8List? message;
    try {
      signer = await crypto.signature.newKeyPairFromSeed(signingSeed);
      final contentJson = jsonEncode(content);
      message = _signedMessage(index, envelopes, contentJson);
      final signature = await crypto.signature.sign(message, keyPair: signer);
      author = await crypto.signature.newKeyPairFromSeed(authorSeed);
      final signingKey = (signature.publicKey as SimplePublicKey).bytes;
      final endorsement = await crypto.signature.sign(
        _endorsement(index, signingKey),
        keyPair: author,
      );
      plain = utf8.encode(
        jsonEncode({
          'marker': marker,
          'contentJson': contentJson,
          'signingKey': encodeBytes(signingKey),
          'signature': encodeBytes(signature.bytes),
          'authorKey': encodeBytes(
            (endorsement.publicKey as SimplePublicKey).bytes,
          ),
          'authorSignature': encodeBytes(endorsement.bytes),
        }),
      );
      return Uint8List.fromList([
        ...envelopes,
        ...await crypto.sealFixed(plain, key, recordBytes - envelopeArea),
      ]);
    } finally {
      message?.fillRange(0, message.length, 0);
      plain?.fillRange(0, plain.length, 0);
      author?.destroy();
      signer?.destroy();
      authorSeed.fillRange(0, authorSeed.length, 0);
    }
  }

  Future<OpenedRecord?> open(
    List<int> bytes,
    SimpleKeyPair pair,
    int index,
  ) async {
    _requireIndex(index);
    if (bytes.length != recordBytes) throw VaultException('记录槽长度无效');
    for (var i = 0; i < envelopeCount; i++) {
      final key = await _unwrap(
        bytes.sublist(i * envelopeBytes, (i + 1) * envelopeBytes),
        pair,
      );
      if (key == null) continue;
      Uint8List? plain;
      Uint8List? message;
      try {
        plain = await crypto.openFixed(bytes.sublist(envelopeArea), key);
        final parsed = dataMap(jsonDecode(utf8.decode(plain)));
        dataKeys(parsed, {
          'marker',
          'contentJson',
          'signingKey',
          'signature',
          'authorKey',
          'authorSignature',
        });
        if (parsed['marker'] != marker) throw VaultException('记录格式不受支持');
        final contentJson = dataString(parsed['contentJson'], max: recordBytes);
        final signingKey = decodeFixed(parsed['signingKey'], 32);
        final authorKey = decodeFixed(parsed['authorKey'], 32);
        message = _signedMessage(
          index,
          bytes.sublist(0, envelopeArea),
          contentJson,
        );
        if (!await _signatures.verify(
              message,
              publicKey: signingKey,
              signature: decodeFixed(parsed['signature'], 64),
            ) ||
            !await _signatures.verify(
              _endorsement(index, signingKey),
              publicKey: authorKey,
              signature: decodeFixed(parsed['authorSignature'], 64),
            )) {
          throw VaultException('记录或来源签名无效');
        }
        return OpenedRecord(
          dataMap(jsonDecode(contentJson)),
          encodeBytes(signingKey),
          encodeBytes(authorKey),
        );
      } on SecretBoxAuthenticationError {
        return null;
      } on VaultException {
        return null;
      } on FormatException {
        return null;
      } on ArgumentError {
        return null;
      } finally {
        message?.fillRange(0, message.length, 0);
        plain?.fillRange(0, plain.length, 0);
        key.fillRange(0, key.length, 0);
      }
    }
    return null;
  }
}
