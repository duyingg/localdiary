import 'dart:io';

import 'package:app/core/transfer_area.dart';

import 'package:app/core/backup_codec.dart';
import 'package:app/core/vault_exception.dart';
import 'package:app/ui/home_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/commit_fixture.dart';

void main() {
  const secret = 'backup-password-123456789';
  late CommitFixture f;
  late File backup;
  setUp(() async {
    f = await CommitFixture.create();
    backup = File('${f.directory.path}/archive.backup');
    await f.vault.exportBackup(backup, secret);
    await f.vault.putEntry(commitEntry('new content'));
  });
  tearDown(() async => f.dispose());

  test(
    'restore acknowledgement leaves reopening separate and restores records',
    () async {
      final before = f.io.replacements;
      final opens = f.store.opens;
      await f.vault.restoreBackup(backup, secret, CommitFixture.password);
      expect(f.vault.session, isNull);
      expect(f.store.opens, opens);
      expect(f.io.replacements, before + 1);
      expect(f.io.largestWrite, lessThanOrEqualTo(BackupCodec.chunkBytes + 28));
      await f.vault.unlock(CommitFixture.password);
      expect(
        (await f.vault.listEntrySnapshot()).visible.single.body,
        'original',
      );
      final tempRoot = Directory('${f.directory.path}/.runtime-temp');
      expect(
        await tempRoot.list().map((e) => e.uri.pathSegments.last).toList(),
        [TransferArea.coordinatorLock],
      );
    },
  );

  for (final fault in ['write', 'flush', 'copy', 'replace']) {
    test(
      'restore $fault failure preserves the complete current archive',
      () async {
        final original = await f.store.file.readAsBytes();
        f.io.fail = fault;
        await expectLater(
          f.vault.restoreBackup(backup, secret, CommitFixture.password),
          throwsA(isA<FileSystemException>()),
        );
        expect(await f.store.file.readAsBytes(), original);
        expect(
          await Directory('${f.directory.path}/.runtime-temp')
              .list()
              .map((e) => e.uri.pathSegments.last)
              .toList(),
          [TransferArea.coordinatorLock],
        );
      },
    );
  }

  test(
    'wrong private credential and damaged final bytes cannot replace target',
    () async {
      final original = await f.store.file.readAsBytes();
      await expectLater(
        f.vault.restoreBackup(backup, secret, 'wrong-private-password'),
        throwsA(isA<VaultException>()),
      );
      final bytes = await backup.readAsBytes();
      bytes[bytes.length - 1] ^= 1;
      await backup.writeAsBytes(bytes);
      await expectLater(
        f.vault.restoreBackup(backup, secret, CommitFixture.password),
        throwsA(isA<VaultException>()),
      );
      expect(await f.store.file.readAsBytes(), original);
    },
  );

  test(
    'lock before candidate flush aborts restore and preserves original',
    () async {
      final original = await f.store.file.readAsBytes();
      f.io.onFlush = () async => f.vault.lock();
      await expectLater(
        f.vault.restoreBackup(backup, secret, CommitFixture.password),
        throwsA(isA<VaultException>()),
      );
      expect(await f.store.file.readAsBytes(), original);
    },
  );

  test(
    'lock after replacement preserves acknowledgement without a session',
    () async {
      f.io.afterReplace = () async => f.vault.lock();
      await f.vault.restoreBackup(backup, secret, CommitFixture.password);
      expect(f.vault.session, isNull);
      await f.vault.unlock(CommitFixture.password);
      expect(
        (await f.vault.listEntrySnapshot()).visible.single.body,
        'original',
      );
    },
  );

  for (final failure in ['open', 'read']) {
    test(
      'controller reports committed restore on $failure failure; retries never replace',
      () async {
        final controller = HomeController(f.vault, startTimer: false);
        addTearDown(controller.dispose);
        await controller.start();
        f.io.afterReplace = () async {
          f.store.failOpens = failure == 'open';
          f.store.failReads = failure == 'read';
        };
        final before = f.io.replacements;
        expect(
          await controller.restore(backup, secret, CommitFixture.password),
          HomeActionResult.refreshFailed,
        );
        expect(controller.view.failureStage, HomeFailureStage.afterRestore);
        expect(controller.view.error, contains('无需再次导入'));
        expect(controller.view.entries, isEmpty);
        expect(f.io.replacements, before + 1);
        expect(
          await controller.retryRestored(),
          HomeActionResult.refreshFailed,
        );
        expect(controller.view.failureStage, HomeFailureStage.afterRestore);
        f.store.failOpens = false;
        f.store.failReads = false;
        expect(await controller.retryRestored(), HomeActionResult.applied);
        expect(f.vault.isFree, isTrue);
        expect(f.io.replacements, before + 1);
      },
    );
  }

  test(
    'controller disposal just after restore does not reopen or publish',
    () async {
      final controller = HomeController(f.vault, startTimer: false);
      await controller.start();
      final opens = f.store.opens;
      f.io.afterReplace = () async => controller.dispose();
      expect(
        await controller.restore(backup, secret, CommitFixture.password),
        HomeActionResult.detached,
      );
      expect(f.store.opens, opens);
      expect(f.vault.session, isNull);
      await f.vault.unlock(CommitFixture.password);
      expect(
        (await f.vault.listEntrySnapshot()).visible.single.body,
        'original',
      );
    },
  );

  test(
    'rejected restore is distinguished from an acknowledged restore',
    () async {
      final controller = HomeController(f.vault, startTimer: false);
      addTearDown(controller.dispose);
      await controller.start();
      final before = f.io.replacements;
      expect(
        await controller.restore(
          backup,
          'bad password',
          CommitFixture.password,
        ),
        HomeActionResult.rejected,
      );
      expect(controller.view.failureStage, HomeFailureStage.opening);
      expect(f.io.replacements, before);
      expect(await controller.retryRestored(), HomeActionResult.rejected);
    },
  );
}
