import 'dart:async';

import 'package:app/core/recovery_policy.dart';
import 'package:app/ui/app_theme.dart';
import 'package:app/ui/home_page.dart';
import 'package:app/ui/pages/backup_page.dart';
import 'package:app/ui/pages/settings_page.dart';
import 'package:app/ui/pages/advanced_settings_page.dart';
import 'package:app/ui/settings_controller.dart';
import 'package:app/ui/widgets/diary_components.dart';
import 'package:app/ui/widgets/selection_sheets.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'home_user_flows_test.dart' as flow;
import 'support/commit_fixture.dart';
import 'support/transfer_fixture.dart';

Future<CommitFixture> show(
  WidgetTester tester, {
  Future<PlatformFile?> Function()? picker,
}) async {
  tester.view.physicalSize = const Size(430, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final f = (await tester.runAsync(CommitFixture.create))!;
  addTearDown(() async {
    f.io.onFlush = null;
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(f.dispose);
    diaryThemeMode.value = ThemeMode.light;
  });
  await tester.pumpWidget(
    MaterialApp(
      home: HomePage(initialVault: f.vault, pickBackup: picker),
    ),
  );
  await flow.until(
    tester,
    () => find.byType(NavigationBar).evaluate().isNotEmpty,
  );
  await flow.tap(tester, find.text('设置').last);
  return f;
}

Future<void> lock(WidgetTester tester, CommitFixture f) async {
  await flow.tap(tester, find.byType(SessionPill));
  await tester.tap(find.text('返回日常会话'));
  await flow.until(
    tester,
    () => f.vault.isFree && find.byType(NavigationBar).evaluate().isNotEmpty,
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'appearance, name and idle time publish immediately even when record reads would fail',
    (tester) async {
      final f = await show(tester);
      final before = f.io.replacements, reads = f.store.reads;
      f.store.failReads = true;
      await flow.tap(tester, find.text('外观与皮肤'));
      await tester.tap(find.text('深色'));
      await flow.until(
        tester,
        () =>
            f.vault.darkAppearance &&
            find.byType(SettingsPage).evaluate().isNotEmpty &&
            tester.widget<SettingsPage>(find.byType(SettingsPage)).onAction !=
                null,
      );
      expect(diaryThemeMode.value, ThemeMode.dark);
      expect(find.textContaining('切换外观失败'), findsNothing);
      await flow.tap(tester, find.text('空间名称'));
      await tester.enterText(
        find.descendant(
          of: find.byType(NameEditorSheet),
          matching: find.byType(TextField),
        ),
        '界面新名称',
      );
      await tester.tap(find.text('保存'));
      await flow.until(
        tester,
        () =>
            tester.widget<SettingsPage>(find.byType(SettingsPage)).data.name ==
            '界面新名称',
      );
      await flow.tap(tester, find.text('自动锁定'));
      await tester.tap(find.text('15 分钟'));
      await flow.until(
        tester,
        () =>
            tester
                .widget<SettingsPage>(find.byType(SettingsPage))
                .data
                .idleMinutes ==
            15,
      );
      expect(f.io.replacements, before + 3);
      expect(f.store.reads, reads);
      expect(find.text('更改已保存，列表待刷新'), findsNothing);
    },
  );

  testWidgets(
    'settings stay busy until the write finishes and ignore repeated old callbacks',
    (tester) async {
      final f = await show(tester);
      final oldPage = tester.widget<SettingsPage>(find.byType(SettingsPage));
      final entered = Completer<void>(), release = Completer<void>();
      f.io.onFlush = () async {
        entered.complete();
        await release.future;
      };
      final before = f.io.replacements;
      await flow.tap(tester, find.text('外观与皮肤'));
      await tester.tap(find.text('深色'));
      await flow.until(tester, () => entered.isCompleted);
      expect(
        tester.widget<SettingsPage>(find.byType(SettingsPage)).onAction,
        isNull,
      );
      oldPage.onAction!(SettingsAction.rename);
      await tester.pumpAndSettle();
      expect(find.byType(NameEditorSheet), findsNothing);
      f.io.onFlush = null;
      release.complete();
      await flow.until(
        tester,
        () =>
            tester.widget<SettingsPage>(find.byType(SettingsPage)).onAction !=
            null,
      );
      expect(f.io.replacements, before + 1);
      expect(f.vault.darkAppearance, isTrue);
    },
  );

  testWidgets(
    'locking closes the settings dialog and stale page actions cannot open new forms',
    (tester) async {
      final f = await show(tester);
      final oldPage = tester.widget<SettingsPage>(find.byType(SettingsPage));
      await flow.tap(tester, find.text('外观与皮肤'));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await flow.until(
        tester,
        () =>
            f.vault.isFree && find.byType(NavigationBar).evaluate().isNotEmpty,
      );
      await tester.pumpAndSettle();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      final before = await tester.runAsync(() => f.store.file.readAsBytes());
      for (final action in SettingsAction.values) {
        oldPage.onAction!(action);
      }
      await tester.pumpAndSettle();
      expect(find.byType(SettingsPage), findsNothing);
      expect(find.byType(NameEditorSheet), findsNothing);
      expect(find.text('深色'), findsNothing);
      expect(f.vault.darkAppearance, isFalse);
      expect(await tester.runAsync(() => f.store.file.readAsBytes()), before);
    },
  );

  testWidgets('privacy and backup callbacks are bound to their old session', (
    tester,
  ) async {
    final f = await show(tester);
    await flow.tap(tester, find.text('高级设置'));
    final privacy = tester.widget<AdvancedSettingsPage>(
      find.byType(AdvancedSettingsPage),
    );
    await flow.tap(tester, find.widgetWithText(TextButton, '设置'));
    await flow.tap(tester, find.text('本地备份'));
    final backup = tester.widget<BackupPage>(find.byType(BackupPage));
    await lock(tester, f);
    final before = await tester.runAsync(() => f.store.file.readAsBytes());
    for (final action in SpaceAction.values) {
      privacy.onAction!(action);
    }
    for (final action in BackupAction.values) {
      backup.onAction!(action);
    }
    privacy.onBack();
    backup.onBack();
    await tester.pumpAndSettle();
    expect(find.byType(AdvancedSettingsPage), findsNothing);
    expect(find.byType(BackupPage), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(await tester.runAsync(() => f.store.file.readAsBytes()), before);
  });

  for (final failed in [false, true]) {
    testWidgets(
      'late backup picker ${failed ? 'error' : 'file'} after locking neither prompts nor reports the old space',
      (tester) async {
        final picked = Completer<PlatformFile?>();
        final f = await show(tester, picker: () => picked.future);
        await flow.tap(tester, find.text('本地备份'));
        await flow.tap(tester, find.text('恢复加密备份'));
        expect(
          tester.widget<BackupPage>(find.byType(BackupPage)).onAction,
          isNull,
        );
        await lock(tester, f);
        final before = await tester.runAsync(() => f.store.file.readAsBytes());
        var reads = 0;
        if (failed) {
          picked.completeError(StateError('PRIVATE BACKUP ERROR'));
        } else {
          picked.complete(
            StreamSelection(() {
              reads++;
              throw StateError('old stream must not be read');
            }),
          );
        }
        await tester.pumpAndSettle();
        expect(reads, 0);
        expect(find.text('输入备份密码'), findsNothing);
        expect(find.textContaining('PRIVATE BACKUP ERROR'), findsNothing);
        expect(await tester.runAsync(() => f.store.file.readAsBytes()), before);
      },
    );
  }

  testWidgets(
    'settings layouts support a long name at 320px and 1.4 text scale; free space hides unavailable actions',
    (tester) async {
      tester.view.physicalSize = const Size(320, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      const data = SettingsData(
        name: '这是一个用来检查窄屏排版的很长空间名称',
        isFree: true,
        dark: false,
        idleMinutes: 30,
        recoveryPolicy: RecoveryPolicy.unavailable,
      );
      for (final child in <Widget>[
        SettingsPage(
          data: data,
          session: const Text('当前空间'),
          onAction: (_) {},
          onLock: () {},
        ),
        AdvancedSettingsPage(
          data: data,
          session: const Text('当前空间'),
          onBack: () {},
          onAction: (_) {},
        ),
        BackupPage(
          session: const Text('当前空间'),
          onBack: () {},
          onAction: (_) {},
        ),
      ]) {
        await tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: const MediaQueryData(textScaler: TextScaler.linear(1.4)),
              child: Scaffold(body: child),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('修改当前空间密码'), findsNothing);
        expect(find.text('配置双问题找回'), findsNothing);
        expect(find.text('重置遗忘密码'), findsNothing);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
