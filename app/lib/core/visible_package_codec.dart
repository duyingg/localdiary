import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'archive_crypto.dart';
import 'credential_input.dart';
import 'diary_entry.dart';
import 'vault_exception.dart';
import 'visible_package.dart';

typedef PackageRead = Future<Uint8List> Function(int offset, int count);

/// Consume before returning; retained bytes must be copied.
typedef PackageWrite = Future<void> Function(Uint8List bytes);

/// Structurally checked, immutable public framing, not yet authenticated.
/// Body blocks and the final tag authenticate these exact header bytes.
class VisiblePackageHeader {
  VisiblePackageHeader._(
    this.bytes,
    this.fileBytes,
    this.blocks,
    this.lastPlain,
  );
  final Uint8List bytes;
  final int fileBytes, blocks, lastPlain;
  int get memoryPower => ByteData.sublistView(bytes).getUint32(24);
  Uint8List get salt => Uint8List.sublistView(bytes, 8, 24);
}

/// Current format only: fixed-size authenticated ciphertext blocks enclose a
/// framed stream of records. Counts and record boundaries remain encrypted.
/// No decoded package escapes until the mandatory final tag is authenticated.
class VisiblePackageCodec {
  VisiblePackageCodec(this.crypto, {required this.maxEntryBytes}) {
    if (maxEntryBytes <= 0) {
      throw ArgumentError.value(maxEntryBytes, 'maxEntryBytes');
    }
  }
  final ArchiveCrypto crypto;
  final int maxEntryBytes;
  static const headerBytes = 64;
  static const chunkBytes = 256 * 1024;
  static const maxFileBytes = 128 * 1024 * 1024;
  static final _magic = ascii.encode('SMAVP004');
  static final _domain = ascii.encode('sengmao-visible-package-v4');

  Uint8List _header(List<int> salt) {
    final bytes = Uint8List(headerBytes);
    bytes.setRange(0, 8, _magic);
    bytes.setRange(8, 24, salt);
    ByteData.sublistView(bytes)
      ..setUint32(24, crypto.memoryPower)
      ..setUint32(28, chunkBytes);
    return bytes; // Reserved bytes 32..63 must be zero.
  }

  static Uint8List _aad(Uint8List header, int index, int length) {
    final bytes = Uint8List(_domain.length + headerBytes + 8);
    bytes.setRange(0, _domain.length, _domain);
    bytes.setRange(_domain.length, _domain.length + headerBytes, header);
    ByteData.sublistView(bytes)
      ..setUint32(bytes.length - 8, index)
      ..setUint32(bytes.length - 4, length);
    return bytes;
  }

  static void _password(String value, {required bool creating}) {
    CredentialInput.password(value, creating: creating);
  }

  Future<int> encode({
    required VisiblePackage package,
    required String password,
    required PackageWrite write,
    required int maxEntries,
    void Function()? ensureCurrent,
  }) async {
    _password(password, creating: true);
    ensureCurrent?.call();
    if (package.entries.length > maxEntries) throw VaultException('资料包记录过多');
    final header = _header(crypto.bytes(16)).asUnmodifiableView();
    final key = await crypto.derive(
      password,
      header.sublist(8, 24),
      ensureCurrent: ensureCurrent,
    );
    final output = _PackageOutput(crypto, key, header, write, ensureCurrent);
    try {
      ensureCurrent?.call();
      await write(header);
      await output.add(_number(package.entries.length));
      for (final entry in package.entries) {
        ensureCurrent?.call();
        // At most one serialized record, never a whole-package JSON string.
        final encoded = JsonUtf8Encoder().convert(entry.toJson());
        final plain = encoded is Uint8List
            ? encoded
            : Uint8List.fromList(encoded);
        try {
          if (plain.isEmpty || plain.length > maxEntryBytes) {
            throw VaultException('资料包单条记录超过容量');
          }
          await output.add(_number(plain.length));
          await output.add(plain);
        } finally {
          plain.fillRange(0, plain.length, 0);
        }
      }
      return await output.finish();
    } finally {
      output.clear();
      key.fillRange(0, key.length, 0);
    }
  }

  static Uint8List _number(int value) =>
      Uint8List(4)..buffer.asByteData().setUint32(0, value);

