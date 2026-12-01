import 'dart:async';

import 'package:app/ui/home_page.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'backup_ui_test.dart' show drive;
import 'support/commit_fixture.dart';
import 'support/transfer_fixture.dart';

Future<CommitFixture> failedHome(
  WidgetTester tester,
  Future<PlatformFile?> Function() picker, {
  bool failOpen = false,
}) async {
  tester.view.physicalSize = const Size(700, 1100);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final f = (await tester.runAsync(CommitFixture.create))!;
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(f.dispose);
  });
  if (failOpen) {
    f.vault.lock();
    f.store.failOpens = true;
  } else {
    f.store.failReads = true;
  }
  await tester.pumpWidget(
    MaterialApp(
      home: HomePage(initialVault: f.vault, pickBackup: picker),
    ),
  );
  await drive(tester, () => find.text('无法打开日记库').evaluate().isNotEmpty);
  return f;
}

void main() {
  testWidgets(
    'restore can request credentials after opening failed without an unlocked session',
    (tester) async {
      late CommitFixture f;
      f = await failedHome(
        tester,
        () async => StreamSelection.file(f.store.file),
        failOpen: true,
      );
      expect(f.vault.unlocked, isFalse);
      final original = await tester.runAsync(f.store.file.readAsBytes);
      final writes = f.io.replacements;
      await tester.tap(find.text('从加密备份恢复'));
      await drive(tester, () => find.text('输入备份密码').evaluate().isNotEmpty);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'do-not-submit');
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(f.io.replacements, writes);
      expect(await tester.runAsync(f.store.file.readAsBytes), original);
      expect(find.text('无法打开日记库'), findsOneWidget);
    },
  );

  testWidgets(
    'failed-page repeated restore requests share one pending picker and cancel permits retry',
    (tester) async {
      final pending = Completer<PlatformFile?>();
      var calls = 0;
      await failedHome(tester, () {
        calls++;
        return pending.future;
      });
      await tester.tap(find.text('从加密备份恢复'));
      await tester.pump();
      await tester.tap(find.text('从加密备份恢复'));
      await tester.pump();
      expect(calls, 1);
      pending.complete(null);
      await tester.pumpAndSettle();
      await tester.tap(find.text('从加密备份恢复'));
      await tester.pumpAndSettle();
      expect(calls, 2);
      expect(find.byType(TextField), findsNothing);
    },
  );

  testWidgets(
    'returning to daily session rejects a late failed-page restore selection',
    (tester) async {
      final pending = Completer<PlatformFile?>();
      final f = await failedHome(tester, () => pending.future);
      final original = await tester.runAsync(f.store.file.readAsBytes);
      final writes = f.io.replacements;
      await tester.tap(find.text('从加密备份恢复'));
      await tester.pump();
      f.store.failReads = false;
      await tester.tap(find.text('返回日常会话'));
      await drive(
        tester,
        () =>
            f.vault.isFree && find.byType(NavigationBar).evaluate().isNotEmpty,
      );
      pending.complete(StreamSelection.file(f.store.file));
      await tester.pumpAndSettle();
      expect(find.text('输入备份密码'), findsNothing);
      expect(f.io.replacements, writes);
      expect(await tester.runAsync(f.store.file.readAsBytes), original);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'disposed failed-page restore callback cannot open another picker',
    (tester) async {
      var calls = 0;
      await failedHome(tester, () async {
        calls++;
        return null;
      });
      final action = tester
          .widget<TextButton>(find.widgetWithText(TextButton, '从加密备份恢复'))
          .onPressed!;
      await tester.pumpWidget(const SizedBox.shrink());
      action();
      await tester.pumpAndSettle();
      expect(calls, 0);
      expect(tester.takeException(), isNull);
    },
  );
}
