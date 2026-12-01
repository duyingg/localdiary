import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'archive_crypto.dart';
import 'archive_layout.dart';
import 'encoded_data.dart';
import 'record_crypto.dart';
import 'record_codec.dart';
import 'record_snapshot.dart';
import 'physical_record.dart';
import 'space_metadata.dart';
import 'unreadable_records.dart';
import 'vault_exception.dart';

/// Captured under the archive lock. Key buffers and cache fingerprints are
/// independent copies; the worker never receives a session or transaction.
class RecordReadRequest {
  RecordReadRequest({
    required this.path,
    required this.layout,
    required this.memoryPower,
    required this.slot,
    required List<int> archiveId,
    required this.slotImage,
    required this.privateKey,
    required this.shareCode,
    required this.authorCode,
    required Map<int, Uint8List> ownedSeeds,
    required Map<int, Uint8List> unreadable,
    required Set<String> trustedAuthors,
    this.verifyDocuments = false,
    List<int>? selected,
    Map<String, RecordReceipt> receipts = const {},
    Map<String, Uint8List> previousKeys = const {},
  }) : archiveId = Uint8List.fromList(archiveId).asUnmodifiableView(),
       ownedSeeds = Map.unmodifiable(ownedSeeds),
       unreadable = Map.unmodifiable(unreadable),
       trustedAuthors = Set.unmodifiable(trustedAuthors),
       selected = selected == null ? null : List.unmodifiable(selected),
       receipts = Map.unmodifiable(receipts),
       previousKeys = Map.unmodifiable(previousKeys);

  final String path, shareCode, authorCode;
  final ArchiveLayout layout;
  final int memoryPower, slot;
  final Uint8List archiveId, slotImage, privateKey;
  final Map<int, Uint8List> ownedSeeds, unreadable;
  final Set<String> trustedAuthors;
  final bool verifyDocuments;
  // Null scans all slots. A selection authenticates every requested slot and
  // rejects unreadable/missing blocks; it never uses the negative cache.
  final List<int>? selected;
  final Map<String, RecordReceipt> receipts;
  final Map<String, Uint8List> previousKeys;

  void dispose() {
    privateKey.fillRange(0, privateKey.length, 0);
    for (final key in previousKeys.values) {
      key.fillRange(0, key.length, 0);
    }
    for (final seed in ownedSeeds.values) {
      seed.fillRange(0, seed.length, 0);
    }
  }
}

class RecordReadResult {
  RecordReadResult(
    this.records,
    this.unreadable, [
    this._snapshot,
    this.usedRecipientCodes = const {},
  ]);
  final List<DeniableRecord> records;
  final Map<int, Uint8List> unreadable;
  final Set<String> usedRecipientCodes;
  RecordSnapshot? _snapshot;
  // Verified reads return only domain data, not a second set of encoded blocks.
  RecordSnapshot? get snapshot => _snapshot;

  /// Drop a late result's references; strings and VM copies cannot be erased.
  void discard() {
    records.clear();
    unreadable.clear();
    _snapshot = null;
  }
}

class RecordReadCancelled extends VaultException {
  RecordReadCancelled() : super('记录读取已取消');
}

typedef RecordReadLauncher = RecordReadJob Function(RecordReadRequest request);

/// Cancellation is cooperative. Result completion includes closing the file
/// and releasing the worker's key buffers, before the owner releases its lock.
abstract interface class RecordReadJob {
  static RecordReadJob start(RecordReadRequest request) =>
      _IsolateRecordReadJob(request);
  Future<RecordReadResult> get result;
  int get scanned;
  void cancel();
}

class _IsolateRecordReadJob implements RecordReadJob {
  _IsolateRecordReadJob(RecordReadRequest request) {
    _port.listen((message) {
      if (message is SendPort) {
        _cancellation = message;
        if (_cancelled) message.send(null);
      } else if (message is int) {
        _scanned = message;
      }
    });
    result = _launch(request, _port.sendPort)
        .then(
          (value) {
            if (_cancelled) {
              value.discard();
              throw RecordReadCancelled();
            }
            return value;
          },
          onError: (Object error, StackTrace trace) {
            Error.throwWithStackTrace(
              _cancelled ? RecordReadCancelled() : error,
              trace,
            );
          },
        )
        .whenComplete(() {
          _settled = true;
          _port.close();
          request.dispose();
        });
  }
  final _port = ReceivePort();
  SendPort? _cancellation;
  bool _cancelled = false, _settled = false;
  int _scanned = 0;
  @override
  late final Future<RecordReadResult> result;
  @override
  int get scanned => _scanned;

  @override
  void cancel() {
    if (_settled || _cancelled) return;
    _cancelled = true;
    _cancellation?.send(null);
  }
}

// This scope contains only the request and a send port, not the owning job's
// receive port or callbacks. Isolate.run owns its result/error/exit plumbing.
Future<RecordReadResult> _launch(RecordReadRequest request, SendPort status) =>
    Isolate.run(() => _read(request, status));

