import 'dart:async';
import 'dart:typed_data';

import 'package:app/core/recovery_card.dart';
import 'package:app/core/vault_exception.dart';
import 'package:app/ui/home_page.dart';
import 'package:app/ui/pages/advanced_settings_page.dart';
import 'package:app/ui/recovery_page.dart';
import 'package:app/ui/recovery_workflow.dart';
import 'package:app/ui/settings_controller.dart';
import 'package:app/ui/widgets/diary_components.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'credential_prompts_test.dart' as forms;
import 'home_user_flows_test.dart' as flow;
import 'support/commit_fixture.dart';
import 'support/transfer_fixture.dart';

const sourcePassword = 'source-independent-password-123456789';
const answer1 = 'first-independent-answer-123456789';
const answer2 = 'second-independent-answer-987654321';
final setup = RecoverySetup(
  ownPassword: CommitFixture.password,
  questions: RecoveryQuestions('问题一', '问题二'),
  proof: RecoveryProof(
    sourcePassword: sourcePassword,
    firstAnswer: answer1,
    secondAnswer: answer2,
  ),
);

Future<CommitFixture> fixture(WidgetTester tester) async {
  tester.view.physicalSize = const Size(430, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final f = (await tester.runAsync(() async {
    final f = await CommitFixture.create();
    await f.store.createSpace(
      'synthetic-creation-credential-v5',
      sourcePassword,
      '恢复凭据来源',
    );
    return f;
  }))!;
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(f.dispose);
  });
  return f;
}

Future<void> show(
  WidgetTester tester,
  CommitFixture f, {
  required Future<PlatformFile?> Function() pick,
  RecoveryCardSaver? save,
  bool settings = true,
  DateTime Function()? now,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: HomePage(
        initialVault: f.vault,
        now: now,
        pickRecoveryCard: pick,
        saveRecoveryCard: save,
      ),
    ),
  );
  await flow.until(
    tester,
    () => find.byType(NavigationBar).evaluate().isNotEmpty,
  );
  if (settings) {
    await flow.tap(tester, find.text('设置').last);
    await flow.tap(tester, find.text('高级设置'));
  }
}

Future<void> answer(WidgetTester tester, {String first = answer1}) async {
  await flow.until(tester, () => find.text('验证找回凭据').evaluate().isNotEmpty);
  await forms.enter(tester, '配置恢复卡时指定的另一个非空空间密码', sourcePassword);
  await flow.tap(tester, find.text('继续'));
  await flow.until(
    tester,
    () => find.byType(RecoveryPage).evaluate().isNotEmpty,
  );
  expect(find.text('问题一'), findsOneWidget);
  expect(find.text('问题二'), findsOneWidget);
  await forms.enter(tester, '第一个答案', first);
  await forms.enter(tester, '第二个答案', answer2);
  await flow.tap(tester, find.text('继续'));
  await flow.until(
    tester,
    () => find.text('重置目标空间密码与密钥').evaluate().isNotEmpty,
  );
  await forms.enter(tester, '新密码', 'recovered-target-password-456');
  await forms.enter(tester, '再次输入新密码', 'recovered-target-password-456');
  await flow.tap(tester, find.text('确认'));
}

