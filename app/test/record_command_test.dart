import 'dart:io';

import 'package:app/core/diary_entry.dart';
import 'package:app/core/record_codec.dart';
import 'package:app/core/record_version.dart';
import 'package:app/core/space_metadata.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/commit_fixture.dart';

void main() {
  late CommitFixture f;
  setUp(() async => f = await CommitFixture.create());
  tearDown(() async => f.dispose());
  DiaryEntry deleted() => DiaryEntry.fromJson({
    ...commitEntry('original').toJson(),
    'deleted': true,
  });
  final conflict = throwsA(isA<RecordConflict>());

  test('delete and grant confirmations cannot act on a newer record', () async {
    final command = f.vault.commandFor(commitEntry('original'));
    await f.vault.putEntry(commitEntry('newer'));
    final bytes = await f.store.file.readAsBytes();
    await expectLater(command.delete(), conflict);
    await expectLater(command.setAccess([], true), conflict);
    expect(await f.store.file.readAsBytes(), bytes);
    expect((await f.vault.listEntries()).single.body, 'newer');
  });
  for (final mutation in ['restore', 'redelete', 'reuse']) {
    test(
      'trash confirmation rejects $mutation while preserving the new state',
      () async {
        await f.vault.deleteEntry('record');
        final command = f.vault.commandFor(deleted());
        if (mutation == 'reuse') {
          await f.vault.purgeEntry('record');
          await f.vault.putEntry(commitEntry('original'));
        } else {
          await f.vault.restoreEntry('record');
        }
        if (mutation != 'restore') await f.vault.deleteEntry('record');
        final bytes = await f.store.file.readAsBytes();
        await expectLater(command.purge(), conflict);
        await expectLater(command.restore(), conflict);
        expect(await f.store.file.readAsBytes(), bytes);
      },
    );
  }
  test('permission-only changes invalidate an earlier confirmation', () async {
    final command = f.vault.commandFor(commitEntry('original'));
    await f.vault.setAccess('record', [], true);
    final bytes = await f.store.file.readAsBytes();
    await expectLater(command.delete(), conflict);
    await expectLater(command.setAccess([], true), conflict);
    expect(await f.store.file.readAsBytes(), bytes);
  });
  test(
    'a command cannot borrow a later login or purge an active record',
    () async {
      final command = f.vault.commandFor(commitEntry('original'));
      await expectLater(command.purge(), conflict);
      await expectLater(command.restore(), conflict);
      f.vault.lock();
      await f.vault.unlock(CommitFixture.password);
      final bytes = await f.store.file.readAsBytes();
      await expectLater(command.delete(), throwsA(isA<VaultException>()));
      expect(await f.store.file.readAsBytes(), bytes);
    },
  );
  test(
    'read-only shared records cannot create management capabilities',
    () async {
      final public = (await f.store.open(''))!;
      final code = public.shareCode;
      public.dispose();
      await f.vault.setAccess('record', [code], true);
      await f.vault.enterFree();
      final received = (await f.vault.listEntries()).single;
      expect(f.vault.canManage(received.id), isFalse);
      expect(() => f.vault.commandFor(received), conflict);
    },
  );
  test(
    'successful commands cannot be replayed and do not require readback',
    () async {
      final command = f.vault.commandFor(commitEntry('original'));
      final reads = f.store.reads, commits = f.io.replacements;
      await command.delete();
      await expectLater(command.delete(), conflict);
      expect(f.store.reads, reads);
      expect(f.io.replacements, commits + 1);
      final restoring = f.vault.commandFor(deleted());
      await restoring.restore();
      await expectLater(restoring.restore(), conflict);
      expect(f.store.reads, reads);
      expect(f.io.replacements, commits + 2);
    },
  );
  test(
    'failed purge preserves its checkpoint; retry clears both atomically',
    () async {
      final base = f.vault.targetFor(commitEntry('original')).base;
      await f.vault.deleteEntry('record');
      await f.vault.checkpointDraft(
        RecoveryDraft(entry: commitEntry('draft'), base: base),
      );
      final command = f.vault.commandFor(deleted());
      final before = await f.store.file.readAsBytes();
      f.io.fail = 'replace';
      await expectLater(command.purge(), throwsA(isA<FileSystemException>()));
      expect(await f.store.file.readAsBytes(), before);
      expect(f.store.recoveryDraft(f.vault.session!), isNotNull);
      f.io.fail = null;
      await command.purge();
      expect(f.store.recoveryDraft(f.vault.session!), isNull);
      expect(await f.vault.listEntries(trash: true), isEmpty);
    },
  );
  test(
    'an accepted command remains acknowledged after a post-rename lock',
    () async {
      final command = f.vault.commandFor(commitEntry('original'));
      f.io.afterReplace = () async => f.vault.lock();
      await command.delete();
      await f.vault.unlock(CommitFixture.password);
      expect((await f.vault.listEntries(trash: true)).single.id, 'record');
    },
  );
  test(
    'physical slot reuse is still rejected beneath a stale app snapshot',
    () async {
      final command = f.vault.commandFor(commitEntry('original'));
      final session = f.vault.session!;
      final records = await f.store.listRecords(session);
      final codec = RecordCodec(recordBytes: 8192, maxBlocks: 4);
      await f.store.replaceRecords(
        session,
        [records.single.index],
        await codec.encode(
          commitEntry('other', id: 'other'),
          revision: 'slot-reuse',
          version: 1,
        ),
      );
      final bytes = await f.store.file.readAsBytes();
      await expectLater(command.delete(), throwsA(isA<EditConflict>()));
      await expectLater(
        command.setAccess([], true),
        throwsA(isA<EditConflict>()),
      );
      expect(await f.store.file.readAsBytes(), bytes);
    },
  );
}
