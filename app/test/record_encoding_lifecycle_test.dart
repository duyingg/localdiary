import 'dart:async';
import 'dart:io';

import 'package:app/core/deniable_store.dart';
import 'package:app/core/diary_entry.dart';
import 'package:app/core/independent_vault.dart';
import 'package:app/core/record_encoding.dart';
import 'package:app/core/record_version.dart';
import 'package:app/core/recovery_policy.dart';
import 'package:app/core/vault_exception.dart';
import 'package:app/core/visible_package.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fault_archive_io.dart';

class _CountingIO extends FaultIO {
  _CountingIO(this.archive);
  final File archive;
  int replacements = 0;
  @override
  Future<void> replace(File staged, File destination) async {
    await super.replace(staged, destination);
    if (await FileSystemEntity.identical(destination.path, archive.path)) {
      replacements++;
    }
  }
}

class _CountingStore extends DeniableStore {
  _CountingStore(super.file, _CountingIO io)
    : super(
        fileIO: io,
        memoryPower: 12,
        spaceSlots: 4,
        recordSlots: 16,
        spaceBytes: 8192,
        recordBytes: 8192,
      );
  int attempts = 0;
  @override
  Future<List<int>> replaceRecords(
    SpaceSession session,
    List<int> previous,
    List<Map<String, dynamic>> contents, {
    List<String>? recipients,
    String? clearRecoveryDraftId,
    EditTarget? precondition,
  }) {
    attempts++;
    return super.replaceRecords(
      session,
      previous,
      contents,
      recipients: recipients,
      clearRecoveryDraftId: clearRecoveryDraftId,
      precondition: precondition,
    );
  }
}