void main() {
  testWidgets(
    'public idle cover ends a stalled recovery read before it can request secrets',
    (tester) async {
      final f = await fixture(tester);
      await tester.runAsync(f.vault.enterFree);
      var now = DateTime(2026, 11, 13);
      final listened = Completer<void>();
      var cancelled = false;
      final stream = StreamController<Uint8List>(
        onListen: listened.complete,
        onCancel: () {
          cancelled = true;
        },
      );
      addTearDown(() async {
        unawaited(stream.close());
        await tester.pump();
      });
      await show(
        tester,
        f,
        settings: false,
        now: () => now,
        pick: () async => StreamSelection(() => stream.stream),
      );
      await flow.tap(tester, find.byType(SessionPill));
      await flow.tap(tester, find.text('忘记密码？'));
      await flow.until(tester, () => listened.isCompleted);
      now = now.add(const Duration(minutes: 6));
      await tester.pump(const Duration(seconds: 16));
      await flow.until(
        tester,
        () => cancelled && find.text('继续查看日常记录').evaluate().isNotEmpty,
      );
      expect(find.text('验证找回凭据'), findsNothing);
      expect(find.text(VaultException.recoveryFailure), findsNothing);
      await flow.tap(tester, find.text('继续查看日常记录'));
      await flow.until(
        tester,
        () => find.byType(NavigationBar).evaluate().isNotEmpty,
      );
      expect(f.vault.isFree, isTrue);
    },
  );

  testWidgets(
    'configure activates a saved card and recovery commits a password reset',
    (tester) async {
      final f = await fixture(tester);
      final before = await tester.runAsync(f.store.file.readAsBytes);
      RecoveryCard? saved;
      var saves = 0;
      await show(
        tester,
        f,
        pick: () async => StreamSelection(() => Stream.value(saved!.encode())),
        save: (card, directory, interaction) async {
          interaction.ensureCurrent();
          expect(directory.path, f.store.file.parent.path);
          saved = card;
          saves++;
          return 'injected-card-save';
        },
      );
      await flow.tap(tester, find.text('配置恢复授权'));
      for (final input in <String, String>{
        '当前空间密码': CommitFixture.password,
        '用于找回的另一个非空空间密码': sourcePassword,
        '密保问题 1': '问题一',
        '答案 1（至少 15 字符的独立短语）': answer1,
        '再次输入答案 1': answer1,
        '密保问题 2': '问题二',
        '答案 2（至少 15 字符的独立短语）': answer2,
        '再次输入答案 2': answer2,
      }.entries) {
        await forms.enter(tester, input.key, input.value);
      }
      await flow.tap(tester, find.text('确认'));
      await flow.until(
        tester,
        () =>
            saved != null &&
            tester
                    .widget<AdvancedSettingsPage>(
                      find.byType(AdvancedSettingsPage),
                    )
                    .onAction !=
                null,
      );
      expect(saves, 1);
      expect(await tester.runAsync(f.store.file.readAsBytes), isNot(before));
      await flow.tap(tester, find.text('重置遗忘密码'));
      await answer(tester);
      await flow.until(tester, () => f.vault.isFree);
      expect(find.text(CommitFixture.password), findsNothing);
      expect(await tester.runAsync(f.store.file.readAsBytes), isNot(before));
      await flow.readWhilePumping(tester, () async {
        expect(await f.store.open(CommitFixture.password), isNull);
        final opened = await f.store.open('recovered-target-password-456');
        expect(opened, isNotNull);
        opened?.dispose();
      });
    },
  );

  testWidgets(
    'wrong answers show only generic failure and never reveal a password',
    (tester) async {
      final f = await fixture(tester);
      final card = (await tester.runAsync(() async {
        final card = await f.vault.createRecoveryCard(setup);
        await f.vault.activateRecoveryCard(card, setup.proof);
        return card;
      }))!;
      final before = await tester.runAsync(f.store.file.readAsBytes);
      await show(
        tester,
        f,
        pick: () async => StreamSelection(() => Stream.value(card.encode())),
      );
      await flow.tap(tester, find.text('重置遗忘密码'));
      await answer(tester, first: 'wrong-independent-answer');
      await flow.until(
        tester,
        () => find.text(VaultException.recoveryFailure).evaluate().isNotEmpty,
      );
      expect(find.text('找回的空间密码'), findsNothing);
      expect(find.text(CommitFixture.password), findsNothing);
      expect(await tester.runAsync(f.store.file.readAsBytes), before);
    },
  );

  testWidgets(
    'duplicate and late picker callbacks cannot borrow a later login',
    (tester) async {
      final f = await fixture(tester);
      final pending = Completer<PlatformFile?>();
      var picks = 0;
      await show(
        tester,
        f,
        pick: () {
          picks++;
          return pending.future;
        },
      );
      final action = tester
          .widget<AdvancedSettingsPage>(find.byType(AdvancedSettingsPage))
          .onAction!;
      action(SpaceAction.recover);
      action(SpaceAction.recover);
      await tester.pump();
      expect(picks, 1);
      await flow.tap(tester, find.byType(SessionPill));
      await tester.tap(find.text('返回日常会话'));
      await flow.until(
        tester,
        () =>
            f.vault.isFree && find.byType(NavigationBar).evaluate().isNotEmpty,
      );
      action(SpaceAction.recover);
      pending.completeError(StateError('PRIVATE PICKER FAILURE'));
      await tester.pumpAndSettle();
      expect(picks, 1);
      expect(find.text('验证找回凭据'), findsNothing);
      expect(find.textContaining('PRIVATE PICKER FAILURE'), findsNothing);
      expect(find.text(VaultException.recoveryFailure), findsNothing);
    },
  );

  testWidgets(
    'locking cancels a stalled recovery card read without waiting for native cancellation',
    (tester) async {
      final f = await fixture(tester);
      final listened = Completer<void>(), release = Completer<void>();
      var cancelled = false;
      final stream = StreamController<Uint8List>(
        onListen: listened.complete,
        onCancel: () {
          cancelled = true;
          return release.future;
        },
      );
      addTearDown(() async {
        if (!release.isCompleted) release.complete();
        unawaited(stream.close());
        await tester.pump();
      });
      final before = await tester.runAsync(f.store.file.readAsBytes);
      await show(
        tester,
        f,
        pick: () async => StreamSelection(() => stream.stream),
      );
      await flow.tap(tester, find.text('重置遗忘密码'));
      await flow.until(tester, () => listened.isCompleted);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await flow.until(tester, () => f.vault.isFree && cancelled);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      expect(await tester.runAsync(f.store.file.readAsBytes), before);
      expect(find.text('验证找回凭据'), findsNothing);
      expect(find.text(VaultException.recoveryFailure), findsNothing);
      release.complete();
      await flow.readWhilePumping(tester, stream.close);
    },
  );

  testWidgets(
    'forgot-password entry resets the target and returns to the public session',
    (tester) async {
      final f = await fixture(tester);
      final card = (await tester.runAsync(() async {
        final card = await f.vault.createRecoveryCard(setup);
        await f.vault.activateRecoveryCard(card, setup.proof);
        return card;
      }))!;
      await tester.runAsync(f.vault.enterFree);
      await show(
        tester,
        f,
        settings: false,
        pick: () async => StreamSelection(() => Stream.value(card.encode())),
      );
      await flow.tap(tester, find.byType(SessionPill));
      await flow.tap(tester, find.text('忘记密码？'));
      await answer(tester);
      await flow.until(
        tester,
        () => find.textContaining('目标空间密码及密钥已重置').evaluate().isNotEmpty,
      );
      expect(f.vault.isFree, isTrue);
      expect(find.text(CommitFixture.password), findsNothing);
    },
  );
}