  Future<VisiblePackage> decode({
    required String password,
    required int fileBytes,
    required PackageRead read,
    required int maxEntries,
    void Function()? ensureCurrent,
  }) async {
    final header = await inspect(
      password: password,
      fileBytes: fileBytes,
      read: read,
      ensureCurrent: ensureCurrent,
    );
    final key = await crypto.derive(
      password,
      header.salt,
      ensureCurrent: ensureCurrent,
    );
    try {
      return await decodeWithKey(
        header: header,
        key: key,
        read: read,
        maxEntries: maxEntries,
        ensureCurrent: ensureCurrent,
      );
    } finally {
      key.fillRange(0, key.length, 0);
    }
  }

  /// Validate framing and input bounds before scheduling any KDF or worker.
  Future<VisiblePackageHeader> inspect({
    required String password,
    required int fileBytes,
    required PackageRead read,
    void Function()? ensureCurrent,
  }) async {
    _password(password, creating: false);
    ensureCurrent?.call();
    if (fileBytes < headerBytes + 4 + 2 * ArchiveCrypto.overhead ||
        fileBytes > maxFileBytes) {
      throw VaultException('资料包容量或格式无效');
    }
    final supplied = await read(0, headerBytes);
    if (supplied.length != headerBytes) throw VaultException('资料包头不完整');
    final header = Uint8List.fromList(supplied).asUnmodifiableView();
    final expected = _header(header.sublist(8, 24));
    for (var i = 0; i < headerBytes; i++) {
      if (expected[i] != header[i]) throw VaultException('资料包版本或参数不匹配');
    }
    final dataBytes = fileBytes - headerBytes - ArchiveCrypto.overhead;
    const fullBlock = chunkBytes + ArchiveCrypto.overhead;
    final blocks = (dataBytes + fullBlock - 1) ~/ fullBlock;
    final lastPlain =
        dataBytes - (blocks - 1) * fullBlock - ArchiveCrypto.overhead;
    if (lastPlain <= 0 || lastPlain > chunkBytes) {
      throw VaultException('资料包分块长度无效');
    }
    ensureCurrent?.call();
    return VisiblePackageHeader._(header, fileBytes, blocks, lastPlain);
  }

  /// Borrow an already derived key. The caller owns its erasure; the same
  /// authenticated parser serves direct codec callers and background imports.
  Future<VisiblePackage> decodeWithKey({
    required VisiblePackageHeader header,
    required Uint8List key,
    required PackageRead read,
    required int maxEntries,
    void Function()? ensureCurrent,
    Future<void> Function()? checkpoint,
  }) async {
    ensureCurrent?.call();
    if (key.length != 32 ||
        maxEntries < 0 ||
        header.memoryPower != crypto.memoryPower) {
      throw ArgumentError('资料包解码参数无效');
    }
    final input = _PackageInput(
      crypto,
      key,
      header.bytes,
      read,
      header.blocks,
      header.lastPlain,
      ensureCurrent,
    );
    final entries = <DiaryEntry>[];
    final ids = <String>{};
    try {
      final count = ByteData.sublistView(await input.take(4)).getUint32(0);
      if (count > maxEntries) throw VaultException('资料包超过当前空间剩余容量');
      for (var i = 0; i < count; i++) {
        await checkpoint?.call();
        ensureCurrent?.call();
        final length = ByteData.sublistView(await input.take(4)).getUint32(0);
        if (length == 0 || length > maxEntryBytes || length > input.remaining) {
          throw VaultException('资料包单条记录长度无效');
        }
        final plain = await input.take(length);
        try {
          final entry = DiaryEntry.fromJson(jsonDecode(utf8.decode(plain)));
          if (entry.deleted || !ids.add(entry.id)) {
            throw VaultException('资料包包含已删除记录或重复身份');
          }
          entries.add(entry);
        } finally {
          plain.fillRange(0, plain.length, 0);
        }
      }
      await input.finish();
      ensureCurrent?.call();
      final result = VisiblePackage(entries);
      await checkpoint?.call();
      ensureCurrent?.call();
      return result;
    } on SecretBoxAuthenticationError {
      throw VaultException('资料包密码错误或文件损坏');
    } on FormatException {
      throw VaultException('资料包内容格式无效');
    } finally {
      input.clear();
      entries.clear();
    }
  }
}

