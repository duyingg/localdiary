import 'dart:async';
import 'dart:io';

import 'package:app/core/deniable_store.dart';
import 'package:app/core/diary_entry.dart';
import 'package:app/core/record_codec.dart';
import 'package:app/core/record_reader.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

class _HeldRead implements RecordReadJob {
  _HeldRead(this.inner, this.release) {
    result = _wait();
  }
  final RecordReadJob inner;
  final Completer<void> release;
  final ready = Completer<RecordReadResult>();
  bool cancelled = false;
  @override
  late final Future<RecordReadResult> result;
  @override
  int get scanned => inner.scanned;
  Future<RecordReadResult> _wait() async {
    final value = await inner.result;
    ready.complete(value);
    await release.future;
    return value;
  }

  @override
  void cancel() {
    cancelled = true;
    inner.cancel();
  }
}

void main() {
  const password = 'synthetic-read-lifecycle-password';
  late Directory directory;
  late DeniableStore store;
  late SpaceSession space;
  late int record;
  late RecordReadRequest captured;
  RecordReadLauncher? intercept;
  RecordReadJob? lastJob;
  setUp(() async {
    intercept = null;
    lastJob = null;
    directory = await Directory.systemTemp.createTemp('record_read_lifecycle_');
    store = DeniableStore(
      File('${directory.path}/test.spaces'),
      memoryPower: 12,
      spaceSlots: 4,
      recordSlots: 128,
      spaceBytes: 8192,
      recordBytes: 8192,
      startRead: (request) {
        captured = request;
        return lastJob = (intercept ?? RecordReadJob.start)(request);
      },
    );
    await store.initialize(
      creationPassword: 'synthetic-creation-credential-v5',
      initialPassword: password,
    );
    space = (await store.open(password))!;
    record = await store.createRecord(space, {'text': 'original'});
  });
  tearDown(() async {
    space.dispose();
    final actual = Directory(await directory.resolveSymbolicLinks());
    if (await actual.parent.resolveSymbolicLinks() !=
            await Directory.systemTemp.resolveSymbolicLinks() ||
        !actual.uri.pathSegments
            .where((s) => s.isNotEmpty)
            .last
            .startsWith('record_read_lifecycle_')) {
      throw StateError('refusing cleanup outside owned temporary directory');
    }
    await actual.delete(recursive: true);
  });

  void expectReleased(RecordReadRequest request) {
    expect(request.privateKey, everyElement(0));
    expect(request.ownedSeeds, isNotEmpty);
    for (final seed in request.ownedSeeds.values) {
      expect(seed, everyElement(0));
    }
  }

  Future<DiaryEntry> makeDocument() async {
    final entry = DiaryEntry(
      id: 'verified-document',
      type: '日记',
      title: 'synthetic title',
      body: 'synthetic body',
      tags: '',
      date: '2026-11-15',
      pinned: false,
    );
    final blocks = await RecordCodec(
      recordBytes: 8192,
      maxBlocks: 32,
    ).encode(entry, revision: 'synthetic-revision', version: 1);
    await store.updateRecord(space, record, blocks.single);
    return entry;
  }

  test(
    'verified reads return decoded documents without duplicate encoded blocks',
    () async {
      final entry = await makeDocument();
      final before = await store.file.readAsBytes();
      final snapshot = await store.readSnapshot(space);
      final result = await lastJob!.result;
      expect(captured.verifyDocuments, isTrue);
      expect(result.snapshot, same(snapshot));
      expect(result.records, isEmpty);
      expect(snapshot.documents.keys, [entry.id]);
      expect(snapshot.documents[entry.id]!.entry.toJson(), entry.toJson());
      expect(snapshot.documents[entry.id]!.indices, [record]);
      expect(snapshot.documents[entry.id]!.authorVerified, isTrue);
      expect(snapshot.warnings, isEmpty);
      expect(snapshot.receiptUpdates, isEmpty);
      expectReleased(captured);
      expect(await store.file.readAsBytes(), before);
    },
  );

  test(
    'locking discards a late verified snapshot before it can be published',
    () async {
      final entry = await makeDocument();
      final release = Completer<void>();
      final launched = Completer<_HeldRead>();
      intercept = (request) {
        final held = _HeldRead(RecordReadJob.start(request), release);
        launched.complete(held);
        return held;
      };
      final rejected = expectLater(
        store.readSnapshot(space),
        throwsA(isA<VaultException>()),
      );
      final held = await launched.future;
      final value = await held.ready.future;
      try {
        expect(value.snapshot!.documents.keys, [entry.id]);
        expect(value.records, isEmpty);
        expect(value.unreadable, isNotEmpty);
      } finally {
        space.dispose();
        release.complete();
        await rejected;
      }
      expect(held.cancelled, isTrue);
      expect(value.snapshot, isNull);
      expect(value.unreadable, isEmpty);
      expectReleased(captured);
    },
  );

  test(
    'successful scans release key copies and publish only digest cache entries',
    () async {
      final before = await store.file.readAsBytes();
      final cold = await store.listRecords(space);
      expect(cold.single.content['text'], 'original');
      expect(cold.single.authorVerified, isTrue);
      expect(captured.unreadable, isEmpty);
      expectReleased(captured);
      final warm = await store.listRecords(space);
      expect(warm.single.content, cold.single.content);
      expect(captured.unreadable.length, 127);
      expect(captured.unreadable.containsKey(record), isFalse);
      expect(captured.unreadable.values.every((v) => v.length == 32), isTrue);
      expectReleased(captured);
      expect(await store.file.readAsBytes(), before);
      await store.updateRecord(space, record, {'text': 'after read'});
      expect(
        (await store.listRecords(space)).single.content['text'],
        'after read',
      );
    },
  );

  test('synchronous launch failure clears input copies and leaves the session usable', () async {
    await store.listRecords(space);
    final before = await store.file.readAsBytes();
    intercept = (_) => throw StateError('injected launch failure');
    await expectLater(store.listRecords(space), throwsStateError);
    expectReleased(captured);
    expect(await store.file.readAsBytes(), before);
    intercept = null;
    expect((await store.listRecords(space)).single.content['text'], 'original');
    expect(captured.unreadable.length, 127);
  });

  test('locking before the cancellation handshake rejects the read and releases keys', () async {
    final before = await store.file.readAsBytes();
    intercept = (request) {
      final job = RecordReadJob.start(request);
      scheduleMicrotask(space.dispose);
      return job;
    };
    await expectLater(store.listRecords(space), throwsA(isA<VaultException>()));
    expectReleased(captured);
    expect(await store.file.readAsBytes(), before);
    intercept = null;
    space = (await store.open(password))!;
    expect((await store.listRecords(space)).single.content['text'], 'original');
    expect(captured.unreadable, isEmpty);
  });

  test(
    'locking after scanning begins cooperatively closes the real worker',
    () async {
      final before = await store.file.readAsBytes();
      final reading = store.listRecords(space);
      var settled = false;
      unawaited(
        reading.then<void>(
          (_) => settled = true,
          onError: (Object _, StackTrace _) {
            settled = true;
          },
        ),
      );
      final watch = Stopwatch()..start();
      while ((lastJob?.scanned ?? 0) == 0 &&
          !settled &&
          watch.elapsed < const Duration(seconds: 10)) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      try {
        expect(settled, isFalse);
        expect(lastJob!.scanned, inInclusiveRange(1, 127));
      } finally {
        space.dispose();
        await expectLater(reading, throwsA(isA<VaultException>()));
      }
      expectReleased(captured);
      expect(await store.file.readAsBytes(), before);
      // The archive lock and worker handle must no longer obstruct a new login.
      space = (await store.open(password))!;
      await store.updateRecord(space, record, {'text': 'after cancellation'});
      expect(
        (await store.listRecords(space)).single.content['text'],
        'after cancellation',
      );
    },
  );

  test(
    'late completed plaintext and cache results are discarded after locking',
    () async {
      final release = Completer<void>();
      final launched = Completer<_HeldRead>();
      intercept = (request) {
        final held = _HeldRead(RecordReadJob.start(request), release);
        launched.complete(held);
        return held;
      };
      final rejected = expectLater(
        store.listRecords(space),
        throwsA(isA<VaultException>()),
      );
      final held = await launched.future;
      final value = await held.ready.future;
      expect(value.records.single.content['text'], 'original');
      expect(value.unreadable, isNotEmpty);
      space.dispose();
      expect(held.cancelled, isTrue);
      release.complete();
      await rejected;
      expect(value.records, isEmpty);
      expect(value.unreadable, isEmpty);
      expectReleased(captured);
      intercept = null;
      space = (await store.open(password))!;
      expect(
        (await store.listRecords(space)).single.content['text'],
        'original',
      );
      expect(captured.unreadable, isEmpty);
    },
  );

  test(
    'a completed accepted result remains valid after a later cancel call',
    () async {
      final value = await store.listRecords(space);
      lastJob!.cancel();
      lastJob!.cancel();
      expect(value.single.content['text'], 'original');
      expectReleased(captured);
      expect(
        (await store.listRecords(space)).single.content['text'],
        'original',
      );
    },
  );

  test(
    'worker file errors release key copies and allow retry with restored bytes',
    () async {
      final original = await store.file.readAsBytes();
      await store.file.writeAsBytes(original.sublist(0, original.length - 1));
      await expectLater(
        store.listRecords(space),
        throwsA(isA<VaultException>()),
      );
      expectReleased(captured);
      await store.file.writeAsBytes(original);
      expect(
        (await store.listRecords(space)).single.content['text'],
        'original',
      );
      expect(captured.unreadable, isEmpty);
    },
  );

  test(
    'the final partial batch includes the last space and physical slot',
    () async {
      final tail = DeniableStore(
        File('${directory.path}/tail.spaces'),
        memoryPower: 12,
        spaceSlots: 4,
        recordSlots: 12,
        spaceBytes: 8192,
        recordBytes: 8192,
      );

      await tail.initialize(
        creationPassword: 'synthetic-creation-credential-v5',
      );
      await tail.createSpace(
        'synthetic-creation-credential-v5',
        'fill-first-private-password',
        'first',
      );
      await tail.createSpace(
        'synthetic-creation-credential-v5',
        'fill-second-private-password',
        'second',
      );
      await tail.createSpace(
        'synthetic-creation-credential-v5',
        password,
        'last space',
      );
      final last = (await tail.open(password))!;
      try {
        expect(last.slot, 3);
        final index = await tail.createRecord(last, {'text': 'final slot'});
        expect(index, 11);
        for (var i = 0; i < 2; i++) {
          final read = (await tail.listRecords(last)).single;
          expect(read.index, 11);
          expect(read.content['text'], 'final slot');
          expect(read.authorVerified, isTrue);
        }
      } finally {
        last.dispose();
      }
    },
  );
}