void main() {
  const password = 'synthetic-encoding-owner-password';
  const packagePassword = 'synthetic-encoding-package-password';
  late Directory directory;
  late _CountingIO io;
  late _CountingStore store;
  late IndependentVault vault;

  RecordBatchEncoder? intercept;
  RecordEncodingRequest? captured;
  var encodings = 0;
  DiaryEntry entry(String id, String body) => DiaryEntry(
    id: id,
    type: '日记',
    title: 'synthetic $id',
    body: body,
    tags: '',
    date: '2026-11-15',
    pinned: false,
  );
  void resetCounters() {
    io.replacements = io.writes = io.copies = store.attempts = encodings = 0;
    captured = null;
  }

  setUp(() async {
    intercept = null;
    directory = await Directory.systemTemp.createTemp(
      'record_encoding_lifecycle_',
    );
    io = _CountingIO(File('${directory.path}/test.spaces'));
    store = _CountingStore(io.archive, io);
    await store.initialize(
      creationPassword: 'synthetic-creation-credential-v5',
      initialPassword: password,
    );
    vault = IndependentVault(
      store,
      recoveryPolicy: RecoveryPolicy.available,
      encodeRecords: (request) {
        encodings++;
        captured = request;
        return (intercept ?? encodeRecordBatch)(request);
      },
    );
    await vault.unlock(password);
    await vault.putEntry(entry('original', 'old body'));
    resetCounters();
  });
  tearDown(() async {
    vault.lock();
    final actual = Directory(await directory.resolveSymbolicLinks());
    if (await actual.parent.resolveSymbolicLinks() !=
            await Directory.systemTemp.resolveSymbolicLinks() ||
        !actual.uri.pathSegments
            .where((s) => s.isNotEmpty)
            .last
            .startsWith('record_encoding_lifecycle_')) {
      throw StateError('refusing cleanup outside owned temporary directory');
    }
    await actual.delete(recursive: true);
  });
  Future<File> package(List<DiaryEntry> entries) async {
    final file = File('${directory.path}/source.package');
    await store.writeVisiblePackage(
      file,
      VisiblePackage(entries),
      packagePassword,
    );
    return file;
  }

  test(
    'locking during encoding prevents even queuing a store replacement',
    () async {
      final before = await store.file.readAsBytes();
      final ready = Completer<void>(), release = Completer<void>();
      intercept = (request) async {
        final result = await encodeRecordBatch(request);
        ready.complete();
        await release.future;
        return result;
      };
      final rejected = expectLater(
        vault.putEntry(entry('original', 'late body')),
        throwsA(isA<VaultException>()),
      );
      await ready.future;
      vault.lock();
      release.complete();
      await rejected;
      expect(store.attempts, 0);
      expect(io.replacements, 0);
      expect(await store.file.readAsBytes(), before);
      await vault.unlock(password);
      expect((await vault.listEntries()).single.body, 'old body');
    },
  );

  test('encoding startup failure preserves the checkpoint and retry clears it after commit', () async {
    final original = (await vault.listEntries()).single;
    final binding = vault.edit(
      vault.targetFor(original),
      checkpointId: original.id,
    );
    final edited = entry(original.id, 'unsaved body');
    await vault.checkpointDraft(binding.capture(edited));
    final before = await store.file.readAsBytes();
    resetCounters();
    intercept = (_) => throw StateError('injected encoding startup failure');
    await expectLater(binding.save(edited), throwsStateError);
    expect(store.attempts, 0);
    expect(io.replacements, 0);
    expect(await store.file.readAsBytes(), before);
    expect(store.recoveryDraft(vault.session!)!.entry.body, 'unsaved body');
    intercept = null;
    await binding.save(edited);
    expect(io.replacements, 1);
    expect(store.recoveryDraft(vault.session!), isNull);
    expect((await vault.listEntries()).single.body, 'unsaved body');
  });

  test('a later document exhausting aggregate block capacity never partially imports', () async {
    final source = await package([
      entry('one', 'x' * 6000),
      entry('two', 'y' * 6000),
    ]);
    final before = await store.file.readAsBytes();
    await expectLater(
      vault.importVisiblePackage(source, packagePassword),
      throwsA(isA<VaultException>()),
    );
    expect(captured!.records, hasLength(2));
    expect(captured!.capacity, 3);
    expect(encodings, 1);
    expect(store.attempts, 0);
    expect(io.replacements, 0);
    expect(await store.file.readAsBytes(), before);
    expect((await vault.listEntries()).single.id, 'original');
  });

  test(
    'an import locked after batch encoding cannot enter the store queue',
    () async {
      final source = await package([entry('one', 'one'), entry('two', 'two')]);
      final before = await store.file.readAsBytes();
      final ready = Completer<void>(), release = Completer<void>();
      intercept = (request) async {
        final result = await encodeRecordBatch(request);
        ready.complete();
        await release.future;
        return result;
      };
      final rejected = expectLater(
        vault.importVisiblePackage(source, packagePassword),
        throwsA(isA<VaultException>()),
      );
      await ready.future;
      vault.lock();
      release.complete();
      await rejected;
      expect(encodings, 1);
      expect(store.attempts, 0);
      expect(await store.file.readAsBytes(), before);
    },
  );

  test('another login writing during encoding cannot be overwritten by the old plan', () async {
    final ready = Completer<void>(), release = Completer<void>();
    intercept = (request) async {
      final result = await encodeRecordBatch(request);
      ready.complete();
      await release.future;
      return result;
    };
    final rejected = expectLater(
      vault.putEntry(entry('original', 'stale body')),
      throwsA(isA<VaultException>()),
    );
    await ready.future;
    final otherStore = DeniableStore(
      store.file,
      memoryPower: 12,
      spaceSlots: 4,
      recordSlots: 16,
      spaceBytes: 8192,
      recordBytes: 8192,
    );
    final other = IndependentVault(
      otherStore,
      recoveryPolicy: RecoveryPolicy.available,
    );
    try {
      await other.unlock(password);
      await other.putEntry(entry('original', 'newer body'));
    } finally {
      other.lock();
      release.complete();
    }
    await rejected;
    expect(io.replacements, 0);
    vault.lock();
    await vault.unlock(password);
    expect((await vault.listEntries()).single.body, 'newer body');
  });

  test('a complete import encodes one batch and commits once with new record identities', () async {
    final entries = [entry('source-one', 'one'), entry('source-two', 'two')];
    final source = await package(entries);
    expect(await vault.importVisiblePackage(source, packagePassword), 2);
    expect(encodings, 1);
    expect(store.attempts, 1);
    expect(io.replacements, 1);
    expect(captured!.records, hasLength(2));
    final actual =
        (await vault.listEntries()).where((v) => v.id != 'original').toList()
          ..sort((a, b) => a.title.compareTo(b.title));
    for (var i = 0; i < entries.length; i++) {
      expect(actual[i].id, isNot(entries[i].id));
      expect(actual[i].toJson(), {...entries[i].toJson(), 'id': actual[i].id});
    }
    expect(vault.session!.remainingRecordCapacity, 1);
  });

  test('invalid entry data is rejected by background validation before store access', () async {
    final before = await store.file.readAsBytes();
    final invalid = DiaryEntry(
      id: 'original',
      type: 'bad type',
      title: '',
      body: '',
      tags: '',
      date: '2026-11-15',
      pinned: false,
    );
    await expectLater(vault.putEntry(invalid), throwsA(isA<VaultException>()));
    expect(encodings, 1);
    expect(store.attempts, 0);
    expect(await store.file.readAsBytes(), before);
  });

  test(
    'large shared records still reject unauthorized editing with a vault error',
    () async {
      const otherPassword = 'synthetic-other-encoding-password';
      await store.createSpace(
        'synthetic-creation-credential-v5',
        otherPassword,
        'other',
      );
      final other = IndependentVault(
        store,
        recoveryPolicy: RecoveryPolicy.available,
      );
      try {
        await other.unlock(otherPassword);
        await other.putEntry(entry('shared', 'x' * 10000));
        await other.setAccess('shared', [vault.shareCode], true);
        final shared = (await vault.listEntries()).singleWhere(
          (v) => v.id == 'shared',
        );
        final before = await store.file.readAsBytes();
        resetCounters();
        await expectLater(
          vault.putEntry(shared),
          throwsA(isA<VaultException>()),
        );
        expect(io.replacements, 0);
        expect(await store.file.readAsBytes(), before);
      } finally {
        other.lock();
      }
    },
  );
}
