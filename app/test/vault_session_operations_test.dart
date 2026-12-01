import 'dart:async';
import 'dart:io';

import 'package:app/core/archive_file.dart';

import 'package:app/core/deniable_store.dart';
import 'package:app/core/diary_entry.dart';
import 'package:app/core/holiday_ics.dart';
import 'package:app/core/independent_vault.dart';
import 'package:app/core/recovery_policy.dart';
import 'package:app/core/recovery_card.dart';
import 'package:app/core/record_snapshot.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

class PackageIO extends ArchiveFileIO {
  Future<void> Function()? afterFlush;
  @override
  Future<void> flush(RandomAccessFile output) async {
    await super.flush(output);
    final pause = afterFlush;
    afterFlush = null;
    await pause?.call();
  }
}

class PausableStore extends DeniableStore {
  PausableStore(super.file, {super.fileIO})
    : super(
        memoryPower: 12,
        spaceSlots: 4,
        recordSlots: 16,
        spaceBytes: 8192,
        recordBytes: 8192,
      );
  Future<void> Function()? afterRead;
  int readCount = 0;
  String? failPassword;
  final opened = <SpaceSession>[];
  @override
  Future<RecordSnapshot> readSnapshot(SpaceSession session) async {
    readCount++;
    final result = await super.readSnapshot(session);
    final pause = afterRead;
    afterRead = null;
    if (pause != null) await pause();
    return result;
  }

  @override
  Future<SpaceSession?> open(
    String password, {
    void Function()? ensureCurrent,
  }) async {
    if (password == failPassword) {
      throw const FileSystemException('injected open failure');
    }
    final result = await super.open(password, ensureCurrent: ensureCurrent);
    if (result != null) opened.add(result);
    return result;
  }
}

void main() {
  late Directory dir;
  late PausableStore store;
  late IndependentVault vault;
  late PackageIO io;
  const password = 'independent-private-password-123456';
  const second = 'another-independent-password-123456';
  DiaryEntry entry(String body) => DiaryEntry(
    id: 'a',
    type: '日记',
    title: '时序测试',
    body: body,
    tags: '',
    date: '2026-11-12',
    pinned: false,
  );
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('vault_operations_');
    io = PackageIO();
    store = PausableStore(File('${dir.path}/diary.spaces'), fileIO: io);
    await store.initialize(
      creationPassword: 'synthetic-creation-credential-v5',
      initialPassword: password,
    );
    vault = IndependentVault(store, recoveryPolicy: RecoveryPolicy.available);
    await vault.unlock(password);
    await vault.putEntry(entry('original'));
  });
  tearDown(() async {
    vault.lock();
    for (final session in store.opened) {
      session.dispose();
    }
    await dir.delete(recursive: true);
  });

  test(
    'queued refreshes are serialized and lock never publishes the old snapshot',
    () async {
      final started = Completer<void>();
      final gate = Completer<void>();
      store.afterRead = () async {
        started.complete();
        await gate.future;
      };
      final before = store.readCount;
      final first = vault.listEntries();
      final queued = vault.listEntries();
      final checks = [
        expectLater(first, throwsA(isA<VaultException>())),
        expectLater(queued, throwsA(isA<VaultException>())),
      ];
      await started.future;
      expect(store.readCount, before + 1);
      vault.lock();
      expect(vault.canManage('a'), isFalse);
      final public = vault.enterFree();
      gate.complete();
      await Future.wait(checks);
      await public;
      expect(await vault.listEntries(), isEmpty);
      expect(vault.authorCodeFor('a'), isNull);
    },
  );
  test(
    'delete queued behind edit applies to the new text, not cached old text',
    () async {
      final changed = vault.putEntry(entry('new text'));
      final deleted = vault.deleteEntry('a');
      await Future.wait([changed, deleted]);
      expect((await vault.listEntries(trash: true)).single.body, 'new text');
    },
  );
  test(
    'editing an ID immediately after login replaces instead of duplicating it',
    () async {
      vault.lock();
      await vault.unlock(password);
      await vault.putEntry(entry('after login'));
      expect((await vault.listEntries()).single.body, 'after login');
      expect(await store.listRecords(vault.session!), hasLength(1));
    },
  );
  test(
    'concurrent holiday merges keep both updates in the private space',
    () async {
      await Future.wait([
        vault.importHolidays([
          ImportedHoliday(date: DateTime(2026, 1, 1), title: 'a', yearly: true),
        ]),
        vault.importHolidays([
          ImportedHoliday(date: DateTime(2026, 2, 1), title: 'b', yearly: true),
        ]),
      ]);
      expect(
        (await vault.importedHolidays()).map((h) => h.title),
        containsAll(['a', 'b']),
      );
      await vault.enterFree();
      expect(await vault.importedHolidays(), isEmpty);
      await vault.unlock(password);
      expect(await vault.importedHolidays(), hasLength(2));
    },
  );
  test('locking after package encryption cancels delivery before creating the destination', () async {
    final destination = File('${dir.path}/new.package');
    final started = Completer<void>();
    final gate = Completer<void>();
    io.afterFlush = () async {
      started.complete();
      await gate.future;
    };
    final exporting = vault.exportVisiblePackage(destination, second);
    final check = expectLater(exporting, throwsA(isA<VaultException>()));
    await started.future;
    vault.lock();
    gate.complete();
    await check;
    expect(await destination.exists(), isFalse);
  });
  test(
    'failed validation invalidates the old cached permission snapshot',
    () async {
      final physical = (await store.listRecords(vault.session!)).single;
      await store.updateRecord(vault.session!, physical.index, {
        'unsupported': true,
      });
      await expectLater(vault.listEntries(), throwsA(isA<VaultException>()));
      expect(vault.canManage('a'), isFalse);
      expect(vault.authorCodeFor('a'), isNull);
      expect(vault.recipients('a'), isEmpty);
    },
  );

  test('recovery card cleanup includes first temporary session when second open fails', () async {
    final initialCount = store.opened.length;
    store.failPassword = second;
    await expectLater(
      vault.createRecoveryCard(
        RecoverySetup(
          ownPassword: password,
          questions: RecoveryQuestions('q1', 'q2'),
          proof: RecoveryProof(
            sourcePassword: second,
            firstAnswer: 'independent-answer-one-123456',
            secondAnswer: 'independent-answer-two-654321',
          ),
        ),
      ),
      throwsA(isA<FileSystemException>()),
    );
    expect(store.opened.length, initialCount + 1);
    expect(
      () => store.preferences(store.opened.last),
      throwsA(isA<VaultException>()),
    );
    expect(vault.unlocked, isTrue);
    expect((await vault.listEntries()).single.body, 'original');
  });
}
