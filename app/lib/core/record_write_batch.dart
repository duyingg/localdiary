import 'dart:isolate';
import 'dart:typed_data';

import 'archive_crypto.dart';
import 'record_crypto.dart';

typedef RecordBatchSealer = Future<PreparedRecords> Function(
  RecordWriteRequest,
);

/// Only privately owned record snapshots cross the worker boundary. Allocation,
/// permissions, file access and session validity remain with the transaction.
class RecordWriteRequest {
  RecordWriteRequest({
    required this.recordBytes,
    required this.memoryPower,
    required List<int> indices,
    required List<Map<String, dynamic>> contents,
    required List<String> recipients,
    required List<int> erased,
    required this.authorPrivate,
  }) : indices = List.unmodifiable(indices),
       contents = List.unmodifiable(contents),
       recipients = List.unmodifiable(recipients),
       erased = List.unmodifiable(erased);

  final int recordBytes;
  final int memoryPower;
  final List<int> indices;
  // DeniableStore freezes the complete JSON graph before queuing the write.
  final List<Map<String, dynamic>> contents;
  final List<String> recipients;
  final List<int> erased;
  // Takes ownership of this copy, never of the session's private key.
  final Uint8List? authorPrivate;

  void dispose() {
    final bytes = authorPrivate;
    bytes?.fillRange(0, bytes.length, 0);
  }
}

class PreparedRecord {
  const PreparedRecord(this.index, this.bytes, this.signingSeed);
  final int index;
  final Uint8List bytes;
  // Null for an erased slot. Content encryption keys never leave the worker.
  final Uint8List? signingSeed;

  void dispose() {
    final seed = signingSeed;
    seed?.fillRange(0, seed.length, 0);
  }
}

/// Encrypted patches and newly owned signing seeds; release on every outcome,
/// including a session which was locked while the worker was running.
class PreparedRecords {
  PreparedRecords(List<PreparedRecord> records)
    : records = List.unmodifiable(records);
  final List<PreparedRecord> records;

  void dispose() {
    for (final record in records) {
      record.dispose();
    }
  }
}

Future<PreparedRecords> sealRecordBatch(RecordWriteRequest request) async {
  try {
    // This closure captures only the request, never a store or transaction.
    return await Isolate.run(() => _prepare(request));
  } finally {
    request.dispose();
  }
}

Future<PreparedRecords> _prepare(RecordWriteRequest request) async {
  final prepared = <PreparedRecord>[];
  try {
    if (request.indices.length != request.contents.length ||
        (request.contents.isNotEmpty && request.authorPrivate?.length != 32)) {
      throw ArgumentError('记录批次输入无效');
    }
    final crypto = ArchiveCrypto(memoryPower: request.memoryPower);
    final records = RecordCrypto(crypto, recordBytes: request.recordBytes);
    for (var i = 0; i < request.contents.length; i++) {
      final seed = crypto.bytes(32);
      final key = crypto.bytes(32);
      var retained = false;
      try {
        final bytes = await records.seal(
          request.contents[i],
          key,
          request.recipients,
          request.indices[i],
          seed,
          request.authorPrivate!,
        );
        prepared.add(PreparedRecord(request.indices[i], bytes, seed));
        retained = true;
      } finally {
        key.fillRange(0, key.length, 0);
        if (!retained) seed.fillRange(0, seed.length, 0);
      }
    }
    for (final index in request.erased) {
      prepared.add(PreparedRecord(index, await records.empty(), null));
    }
    return PreparedRecords(prepared);
  } catch (_) {
    for (final record in prepared) {
      record.dispose();
    }
    rethrow;
  } finally {
    request.dispose();
  }
}