Future<RecordReadResult> _read(RecordReadRequest input, SendPort status) async {
  final cancellation = ReceivePort();
  var cancelled = false;
  cancellation.listen((_) => cancelled = true);
  status.send(cancellation.sendPort);
  void ensureCurrent() {
    if (cancelled) throw RecordReadCancelled();
  }

  RandomAccessFile? file;
  RecordRecipient? recipient;
  final previousRecipients = <RecordRecipient>[];
  UnreadableRecords? cache;
  try {
    await Future<void>.delayed(Duration.zero);
    ensureCurrent();
    final layout = input.layout;
    final selection = input.selected == null
        ? null
        : (List<int>.of(input.selected!)..sort());
    if (selection != null &&
        (input.verifyDocuments ||
            selection.length > layout.recordsPerSpace ||
            selection.toSet().length != selection.length ||
            selection.any((i) => i < 0 || i >= layout.recordSlots))) {
      throw ArgumentError('记录选择无效');
    }
    file = await File(input.path).open();
    if (await file.length() != layout.totalBytes) {
      throw VaultException('隐匿档案容量异常');
    }
    if (input.archiveId.length != 16 ||
        !sameBytes(await _readExactly(file, 16), input.archiveId)) {
      throw VaultException('档案身份发生变化，请重新登录后重试');
    }
    await file.setPosition(layout.spaceOffset(input.slot));
    final slotImage = await _readExactly(file, layout.spaceBytes);
    if (!sameBytes(slotImage, input.slotImage)) {
      throw VaultException('此空间已在其他会话修改，请重新登录后重试');
    }
    ensureCurrent();
    recipient = RecordRecipient(input.privateKey, input.shareCode);
    for (final entry in input.previousKeys.entries) {
      previousRecipients.add(RecordRecipient(entry.value, entry.key));
    }
    final records = RecordCrypto(
      ArchiveCrypto(memoryPower: input.memoryPower),
      recordBytes: layout.recordBytes,
    );
    cache = UnreadableRecords(
      layout.recordSlots,
      fingerprints: input.unreadable,
    );
    final result = <DeniableRecord>[];
    final usedRecipientCodes = <String>{};
    // At most 1 MiB per read, or one record for a larger custom layout. Limit
    // batches to eight slots so small test records do not delay cancellation.
    final batchSlots = max(1, min(8, (1024 * 1024) ~/ layout.recordBytes));
    await file.setPosition(layout.tableBytes);
    final slots = selection?.length ?? layout.recordSlots;
    for (var cursor = 0; cursor < slots;) {
      ensureCurrent();
      final start = selection?[cursor] ?? cursor;
      var count = min(batchSlots, slots - cursor);
      if (selection != null) {
        count = 1;
        while (count < batchSlots &&
            cursor + count < slots &&
            selection[cursor + count] == start + count) {
          count++;
        }
        await file.setPosition(layout.recordOffset(start));
      }
      final batch = await _readExactly(file, count * layout.recordBytes);
      ensureCurrent();
      for (var part = 0; part < count; part++) {
        ensureCurrent();
        final index = start + part;
        final bytes = Uint8List.sublistView(
          batch,
          part * layout.recordBytes,
          (part + 1) * layout.recordBytes,
        );
        final owner = input.ownedSeeds[index];
        // Only unchanged, previously unreadable, non-owned slots can skip
        // authentication. Hash the entire current ciphertext on every lookup.
        final probe = owner == null && selection == null
            ? await cache.probe(index, bytes)
            : null;
        if (probe?.matches == true) continue;
        cache.forget(index);
        var opened = await records.open(bytes, recipient.pair, index);
        var recipientCode = input.shareCode;
        // Owned records must use the current identity after atomic rotation.
        if (opened == null && owner == null) {
          for (
            var oldIndex = 0;
            oldIndex < previousRecipients.length;
            oldIndex++
          ) {
            final previous = previousRecipients[oldIndex];
            ensureCurrent();
            opened = await records.open(bytes, previous.pair, index);
            if (opened != null) {
              recipientCode = input.previousKeys.keys.elementAt(oldIndex);
              break;
            }
          }
        }
        if (opened == null) {
          if (owner != null || selection != null) {
            throw VaultException('当前空间的一条已知记录损坏或缺失，请从可信备份恢复');
          }
          cache.remember(probe!);
          continue;
        }
        if (owner != null) {
          await records.verifyOwner(opened, owner, input.authorCode);
        } else {
          usedRecipientCodes.add(recipientCode);
        }
        result.add(
          DeniableRecord(
            index,
            opened.content,
            authorCode: opened.authorCode,
            authorVerified:
                owner != null ||
                (input.slot != 0 &&
                    input.trustedAuthors.contains(opened.authorCode)),
          ),
        );
      }
      cursor += count;
      status.send(cursor);
      // Crypto futures can complete in microtasks. Give the cancellation port
      // an event turn even when every slot hits the negative cache.
      await Future<void>.delayed(Duration.zero);
    }
    ensureCurrent();
    if (!input.verifyDocuments) {
      return RecordReadResult(
        result,
        cache.snapshot(),
        null,
        usedRecipientCodes,
      );
    }
    final verified =
        await RecordSnapshotVerifier(
          RecordCodec(
            recordBytes: layout.recordBytes,
            maxBlocks: layout.recordsPerSpace,
          ),
        ).verify(
          result,
          canManage: input.ownedSeeds.containsKey,
          receipts: input.receipts,
          checkpoint: () async {
            await Future<void>.delayed(Duration.zero);
            ensureCurrent();
          },
        );
    return RecordReadResult([], cache.snapshot(), verified);
  } finally {
    cancellation.close();
    cache?.dispose();
    recipient?.dispose();
    for (final previous in previousRecipients) {
      previous.dispose();
    }
    input.dispose();
    await file?.close();
  }
}

Future<Uint8List> _readExactly(RandomAccessFile file, int count) async {
  final bytes = Uint8List(count);
  var position = 0;
  while (position < count) {
    final read = await file.readInto(bytes, position, count);
    if (read == 0) throw VaultException('隐匿档案容量异常');
    position += read;
  }
  return bytes;
}
