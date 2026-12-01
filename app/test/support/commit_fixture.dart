import 'dart:io';

import 'package:app/core/deniable_store.dart';
import 'package:app/core/diary_entry.dart';
import 'package:app/core/independent_vault.dart';
import 'package:app/core/recovery_policy.dart';
import 'package:app/core/record_snapshot.dart';

import 'fault_archive_io.dart';

class CommitIO extends FaultIO {
  int replacements = 0;
  Future<void> Function()? afterReplace;
  @override
  Future<void> replace(File staged, File destination) async {
    await super.replace(staged, destination);
    replacements++;
    final hook = afterReplace;
    afterReplace = null;
    await hook?.call();
  }
}

class CommitStore extends DeniableStore {
  CommitStore(super.file, CommitIO io)
    : super(
        fileIO: io,
        memoryPower: 12,
        spaceSlots: 4,
        recordSlots: 16,
        spaceBytes: 8192,
        recordBytes: 8192,
      );
  bool failReads = false;
  bool failOpens = false;
  int opens = 0;
  int reads = 0;
  @override
  Future<SpaceSession?> open(
    String password, {
    void Function()? ensureCurrent,
  }) async {
    opens++;
    if (failOpens) throw const FileSystemException('injected open failure');
    return super.open(password, ensureCurrent: ensureCurrent);
  }

  @override
  Future<RecordSnapshot> readSnapshot(SpaceSession session) async {
    reads++;
    if (failReads) throw const FileSystemException('injected readback failure');
    return super.readSnapshot(session);
  }
}

DiaryEntry commitEntry(String body, {String id = 'record'}) => DiaryEntry(
  id: id,
  type: '日记',
  title: '原始标题',
  body: body,
  tags: '',
  date: '2026-11-12',
  pinned: false,
);

class CommitFixture {
  CommitFixture._(this.directory, this.io, this.store, this.vault);
  static const password = 'commit-private-password-123456789';
  final Directory directory;
  final CommitIO io;
  final CommitStore store;
  final IndependentVault vault;
  static Future<CommitFixture> create() async {
    final directory = await Directory.systemTemp.createTemp(
      'commit_lifecycle_',
    );
    final io = CommitIO();
    final store = CommitStore(File('${directory.path}/diary.spaces'), io);

    await store.initialize(
      creationPassword: 'synthetic-creation-credential-v5',
      initialPassword: password,
    );
    final vault = IndependentVault(
      store,
      recoveryPolicy: RecoveryPolicy.available,
    );
    await vault.load();
    await vault.unlock(password);
    await vault.putEntry(commitEntry('original'));
    return CommitFixture._(directory, io, store, vault);
  }

  Future<void> dispose() async {
    vault.lock();
    await directory.delete(recursive: true);
  }
}
