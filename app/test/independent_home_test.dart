import 'dart:io';

import 'package:app/core/deniable_store.dart';
import 'package:app/core/file_guard.dart';
import 'package:app/core/diary_entry.dart';
import 'package:app/core/independent_vault.dart';
import 'package:app/core/recovery_policy.dart';
import 'package:app/ui/independent_home.dart';
import 'package:app/ui/home_page.dart';
import 'package:app/ui/entry_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> ioFrames(WidgetTester tester, {int count = 30}) async {
  for (var i = 0; i < count; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(tester.takeException(), isNull);
}

Future<void> waitForView(WidgetTester tester, Finder finder) async {
  final deadline = Stopwatch()..start();
  bool ready() =>
      finder.evaluate().isNotEmpty &&
      find.byType(LinearProgressIndicator).evaluate().isEmpty &&
      find.byType(CircularProgressIndicator).evaluate().isEmpty;
  while (!ready() && deadline.elapsed < const Duration(seconds: 10)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    expect(tester.takeException(), isNull);
  }
  expect(
    ready(),
    isTrue,
    reason: 'Expected requested view after startup I/O finished',
  );
  expect(finder, findsWidgets);
}

Future<void> disposeFixture(WidgetTester tester, Directory directory) async {
  await tester.pumpWidget(const SizedBox.shrink());
  // Disposal revokes UI intents immediately; already submitted native I/O can
  // finish later. Drive those continuations before removing this owned fixture.
  // Retry only Windows sharing violations, and fail if a handle stays leaked.
  final deadline = Stopwatch()..start();
  while (true) {
    // runAsync reports escaped exceptions to Flutter rather than rethrowing
    // them here, so carry the original failure/stack out of its callback.
    final outcome = await tester.runAsync<({Object? error, StackTrace? stack})>(
      () async {
        try {
          if (await directory.exists()) {
            final root = Directory(
              await Directory.systemTemp.resolveSymbolicLinks(),
            );
            if (!await FileGuard.directChild(
              root,
              directory,
              FileSystemEntityType.directory,
            )) {
              throw StateError('fixture cleanup path escaped');
            }
            await directory.delete(recursive: true);
          }
          return (error: null, stack: null);
        } catch (error, stack) {
          return (error: error, stack: stack);
        }
      },
    );
    expect(outcome, isNotNull);
    final error = outcome!.error;
    if (error == null) return;
    if (error is! FileSystemException ||
        error.osError?.errorCode != 32 ||
        deadline.elapsed > const Duration(seconds: 5)) {
      Error.throwWithStackTrace(error, outcome.stack!);
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    expect(tester.takeException(), isNull);
  }
}

void main() {
  const password = '页面恢复回归验证的独立长密码-A123456';
  Future<(Directory, DeniableStore)> fixture() async {
    final dir = await Directory.systemTemp.createTemp('full_ui_v3_');
    final store = DeniableStore(
      File('${dir.path}/diary.spaces'),

      memoryPower: 12,
      spaceSlots: 8,
      recordSlots: 16,
      spaceBytes: 8192,
      recordBytes: 8192,
    );
    await store.initialize(
      creationPassword: 'synthetic-creation-credential-v5',
      initialPassword: password,
    );
    await RecoveryPolicyStore(File('${dir.path}/recovery-policy.json'))
        .choose(RecoveryPolicy.available);
    return (dir, store);
  }

  testWidgets(
    'existing v3 archive still requires an explicit global recovery choice',
    (tester) async {
      final (dir, store) = (await tester.runAsync(fixture))!;
      addTearDown(() => disposeFixture(tester, dir));
      final policy = File('${dir.path}/recovery-policy.json');
      await tester.runAsync(policy.delete);
      await tester.pumpWidget(
        MaterialApp(home: IndependentHome(initialStore: store)),
      );
      await waitForView(tester, find.text('选择整个程序的密码找回方式'));
      expect(find.text('选择整个程序的密码找回方式'), findsOneWidget);
      expect(await tester.runAsync(policy.exists), isFalse);
      await tester.tap(find.text('密码不可找回'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确定并继续'));
      await waitForView(tester, find.text('日常会话'));
      expect(find.byType(HomePage), findsOneWidget);
      expect(
        await tester.runAsync(() => RecoveryPolicyStore(policy).read()),
        RecoveryPolicy.unavailable,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'clean first launch chooses one recovery mode for the whole app',
    (tester) async {
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('policy_first_run_'),
      ))!;
      addTearDown(() => disposeFixture(tester, dir));
      final store = DeniableStore.independent(
        File('${dir.path}/diary.spaces'),
        memoryPower: 12,
      );
      await tester.pumpWidget(
        MaterialApp(home: IndependentHome(initialStore: store)),
      );
      await waitForView(tester, find.text('选择整个程序的密码找回方式'));
      expect(find.text('选择整个程序的密码找回方式'), findsOneWidget);
      await tester.tap(find.text('密码不可找回'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('返回选择'));
      await tester.pumpAndSettle();
      expect(
        await tester.runAsync(
          () => File('${dir.path}/recovery-policy.json').exists(),
        ),
        isFalse,
      );
      await tester.tap(find.text('密码不可找回'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确定并继续'));
      await waitForView(tester, find.text('现在创建私人密码空间'));
      expect(find.text('现在创建私人密码空间'), findsOneWidget);
      expect(find.text('私人空间密码'), findsNothing);
      final policy = await tester.runAsync(
        () => File('${dir.path}/recovery-policy.json').readAsString(),
      );
      expect(policy, contains('unavailable'));
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'old archive files have no entry point and do not block new setup',
    (tester) async {
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('strict_legacy_'),
      ))!;
      addTearDown(() => disposeFixture(tester, dir));
      await tester.runAsync(() async {
        await RecoveryPolicyStore(File('${dir.path}/recovery-policy.json'))
            .choose(RecoveryPolicy.unavailable);
        await File('${dir.path}/diary.vault').writeAsString('{}');
      });
      final store = DeniableStore.independent(
        File('${dir.path}/diary.spaces'),
        memoryPower: 12,
      );
      await tester.pumpWidget(
        MaterialApp(home: IndependentHome(initialStore: store)),
      );
      await waitForView(tester, find.text('建立你的记录空间'));
      expect(find.text('打开旧版档案（不隐藏等级数量）'), findsNothing);
      expect(find.text('建立你的记录空间'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'failed login clears the old view and provides a recoverable locked state',
    (tester) async {
      final (dir, store) = (await tester.runAsync(fixture))!;
      addTearDown(() => disposeFixture(tester, dir));
      final vault = IndependentVault(
        store,
        recoveryPolicy: RecoveryPolicy.available,
      );
      await tester.runAsync(() async {
        await vault.load();
        await vault.enterFree();
        await vault.putEntry(
          DiaryEntry(
            id: 'public',
            type: '便签',
            title: '上次会话内容',
            body: 'daily',
            tags: '',
            date: '2026-11-12',
            pinned: false,
          ),
        );
      });
      await tester.pumpWidget(MaterialApp(home: HomePage(initialVault: vault)));
      await waitForView(tester, find.text('上次会话内容'));
      expect(find.text('上次会话内容'), findsWidgets);
      await tester.tap(find.text('日常会话').first);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextField).first,
        'wrong-password-123456',
      );
      await tester.pump();
      await tester.tap(find.text('进入'));
      await ioFrames(tester, count: 80);
      expect(vault.unlocked, isFalse);
      expect(find.text('上次会话内容'), findsNothing);
      expect(find.text('返回日常会话'), findsOneWidget);
      await tester.tap(find.text('返回日常会话'));
      await waitForView(tester, find.text('上次会话内容'));
      expect(vault.isFree, isTrue);
      expect(find.text('上次会话内容'), findsWidgets);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('damaged archive keeps the encrypted backup recovery entrance', (
    tester,
  ) async {
    final dir = (await tester.runAsync(
      () => Directory.systemTemp.createTemp('damaged_archive_'),
    ))!;
    addTearDown(() => disposeFixture(tester, dir));
    final store = DeniableStore.independent(
      File('${dir.path}/diary.spaces'),
      memoryPower: 12,
    );
    await tester.runAsync(() async {
      await RecoveryPolicyStore(File('${dir.path}/recovery-policy.json'))
          .choose(RecoveryPolicy.available);
      await store.file.writeAsBytes([1]);
    });
    await tester.pumpWidget(
      MaterialApp(home: IndependentHome(initialStore: store)),
    );
    await waitForView(tester, find.text('恢复记录空间'));
    expect(find.text('恢复记录空间'), findsOneWidget);
    expect(find.text('从加密备份恢复'), findsOneWidget);
    expect(find.text('创建档案并进入日常记录'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('record read failure keeps backup recovery available', (
    tester,
  ) async {
    final (dir, store) = (await tester.runAsync(fixture))!;
    addTearDown(() => disposeFixture(tester, dir));
    final vault = IndependentVault(
      store,
      recoveryPolicy: RecoveryPolicy.available,
    );
    await tester.runAsync(() async {
      await vault.load();
      await vault.enterFree();
      await store.file.writeAsBytes([1]);
    });
    await tester.pumpWidget(MaterialApp(home: HomePage(initialVault: vault)));
    await ioFrames(tester);
    expect(find.text('无法打开日记库'), findsOneWidget);
    expect(find.text('从加密备份恢复'), findsOneWidget);
    await tester.tap(find.text('返回日常会话'));
    await ioFrames(tester);
    expect(find.text('切换密码'), findsOneWidget);
    expect(find.textContaining('锁定时保存失败'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'default entrance restores five pages, settings sheets, help and full editor',
    (tester) async {
      final (dir, store) = (await tester.runAsync(fixture))!;
      addTearDown(() => disposeFixture(tester, dir));
      await tester.pumpWidget(
        MaterialApp(home: IndependentHome(initialStore: store)),
      );
      await waitForView(tester, find.text('设置'));
      for (final label in ['待办', '连载', '日历', '设置', '记录']) {
        await tester.tap(find.text(label).last);
        await ioFrames(tester);
        expect(tester.takeException(), isNull);
      }
      await tester.tap(find.text('设置').last);
      await ioFrames(tester);
      await tester.tap(find.text('空间名称'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('更改空间名称'), findsOneWidget);
      await tester.tap(find.text('保存'));
      await ioFrames(tester);
      await tester.scrollUntilVisible(find.text('使用帮助'), 200);
      await tester.tap(find.text('使用帮助'));
      await tester.pumpAndSettle();
      expect(find.text('双问题找回'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.text('记录').last);
      await ioFrames(tester);
      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('日记').last);
      await tester.pumpAndSettle();
      expect(find.byType(EntryEditor), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('内容'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'continued IME input in a settings sheet prevents idle locking; real idle still locks',
    (tester) async {
      final (dir, store) = (await tester.runAsync(fixture))!;
      addTearDown(() => disposeFixture(tester, dir));
      final vault = IndependentVault(
        store,
        recoveryPolicy: RecoveryPolicy.available,
      );
      await tester.runAsync(() async {
        await vault.load();
        await vault.unlock(password);
        await vault.setIdleMinutes(1);
      });
      var now = DateTime(2026, 10, 12, 12);
      await tester.pumpWidget(
        MaterialApp(
          home: HomePage(initialVault: vault, now: () => now),
        ),
      );
      await waitForView(tester, find.text('设置'));
      await tester.tap(find.text('设置').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('空间名称'));
      await tester.pumpAndSettle();
      for (var i = 0; i < 5; i++) {
        now = now.add(const Duration(seconds: 40));
        await tester.enterText(find.byType(TextField), '持续编辑$i');
        await tester.pump(const Duration(seconds: 15));
        expect(find.text('更改空间名称'), findsOneWidget);
        expect(vault.isFree, isFalse);
      }
      now = now.add(const Duration(seconds: 80));
      await tester.pump(const Duration(seconds: 15));
      await waitForView(tester, find.text('日常会话'));
      expect(vault.isFree, isTrue);
      expect(find.text('更改空间名称'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'legacy file remains unchanged; private space is optional on setup',
    (tester) async {
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('legacy_gate_'),
      ))!;
      addTearDown(() => disposeFixture(tester, dir));
      final old = File('${dir.path}/diary.vault');
      const original = '{"format":1,"levels":[{},{}]}';
      await tester.runAsync(() => old.writeAsString(original));
      await tester.runAsync(
        () =>
            RecoveryPolicyStore(File('${dir.path}/recovery-policy.json'))
                .choose(RecoveryPolicy.available),
      );
      final store = DeniableStore.independent(
        File('${dir.path}/diary.spaces'),
        memoryPower: 12,
      );
      await tester.pumpWidget(
        MaterialApp(home: IndependentHome(initialStore: store)),
      );
      await waitForView(tester, find.text('现在创建私人密码空间'));
      expect(find.text('现在创建私人密码空间'), findsOneWidget);
      expect(find.text('私人空间密码'), findsNothing);
      await tester.tap(find.text('现在创建私人密码空间'));
      await tester.pumpAndSettle();
      expect(find.text('私人空间密码'), findsOneWidget);
      expect(find.text('再次输入密码'), findsOneWidget);
      expect(find.text('打开旧版档案（不隐藏等级数量）'), findsNothing);
      expect(await tester.runAsync(old.readAsString), original);
      expect(await tester.runAsync(store.file.exists), isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
