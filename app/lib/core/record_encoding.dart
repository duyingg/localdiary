import 'dart:isolate';

import 'diary_entry.dart';
import 'record_codec.dart';
import 'vault_exception.dart';

/// Immutable application values, before JSON/Base64 encoding. No session,
/// archive, signing keys, or UI callbacks cross this worker boundary.
class RecordEncoding {
  const RecordEncoding(
    this.entry, {
    required this.revision,
    required this.version,
  });
  final DiaryEntry entry;
  final String revision;
  final int version;
}

class RecordEncodingRequest {
  RecordEncodingRequest({
    required List<RecordEncoding> records,
    required this.recordBytes,
    required this.maxBlocks,
    required this.capacity,
    this.capacityError = '当前空间容量不足，原记录已保留',
  }) : records = List.unmodifiable(records) {
    if (capacity < 0 || capacity > maxBlocks) {
      throw ArgumentError('记录编码容量无效');
    }
  }
  final List<RecordEncoding> records;
  final int recordBytes, maxBlocks, capacity;
  final String capacityError;
}

/// One validated batch, returned only after every document fits. The decoded
/// values and block lengths let callers publish acknowledged writes without
/// decoding their own freshly encoded documents again.
class EncodedRecords {
  EncodedRecords(
    List<DecodedRecord> documents,
    List<int> lengths,
    List<Map<String, dynamic>> contents,
  ) : documents = List.unmodifiable(documents),
      lengths = List.unmodifiable(lengths),
      contents = List.unmodifiable([
        for (final content in contents)
          Map<String, dynamic>.unmodifiable(content),
      ]);
  final List<DecodedRecord> documents;
  final List<int> lengths;
  final List<Map<String, dynamic>> contents;
}

typedef RecordBatchEncoder = Future<EncodedRecords> Function(
  RecordEncodingRequest,
);

Future<EncodedRecords> encodeRecordBatch(RecordEncodingRequest request) =>
    Isolate.run(() => _encode(request));

Future<EncodedRecords> _encode(RecordEncodingRequest request) async {
  final codec = RecordCodec(
    recordBytes: request.recordBytes,
    maxBlocks: request.maxBlocks,
  );
  if (request.records.length > request.capacity) {
    throw VaultException(request.capacityError);
  }
  final contents = <Map<String, dynamic>>[];
  final documents = <DecodedRecord>[];
  final lengths = <int>[];
  final ids = <String>{};
  for (final record in request.records) {
    if (!ids.add(record.entry.id)) throw VaultException('记录身份重复');
    final encoded = await codec.encode(
      record.entry,
      revision: record.revision,
      version: record.version,
    );
    if (contents.length + encoded.length > request.capacity) {
      throw VaultException(request.capacityError);
    }
    contents.addAll(encoded);
    lengths.add(encoded.length);
    final hash = encoded.first['hash'] as String;
    documents.add(
      DecodedRecord(
        record.entry,
        record.version,
        hash,
        revision: record.revision,
        storedHash: hash,
      ),
    );
  }
  return EncodedRecords(documents, lengths, contents);
}
