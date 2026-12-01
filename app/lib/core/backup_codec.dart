import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'archive_crypto.dart';
import 'archive_layout.dart';
import 'credential_input.dart';
import 'vault_exception.dart';

/// Returns an owned writable buffer; the codec clears plaintext after use.
typedef BackupRead = Future<Uint8List> Function(int offset, int length);

/// Completes consumption before returning; retained data must be copied.
typedef BackupWrite = Future<void> Function(Uint8List bytes);

/// Current backup format only. Each AES-GCM block authenticates the complete
/// header, its index and exact plain length. The expected layout fixes the
/// number/order of blocks and the whole file length before any allocation/KDF.
class BackupCodec {
  BackupCodec(this.layout, this.crypto);
  final ArchiveLayout layout;
  final ArchiveCrypto crypto;
  static const headerBytes = 64;
  static const chunkBytes = 256 * 1024;
  static final _magic = ascii.encode('SMABK003');
  static final _domain = ascii.encode('sengmao-full-backup-v3');
  int get chunks => (layout.totalBytes + chunkBytes - 1) ~/ chunkBytes;
  int get encodedBytes =>
      headerBytes + layout.totalBytes + chunks * ArchiveCrypto.overhead;

  Uint8List _header(List<int> salt) {
    final result = Uint8List(headerBytes);
    result.setRange(0, 8, _magic);
    result.setRange(8, 24, salt);
    ByteData.sublistView(result)
      ..setUint64(24, layout.totalBytes)
      ..setUint32(32, chunkBytes)
      ..setUint32(36, crypto.memoryPower)
      ..setUint32(40, layout.spaceSlots)
      ..setUint32(44, layout.recordSlots)
      ..setUint32(48, layout.spaceBytes)
      ..setUint32(52, layout.recordBytes);
    return result; // Last eight reserved bytes must remain zero.
  }

  Uint8List _aad(Uint8List header, int index, int length) {
    final result = Uint8List(_domain.length + headerBytes + 8);
    result.setRange(0, _domain.length, _domain);
    result.setRange(_domain.length, _domain.length + headerBytes, header);
    ByteData.sublistView(result)
      ..setUint32(result.length - 8, index)
      ..setUint32(result.length - 4, length);
    return result;
  }

  static void _password(String password, {required bool creating}) {
    CredentialInput.password(password, creating: creating);
  }

  Future<void> encode({
    required String password,
    required BackupRead read,
    required BackupWrite write,
    void Function()? ensureCurrent,
  }) async {
    _password(password, creating: true);
    ensureCurrent?.call();
    final salt = crypto.bytes(16);
    final header = _header(salt).asUnmodifiableView();
    final key = await crypto.derive(
      password,
      salt,
      ensureCurrent: ensureCurrent,
    );
    try {
      ensureCurrent?.call();
      await write(header);
      for (var index = 0, offset = 0; index < chunks; index++) {
        ensureCurrent?.call();
        final length = min(chunkBytes, layout.totalBytes - offset);
        final plain = await read(offset, length);
        try {
          ensureCurrent?.call();
          if (plain.length != length) throw VaultException('档案读取长度异常');
          final encoded = await crypto.encrypt(
            plain,
            key,
            aad: _aad(header, index, length),
          );
          ensureCurrent?.call();
          await write(encoded);
        } finally {
          plain.fillRange(0, plain.length, 0);
        }
        offset += length;
      }
      ensureCurrent?.call();
    } finally {
      key.fillRange(0, key.length, 0);
    }
  }

  Future<void> decode({
    required String password,
    required int fileBytes,
    required BackupRead read,
    required BackupWrite write,
    void Function()? ensureCurrent,
  }) async {
    _password(password, creating: false);
    ensureCurrent?.call();
    if (fileBytes != encodedBytes) throw VaultException('备份容量或格式不匹配');
    final inputHeader = await read(0, headerBytes);
    if (inputHeader.length != headerBytes) throw VaultException('备份头不完整');
    // Validation, KDF and every block must use the same public header snapshot.
    final header = Uint8List.fromList(inputHeader).asUnmodifiableView();
    final expected = _header(header.sublist(8, 24));
    for (var i = 0; i < headerBytes; i++) {
      if (expected[i] != header[i]) throw VaultException('备份版本、布局或参数不匹配');
    }
    ensureCurrent?.call();
    final key = await crypto.derive(
      password,
      header.sublist(8, 24),
      ensureCurrent: ensureCurrent,
    );
    try {
      for (
        var index = 0, offset = headerBytes, decoded = 0;
        index < chunks;
        index++
      ) {
        ensureCurrent?.call();
        final length = min(chunkBytes, layout.totalBytes - decoded);
        final encoded = await read(offset, length + ArchiveCrypto.overhead);
        ensureCurrent?.call();
        if (encoded.length != length + ArchiveCrypto.overhead) {
          throw VaultException('备份分块不完整');
        }
        Uint8List plain;
        try {
          plain = await crypto.decrypt(
            encoded,
            key,
            aad: _aad(header, index, length),
          );
        } catch (_) {
          throw VaultException('备份密码错误或备份文件损坏');
        }
        try {
          ensureCurrent?.call();
          if (plain.length != length) throw VaultException('备份分块长度无效');
          await write(plain);
        } finally {
          plain.fillRange(0, plain.length, 0);
        }
        offset += length + ArchiveCrypto.overhead;
        decoded += length;
      }
      ensureCurrent?.call();
    } finally {
      key.fillRange(0, key.length, 0);
    }
  }
}
