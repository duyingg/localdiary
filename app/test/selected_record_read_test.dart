import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:app/core/deniable_store.dart';
import 'package:app/core/record_reader.dart';
import 'package:app/core/record_write_batch.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

class HeldRead implements RecordReadJob {
  HeldRead(this.inner) {
    result = _hold();
  }
  final RecordReadJob inner;
  final ready = Completer<RecordReadResult>();
  final release = Completer<void>();
  bool cancelled = false;
  @override
  late final Future<RecordReadResult> result;
  Future<RecordReadResult> _hold() async {
    final value = await inner.result;
    ready.complete(value);
    await release.future;
    return value;
  }

  @override
  int get scanned => inner.scanned;
  @override
  void cancel() {
    cancelled = true;
    inner.cancel();
  }
}

Future<void> removeOwned(Directory directory) async {
  final parent = await Directory.systemTemp.resolveSymbolicLinks();
  final actual = await directory.resolveSymbolicLinks();
  expect(Directory(actual).parent.path.toLowerCase(), parent.toLowerCase());
  expect(
    directory.uri.pathSegments.where((p) => p.isNotEmpty).last,
    startsWith('selected_read_'),
  );
  await directory.delete(recursive: true);
}

void main() {
  const secret = 'selected-record-worker-password';
  late Directory fixtureDirectory, directory;
  late File fixture;
  late DeniableStore store;
  late SpaceSession session;
  late List<int> indices;
  final requests = <RecordReadRequest>[];
  final jobs = <RecordReadJob>[];
  RecordReadLauncher? intercept;
  var seals = 0;
  DeniableStore makeStore(
    File file, {
    RecordReadLauncher start = RecordReadJob.start,
    RecordBatchSealer seal = sealRecordBatch,
  }) => DeniableStore(
    file,
    memoryPower: 12,
    spaceSlots: 4,
    recordSlots: 40,
    spaceBytes: 8192,
    recordBytes: 8192,
    startRead: start,
    sealRecords: seal,
  );

  setUpAll(() async {
    fixtureDirectory = await Directory.systemTemp.createTemp(
      'selected_read_fixture_',
    );
    fixture = File('${fixtureDirectory.path}/archive');
    final seed = makeStore(fixture);
    await seed.initialize(
      creationPassword: 'synthetic-creation-credential-v5',
      initialPassword: secret,
    );
    final active = (await seed.open(secret))!;
    try {
      indices = await seed.replaceRecords(active, [], [
        for (var i = 0; i < 10; i++) {'original': i},
      ]);
    } finally {
      active.dispose();
    }
  });
  tearDownAll(() => removeOwned(fixtureDirectory));
  setUp(() async {
    requests.clear();
    jobs.clear();
    intercept = null;
    seals = 0;
    directory = await Directory.systemTemp.createTemp('selected_read_case_');
    store = makeStore(
      await fixture.copy('${directory.path}/archive'),
      start: (request) {
        requests.add(request);
        final job = (intercept ?? RecordReadJob.start)(request);
        jobs.add(job);
        return job;
      },
      seal: (request) {
        seals++;
        return sealRecordBatch(request);
      },
    );
    session = (await store.open(secret))!;
  });
  tearDown(() async {
    session.dispose();
    await removeOwned(directory);
  });
  void released(RecordReadRequest request) {
    expect(request.privateKey, everyElement(0));
    for (final seed in request.ownedSeeds.values) {
      expect(seed, everyElement(0));
    }
  }

  Future<void> corrupt(int index) async {
    final output = await store.file.open(mode: FileMode.append);
    try {
      final offset = store.layout.recordOffset(index) + store.recordBytes - 1;
      await output.setPosition(offset);
      final byte = await output.readByte();
      await output.setPosition(offset);
      await output.writeByte(byte ^ 1);
      await output.flush();
    } finally {
      await output.close();
    }
  }

  for (final sparse in [false, true]) {
    test(
      'selected write sparse=$sparse authenticates only requested blocks in one task',
      () async {
        final sorted = List<int>.of(indices)..sort();
        final selected = sparse
            ? [sorted.last, sorted.first]
            : sorted.reversed.toList();
        final written = await store.replaceRecords(session, selected, [
          for (final i in selected) {'replacement': i},
        ]);
        expect(requests, hasLength(1));
        expect(requests.single.selected, selected);
        expect(requests.single.ownedSeeds.keys.toSet(), selected.toSet());
        expect(requests.single.unreadable, isEmpty);
        expect(jobs.single.scanned, selected.length);
        expect(seals, 1);
        released(requests.single);
        final all = {
          for (final r in await store.listRecords(session)) r.index: r.content,
        };
        for (var i = 0; i < written.length; i++) {
          expect(all[written[i]], {'replacement': selected[i]});
        }
        expect(all, hasLength(10));
      },
    );
  }

  test(
    'corrupt selected ciphertext aborts the whole write before encryption',
    () async {
      await corrupt(indices.last);
      final original = await store.file.readAsBytes();
      await expectLater(
        store.replaceRecords(session, indices, [
          for (var i = 0; i < 10; i++) {'new': i},
        ]),
        throwsA(isA<VaultException>()),
      );
      expect(seals, 0);
      expect(await store.file.readAsBytes(), original);
      released(requests.single);
    },
  );

  test(
    'unselected corrupted owned block is not read during a different update',
    () async {
      await corrupt(indices.last);
      await store.updateRecord(session, indices.first, {'safe': true});
      expect(requests.single.selected, [indices.first]);
      expect(jobs.single.scanned, 1);
      // A complete read still reports the unrelated damage; selection does not
      // convert a damaged archive into a globally accepted snapshot.
      await expectLater(
        store.listRecords(session),
        throwsA(isA<VaultException>()),
      );
    },
  );

  test('locking after authentication discards late records without staging a write', () async {
    final held = Completer<HeldRead>();
    intercept = (request) {
      final job = HeldRead(RecordReadJob.start(request));
      held.complete(job);
      return job;
    };
    final original = await store.file.readAsBytes();
    final saving = store.updateRecord(session, indices.first, {'late': true});
    final rejected = expectLater(saving, throwsA(isA<VaultException>()));
    final job = await held.future;
    final returned = await job.ready.future;
    expect(returned.records, hasLength(1));
    session.dispose();
    expect(job.cancelled, isTrue);
    job.release.complete();
    await rejected;
    expect(returned.records, isEmpty);
    expect(seals, 0);
    expect(await store.file.readAsBytes(), original);
    released(requests.single);
    intercept = null;
    session = (await store.open(secret))!;
    await store.updateRecord(session, indices.first, {'retry': true});
    expect(seals, 1);
  });

  test('selected worker startup failure releases key copies and file lock for retry', () async {
    final original = await store.file.readAsBytes();
    intercept = (_) => throw StateError('spawn failure');
    await expectLater(
      store.updateRecord(session, indices.first, {'new': true}),
      throwsStateError,
    );
    released(requests.single);
    expect(seals, 0);
    expect(await store.file.readAsBytes(), original);
    intercept = null;
    await store.updateRecord(session, indices.first, {'retry': true});
    expect(seals, 1);
  });

  test('selected authentication retains full-scan negative cache', () async {
    await store.listRecords(session);
    await store.listRecords(session);
    final cached = requests.last.unreadable.length;
    expect(cached, store.recordSlots - indices.length);
    await store.updateRecord(session, indices.first, {'new': true});
    expect(requests.last.unreadable, isEmpty);
    await store.listRecords(session);
    expect(requests.last.unreadable.length, cached);
  });

  test(
    'a wrong owner seed still rejects an otherwise decryptable selected record',
    () async {
      final original = await store.file.readAsBytes();
      intercept = (request) {
        request.ownedSeeds.values.single[0] ^= 1;
        return RecordReadJob.start(request);
      };
      await expectLater(
        store.updateRecord(session, indices.first, {'new': true}),
        throwsA(isA<VaultException>()),
      );
      expect(seals, 0);
      expect(await store.file.readAsBytes(), original);
      released(requests.single);
      intercept = null;
      await store.updateRecord(session, indices.first, {'retry': true});
    },
  );

  for (final bad in [
    'duplicate',
    'negative',
    'outside',
    'too-many',
    'domain',
  ]) {
    test(
      'malformed selection $bad rejects before a write and releases copies',
      () async {
        late RecordReadRequest invalid;
        intercept = (request) {
          invalid = RecordReadRequest(
            path: request.path,
            layout: request.layout,
            memoryPower: request.memoryPower,
            slot: request.slot,
            archiveId: request.archiveId,
            slotImage: request.slotImage,
            privateKey: Uint8List.fromList(request.privateKey),
            shareCode: request.shareCode,
            authorCode: request.authorCode,
            ownedSeeds: {
              for (final e in request.ownedSeeds.entries)
                e.key: Uint8List.fromList(e.value),
            },
            unreadable: const {},
            trustedAuthors: const {},
            verifyDocuments: bad == 'domain',
            selected: switch (bad) {
              'duplicate' => [indices.first, indices.first],
              'negative' => [-1],
              'outside' => [store.recordSlots],
              'too-many' => List.generate(11, (i) => i),
              _ => [indices.first],
            },
          );
          return RecordReadJob.start(invalid);
        };
        final original = await store.file.readAsBytes();
        await expectLater(
          store.updateRecord(session, indices.first, {'new': true}),
          throwsArgumentError,
        );
        expect(seals, 0);
        expect(await store.file.readAsBytes(), original);
        released(requests.single);
        released(invalid);
      },
    );
  }
}
