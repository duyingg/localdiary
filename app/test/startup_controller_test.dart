import 'dart:async';

import 'package:app/core/deniable_store.dart';
import 'package:app/core/recovery_policy.dart';
import 'package:app/core/vault_exception.dart';
import 'package:app/ui/startup_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/commit_fixture.dart';
import 'support/startup_fixture.dart';

const password = 'startup-private-password-123456789';
ArchiveCreation privateInput() => ArchiveCreation.private(
  creationPassword: 'synthetic-creation-credential-v5',
  password: password,
  name: '私人测试',
  confirmation: password,
  exercise: password,
);

void main() {
  late StartupFixture f;
  StartupController? controller;
  setUp(() async {
    f = await StartupFixture.create();
  });
  tearDown(() async {
    if (controller?.isActive == true) controller!.dispose();
    await f.dispose();
  });
  Future<StartupController> start() async {
    controller = f.controller();
    await controller!.start();
    return controller!;
  }

  for (final boundary in ['progress', 'flush']) {
    test(
      'dispose at $boundary discards the staged creation before rename',
      () async {
        final c = await start();
        if (boundary == 'progress') {
          var scheduled = false;
          c.addListener(() {
            if (!scheduled && c.view.progress?.contains('8/16') == true) {
              scheduled = true;
              scheduleMicrotask(c.dispose);
            }
          });
        }
        if (boundary == 'flush') f.io.onFlush = () async => c.dispose();
        expect(await c.create(privateInput()), isFalse);
        expect(f.io.replacements, 0);
        expect(await f.store.file.exists(), isFalse);
        expect(
          f.directory.listSync().where((p) => p.path.endsWith('.tmp')),
          isEmpty,
        );
      },
    );
  }

  test(
    'dispose after atomic rename preserves the creation acknowledgement',
    () async {
      final c = await start();
      f.io.afterReplace = () async => c.dispose();
      expect(await c.create(privateInput()), isTrue);
      expect(f.io.replacements, 1);
      final opened = await f.store.open(password);
      expect(opened?.name, '私人测试');
      opened?.dispose();
      expect(c.vault, isNull);
    },
  );

  test(
    'verification failure retains commit and every retry only reopens',
    () async {
      final c = await start();
      f.io.afterReplace = () async => f.store.failOpens = true;
      expect(await c.create(privateInput()), isTrue);
      expect(c.view.commit, StartupCommit.created);
      expect(c.view.archiveExists, isTrue);
      expect(c.view.error, contains('无需再次创建'));
      expect(await c.create(privateInput()), isFalse);
      await c.start();
      expect(c.view.error, contains('无需再次创建'));
      f.store.failOpens = false;
      await c.start();
      expect(c.view.phase, StartupPhase.ready);
      expect(f.io.replacements, 1);
    },
  );

  test('failed file replacement leaves setup retryable with no acknowledged archive', () async {
    final c = await start();
    f.io.fail = 'replace';
    expect(await c.create(privateInput()), isFalse);
    expect(c.view.commit, StartupCommit.none);
    expect(await f.store.file.exists(), isFalse);
    f.io.fail = null;
    expect(await c.create(privateInput()), isTrue);
    expect(f.io.replacements, 1);
  });

  test(
    'a competing created archive is discovered and never overwritten',
    () async {
      final c = await start();
      await f.store.initialize(
        creationPassword: 'synthetic-creation-credential-v5',
        initialPassword: password,
      );
      final bytes = await f.store.file.readAsBytes();
      expect(await c.create(privateInput()), isFalse);
      expect(c.view.archiveExists, isTrue);
      expect(await f.store.file.readAsBytes(), bytes);
      await c.start();
      expect(c.view.phase, StartupPhase.ready);
    },
  );

  test('daily startup defers policy until advanced settings and the choice remains immutable', () async {
    await f.policyFile.delete();
    final c = await start();
    expect(c.view.phase, StartupPhase.setup);
    expect(await c.create(const ArchiveCreation.daily()), isTrue);
    final vault = c.vault!;
    expect(vault.creationSetupPending, isTrue);
    expect(vault.recoveryPolicyConfigured, isFalse);
    expect(await f.policyFile.exists(), isFalse);
    await vault.chooseRecoveryPolicy(RecoveryPolicy.available);
    expect(vault.recoveryPolicyConfigured, isTrue);
    await expectLater(
      vault.chooseRecoveryPolicy(RecoveryPolicy.unavailable),
      throwsA(isA<VaultException>()),
    );
    expect(
      await RecoveryPolicyStore(f.policyFile).read(),
      RecoveryPolicy.available,
    );
  });

  for (final afterCommit in [false, true]) {
    test(
      'policy cancellation ${afterCommit ? 'after' : 'before'} rename preserves the correct acknowledgement',
      () async {
        await f.policyFile.delete();
        final io = CommitIO();
        controller = f.controller(policyIO: io);
        final c = controller!;
        await c.start();
        await c.create(const ArchiveCreation.daily());
        final vault = c.vault!;
        if (afterCommit) {
          io.afterReplace = () async => c.dispose();
        } else {
          io.onFlush = () async => c.dispose();
        }
        final chosen = vault.chooseRecoveryPolicy(RecoveryPolicy.available);
        if (afterCommit) {
          await chosen;
        } else {
          await expectLater(chosen, throwsA(isA<VaultException>()));
        }
        expect(await f.policyFile.exists(), afterCommit);
        expect(io.replacements, afterCommit ? 1 : 0);
      },
    );
  }

  test(
    'malformed policy never falls through to new setup and retry only reads',
    () async {
      await f.policyFile.writeAsString('invalid policy');
      final c = await start();
      expect(c.view.phase, StartupPhase.failure);
      expect(await c.create(privateInput()), isFalse);
      await c.start();
      expect(c.view.phase, StartupPhase.failure);
      expect(await f.policyFile.readAsString(), 'invalid policy');
      expect(f.io.replacements, 0);
    },
  );

  test(
    'late store resolution after disposal does not open or publish a session',
    () async {
      final target = Completer<DeniableStore>();
      controller = StartupController(resolveStore: () => target.future);
      final c = controller!, pending = c.start();
      c.dispose();
      target.complete(f.store);
      await pending;
      expect(c.vault, isNull);
      expect(f.store.opens, 0);
    },
  );

  test(
    'invalid initial credentials fail before any persistence is requested',
    () {
      expect(
        () => ArchiveCreation.private(
          creationPassword: 'synthetic-creation-credential-v5',
          password: password,
          name: 'name',
          confirmation: password,
          exercise: 'wrong',
        ),
        throwsA(isA<VaultException>()),
      );
      expect(
        () => ArchiveCreation.private(
          creationPassword: 'synthetic-creation-credential-v5',
          password: 'short',
          name: 'name',
          confirmation: 'short',
          exercise: 'short',
        ),
        throwsA(isA<VaultException>()),
      );
      expect(
        () => ArchiveCreation.private(
          creationPassword: 'synthetic-creation-credential-v5',
          password: password,
          name: ' ',
          confirmation: password,
          exercise: password,
        ),
        throwsA(isA<VaultException>()),
      );
      expect(f.io.replacements, 0);
    },
  );
}