class _PackageOutput {
  _PackageOutput(this.crypto, this.key, this.header, this.write, this.check);
  final ArchiveCrypto crypto;
  final Uint8List key, header;
  final PackageWrite write;
  final void Function()? check;
  final buffer = Uint8List(VisiblePackageCodec.chunkBytes);
  int used = 0, index = 0, written = VisiblePackageCodec.headerBytes;

  Future<void> add(Uint8List bytes) async {
    var offset = 0;
    while (offset < bytes.length) {
      check?.call();
      final count = min(buffer.length - used, bytes.length - offset);
      buffer.setRange(used, used + count, bytes, offset);
      used += count;
      offset += count;
      if (used == buffer.length) await _emit();
    }
  }

  Future<void> _emit() async {
    check?.call();
    // Reserve space for the final tag before accepting any data block.
    if (written + used + 2 * ArchiveCrypto.overhead >
        VisiblePackageCodec.maxFileBytes) {
      throw VaultException('资料包超过允许的大小');
    }
    final encoded = await crypto.encrypt(
      Uint8List.sublistView(buffer, 0, used),
      key,
      aad: VisiblePackageCodec._aad(header, index, used),
    );
    check?.call();
    await write(encoded);
    written += encoded.length;
    index++;
    buffer.fillRange(0, used, 0);
    used = 0;
  }

  Future<int> finish() async {
    if (used != 0) await _emit();
    check?.call();
    final tag = await crypto.encrypt(
      const [],
      key,
      aad: VisiblePackageCodec._aad(header, index, 0),
    );
    check?.call();
    await write(tag);
    check?.call();
    return written + tag.length;
  }

  void clear() => buffer.fillRange(0, buffer.length, 0);
}

class _PackageInput {
  _PackageInput(
    this.crypto,
    this.key,
    this.header,
    this.read,
    this.blocks,
    this.lastPlain,
    this.check,
  ) : remaining = (blocks - 1) * VisiblePackageCodec.chunkBytes + lastPlain;
  final ArchiveCrypto crypto;
  final Uint8List key, header;
  final PackageRead read;
  final int blocks, lastPlain;
  final void Function()? check;
  Uint8List buffer = Uint8List(0);
  int index = 0, position = 0, offset = VisiblePackageCodec.headerBytes;
  int remaining;

  Future<Uint8List> take(int count) async {
    if (count < 0 || count > remaining) throw VaultException('资料包内容不完整');
    final result = Uint8List(count);
    var filled = 0;
    try {
      while (filled < count) {
        check?.call();
        if (position == buffer.length) {
          clear();
          final length = index == blocks - 1
              ? lastPlain
              : VisiblePackageCodec.chunkBytes;
          final encoded = await read(offset, length + ArchiveCrypto.overhead);
          check?.call();
          if (encoded.length != length + ArchiveCrypto.overhead) {
            throw VaultException('资料包分块不完整');
          }
          buffer = await crypto.decrypt(
            encoded,
            key,
            aad: VisiblePackageCodec._aad(header, index, length),
          );
          check?.call();
          if (buffer.length != length) throw VaultException('资料包分块长度无效');
          offset += encoded.length;
          index++;
          position = 0;
        }
        final length = min(count - filled, buffer.length - position);
        result.setRange(filled, filled + length, buffer, position);
        buffer.fillRange(position, position + length, 0);
        position += length;
        filled += length;
        remaining -= length;
      }
      return result;
    } catch (_) {
      result.fillRange(0, result.length, 0);
      rethrow;
    }
  }

  Future<void> finish() async {
    check?.call();
    if (remaining != 0 || index != blocks) throw VaultException('资料包有多余内容');
    final encoded = await read(offset, ArchiveCrypto.overhead);
    check?.call();
    if (encoded.length != ArchiveCrypto.overhead) {
      throw VaultException('资料包结尾不完整');
    }
    final plain = await crypto.decrypt(
      encoded,
      key,
      aad: VisiblePackageCodec._aad(header, blocks, 0),
    );
    try {
      if (plain.isNotEmpty) throw VaultException('资料包结尾无效');
      check?.call();
    } finally {
      plain.fillRange(0, plain.length, 0);
    }
  }

  void clear() => buffer.fillRange(0, buffer.length, 0);
}
