import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'diary_entry.dart';
import 'vault_exception.dart';

/// The application document format. No files, sessions, or trust decisions.
class RecordCodec {
  RecordCodec({required int recordBytes, required this.maxBlocks})
    : chunkBytes = (recordBytes - 2048) * 3 ~/ 4 {
    if (chunkBytes <= 0 || maxBlocks <= 0) {
      throw ArgumentError('记录容量参数无效');
    }
  }
  static const maxVersion = 0x7fffffff;
  final int chunkBytes;
  final int maxBlocks;

  static void validateEntry(DiaryEntry entry) => entry.validate();

  static String identity(Object? value) {
    if (value is! String || value.isEmpty || value.length > 256) {
      throw VaultException('记录身份格式无效');
    }
    return value;
  }

  String documentId(Map<String, dynamic> data) {
    if (data['_diaryChunks'] != 1) {
      throw VaultException('记录分块格式不受支持');
    }
    return identity(data['document']);
  }

  Future<List<Map<String, dynamic>>> encode(
    DiaryEntry entry, {
    required String revision,
    required int version,
  }) async {
    validateEntry(entry);
    identity(revision);
    if (version < 1 || version > maxVersion) {
      throw VaultException('记录版本达到上限，请另存为新记录');
    }
    final bytes = utf8.encode(jsonEncode(entry.toJson()));
    try {
      final count = (bytes.length + chunkBytes - 1) ~/ chunkBytes;
      if (count > maxBlocks) throw VaultException('此记录超过当前空间总容量');
      final hash = base64UrlEncode((await Sha256().hash(bytes)).bytes);
      return [
        for (var i = 0; i < count; i++)
          {
            '_diaryChunks': 1,
            'document': entry.id,
            'revision': revision,
            'version': version,
            'part': i,
            'count': count,
            'hash': hash,
            'data': base64UrlEncode(
              Uint8List.sublistView(
                bytes,
                i * chunkBytes,
                min(bytes.length, (i + 1) * chunkBytes),
              ),
            ),
          },
      ];
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
  }

  Future<DecodedRecord> decode(List<Map<String, dynamic>> chunks) async {
    if (chunks.isEmpty || chunks.length > maxBlocks) {
      throw VaultException('记录分块数量无效');
    }
    final head = chunks.first;
    final id = documentId(head);
    identity(head['revision']);
    final version = head['version'];
    if (version is! int || version < 1 || version > maxVersion) {
      throw VaultException('记录版本无效');
    }
    final digest = head['hash'];
    if (digest is! String || digest.length != 44) {
      throw VaultException('记录摘要格式无效');
    }
    final ordered = List<Map<String, dynamic>?>.filled(chunks.length, null);
    for (final chunk in chunks) {
      if (documentId(chunk) != id ||
          chunk['revision'] != head['revision'] ||
          chunk['hash'] != digest ||
          chunk['version'] != version ||
          chunk['count'] is! int ||
          chunk['count'] != chunks.length) {
        throw VaultException('记录分块缺失或不一致');
      }
      final part = chunk['part'];
      if (part is! int ||
          part < 0 ||
          part >= ordered.length ||
          ordered[part] != null) {
        throw VaultException('记录分块索引错误');
      }
      ordered[part] = chunk;
    }
    final builder = BytesBuilder(copy: false);
    final blocks = <Uint8List>[];
    Uint8List? raw;
    Uint8List? canonical;
    try {
      for (var i = 0; i < ordered.length; i++) {
        final data = ordered[i]!['data'];
        if (data is! String || data.length > ((chunkBytes + 2) ~/ 3) * 4) {
          throw VaultException('记录分块超出容量');
        }
        final bytes = base64Url.decode(data);
        blocks.add(bytes);
        if (bytes.isEmpty ||
            bytes.length > chunkBytes ||
            (i < ordered.length - 1 && bytes.length != chunkBytes)) {
          throw VaultException('记录分块长度无效');
        }
        builder.add(bytes);
      }
      raw = builder.takeBytes();
      if (base64UrlEncode((await Sha256().hash(raw)).bytes) != digest) {
        throw VaultException('记录完整性校验失败');
      }
      final json = jsonDecode(utf8.decode(raw));
      if (json is! Map<String, dynamic> || json['id'] != id) {
        throw VaultException('记录身份不匹配');
      }
      final entry = DiaryEntry.fromJson(json);
      validateEntry(entry);
      // Receipt hashes use the domain representation, never sender map order.
      canonical = utf8.encode(jsonEncode(entry.toJson()));
      final receiptHash = base64UrlEncode(
        (await Sha256().hash(canonical)).bytes,
      );
      return DecodedRecord(
        entry,
        version,
        receiptHash,
        revision: head['revision'] as String,
        storedHash: digest,
      );
    } on VaultException {
      rethrow;
    } on FormatException {
      throw VaultException('记录编码无效');
    } on TypeError {
      throw VaultException('记录字段格式无效');
    } finally {
      canonical?.fillRange(0, canonical.length, 0);
      raw?.fillRange(0, raw.length, 0);
      for (final bytes in blocks) {
        bytes.fillRange(0, bytes.length, 0);
      }
      builder.clear();
    }
  }
}

class DecodedRecord {
  const DecodedRecord(
    this.entry,
    this.version,
    this.hash, {
    required this.revision,
    required this.storedHash,
  });
  final DiaryEntry entry;
  final int version;
  final String hash;
  final String revision, storedHash;
}
