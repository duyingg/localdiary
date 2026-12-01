import 'dart:async';
import 'dart:io';

import 'package:app/core/deniable_store.dart';
import 'package:app/core/record_write_batch.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fault_archive_io.dart';

class _CountingIO extends FaultIO {
  int replacements = 0;
  @override
  Future<void> replace(File staged, File destination) async {
    await super.replace(staged, destination);
    replacements++;
  }
}

void main() {
  const password = 'synthetic-record-batch-password';
  late Directory dir;
  late DeniableStore store;
  late SpaceSession space;
  late _CountingIO io;
  late int original;
  RecordBatchSealer? intercept;
  setUp(() async {
    intercept = null;
    dir = await Directory.systemTemp.createTemp('store_record_batch_');
    io = _CountingIO();
    store = DeniableStore(
      File('${dir.path}/test.spaces'),
      memoryPower: 12,
      spaceSlots: 4,
      recordSlots: 16,
      spaceBytes: 8192,
      recordBytes: 8192,
      fileIO: io,
      sealRecords: (request) => (intercept ?? sealRecordBatch)(request),
    );
    await store.initialize(
      creationPassword: 'synthetic-creation-credential-v5',
      initialPassword: password,
    );
    space = (await store.open(password))!;
    original = await store.createRecord(space, {'text': 'original'});
    io.replacements = io.copies = io.writes = 0;
  });
  tearDown(() async {
    space.dispose();
    final actual = Directory(await dir.resolveSymbolicLinks());
    if (await actual.parent.resolveSymbolicLinks() !=
            await Directory.systemTemp.resolveSymbolicLinks() ||
        !actual.uri.pathSegments
            .where((s) => s.isNotEmpty)
            .last
            .startsWith('store_record_batch_')) {
      throw StateError('refusing cleanup outside owned temporary directory');
    }
    await actual.delete(recursive: true);
  });

  void expectReleased(RecordWriteRequest input, PreparedRecords output) {
    if (input.authorPrivate != null) {
      expect(input.authorPrivate, everyElement(0));
    }
    for (final record in output.records) {
      if (record.signingSeed != null) {
        expect(record.signingSeed, everyElement(0));
      }
    }
  }

  test(
    'frozen nested input publishes all patches in one replacement',
    () async {
      final before = await store.file.readAsBytes();
      final ready = Completer<void>(), release = Completer<void>();
      late RecordWriteRequest captured;
      late PreparedRecords prepared;
      intercept = (request) async {
        captured = request;
        prepared = await sealRecordBatch(request);
        ready.complete();
        await release.future;
        return prepared;
      };
      final values = [1, 2];
      final content = [
        <String, dynamic>{
          'text': 'changed',
          'nested': {'values': values},
        },
        <String, dynamic>{'text': 'added'},
      ];
      final writing = store.replaceRecords(space, [original], content);
      values.add(99);
      content[0]['text'] = 'late mutation';
      content.clear();
      await ready.future;
      try {
        expect(await store.file.readAsBytes(), before);
        expect(space.remainingRecordCapacity, 3);
        expect(io.replacements, 0);
        expect(prepared.records.first.signingSeed, isNot(everyElement(0)));
      } finally {
        release.complete();
      }
      final indices = await writing;
      expect(io.replacements, 1);
      expect(io.copies, 1);
      expect(io.writes, 3); // Two encrypted records and the space metadata.
      expect(space.remainingRecordCapacity, 2);
      expect(indices.every(space.canManage), isTrue);
      expectReleased(captured, prepared);
      final records = await store.listRecords(space);
      expect(
        records.map((r) => r.content),
        unorderedEquals([
          {
            'text': 'changed',
            'nested': {
              'values': [1, 2],
            },
          },
          {'text': 'added'},
        ]),
      );
    },
  );

  test(
    'locking during preparation rejects late patches and releases seeds',
    () async {
      final before = await store.file.readAsBytes();
      final ready = Completer<void>(), release = Completer<void>();
      late RecordWriteRequest captured;
      late PreparedRecords prepared;
      intercept = (request) async {
        captured = request;
        prepared = await sealRecordBatch(request);
        ready.complete();
        await release.future;
        return prepared;
      };
      final rejected = expectLater(
        store.replaceRecords(
          space,
          [original],
          [
            {'text': 'changed'},
            {'text': 'new'},
          ],
        ),
        throwsA(isA<VaultException>()),
      );
      await ready.future;
      space.dispose();
      release.complete();
      await rejected;
      expectReleased(captured, prepared);
      expect(io.replacements, 0);
      expect(io.copies, 0);
      expect(io.writes, 0);
      expect(await store.file.readAsBytes(), before);
      space = (await store.open(password))!;
      expect(space.remainingRecordCapacity, 3);
      expect(
        (await store.listRecords(space)).single.content['text'],
        'original',
      );
    },
  );

  test(
    'worker launch failure keeps allocation and clears the input copy',
    () async {
      final before = await store.file.readAsBytes();
      late RecordWriteRequest captured;
      intercept = (request) async {
        captured = request;
        throw StateError('worker did not start');
      };
      await expectLater(
        store.updateRecord(space, original, {'text': 'changed'}),
        throwsStateError,
      );
      expect(captured.authorPrivate, everyElement(0));
      expect(space.remainingRecordCapacity, 3);
      expect(await store.file.readAsBytes(), before);
      expect(io.replacements, 0);
      intercept = null;
      await store.updateRecord(space, original, {'text': 'retry'});
      expect((await store.listRecords(space)).single.content['text'], 'retry');
    },
  );

  test(
    'failure after a valid first record leaves the whole archive unchanged',
    () async {
      final before = await store.file.readAsBytes();
      await expectLater(
        store.replaceRecords(
          space,
          [original],
          [
            {'text': 'valid first'},
            {'text': 'x' * 20000},
          ],
        ),
        throwsA(isA<VaultException>()),
      );
      expect(await store.file.readAsBytes(), before);
      expect(space.remainingRecordCapacity, 3);
      expect(io.replacements, 0);
      expect(io.copies, 0);
      expect(io.writes, 0);
      expect(
        (await store.listRecords(space)).single.content['text'],
        'original',
      );
    },
  );

  test(
    'commit failure releases prepared seeds and permits a fresh retry',
    () async {
      final before = await store.file.readAsBytes();
      late RecordWriteRequest captured;
      late PreparedRecords prepared;
      intercept = (request) async {
        captured = request;
        return prepared = await sealRecordBatch(request);
      };
      io.fail = 'replace';
      await expectLater(
        store.updateRecord(space, original, {'text': 'changed'}),
        throwsA(isA<FileSystemException>()),
      );
      expectReleased(captured, prepared);
      expect(await store.file.readAsBytes(), before);
      expect(space.canManage(original), isTrue);
      expect(
        (await store.listRecords(space)).single.content['text'],
        'original',
      );
      io.fail = null;
      await store.updateRecord(space, original, {'text': 'retry'});
      expectReleased(captured, prepared);
      expect((await store.listRecords(space)).single.content['text'], 'retry');
    },
  );

  test(
    'deleting a batch erases slots and returns their capacity atomically',
    () async {
      final second = await store.createRecord(space, {'text': 'second'});
      io.replacements = 0;
      late RecordWriteRequest captured;
      intercept = (request) async {
        captured = request;
        return sealRecordBatch(request);
      };
      await store.replaceRecords(space, [original, second], []);
      expect(captured.authorPrivate, isNull);
      expect(captured.erased, [original, second]);
      expect(io.replacements, 1);
      expect(space.remainingRecordCapacity, 4);
      expect(space.canManage(original), isFalse);
      expect(space.canManage(second), isFalse);
      expect(await store.listRecords(space), isEmpty);
      intercept = null;
      await store.createRecord(space, {'text': 'reused capacity'});
      expect(
        (await store.listRecords(space)).single.content['text'],
        'reused capacity',
      );
    },
  );
}
