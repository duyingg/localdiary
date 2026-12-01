import 'dart:io';

import 'package:app/core/recovery_policy.dart';
import 'package:app/ui/home_page.dart';
import 'package:app/ui/independent_home.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/commit_fixture.dart';
import 'support/transfer_fixture.dart';

Future<void> drive(WidgetTester tester, bool Function() done) async {
  final watch = Stopwatch()..start();
  while (!done() && watch.elapsed < const Duration(seconds: 20)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    expect(tester.takeException(), isNull);
  }
  expect(done(), isTrue);
}

void main() {
  const secret = 'backup-ui-password-123456789';
  Future<(CommitFixture, File)> fixture() async {
    final f = await CommitFixture.create();
    final backup = File('${f.directory.path}/backup.enc');
    await f.vault.exportBackup(backup, secret);
    await RecoveryPolicyStore(File('${f.directory.path}/recovery-policy.json'))
        .choose(RecoveryPolicy.available);
    return (f, backup);
  }

  for (final failure in ['open', 'read']) {
    testWidgets(
      'startup restore $failure failure preserves acknowledgement through the home transition',
      (tester) async {
        tester.view.physicalSize = const Size(700, 1100);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final (f, backup) = (await tester.runAsync(fixture))!;
        addTearDown(() async => tester.runAsync(f.dispose));
        f.store.failOpens = true;
        var picks = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: IndependentHome(
              initialStore: f.store,
              pickBackup: () async {
                picks++;
                return StreamSelection.file(backup);
              },
            ),
          ),
        );
        await drive(
          tester,
          () => find.textContaining('档案无法打开').evaluate().isNotEmpty,
        );
        await tester.tap(find.text('从加密备份恢复'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField).at(0), secret);
        await tester.enterText(
          find.byType(TextField).at(1),
          CommitFixture.password,
        );
        await tester.ensureVisible(find.text('选择备份并恢复'));
        await tester.tap(find.text('选择备份并恢复'));
        await drive(tester, () => find.text('覆盖现有档案？').evaluate().isNotEmpty);
        // The progress indicator behind this modal remains animated.
        await tester.pump(const Duration(milliseconds: 350));
        f.io.afterReplace = () async {
          f.store.failOpens = failure == 'open';
          f.store.failReads = failure == 'read';
        };
        final retryLabel = failure == 'open' ? '重新打开已恢复的档案' : '重新打开';
        final before = f.io.replacements;
        await tester.tap(find.widgetWithText(FilledButton, '恢复'));
        await drive(tester, () => find.text(retryLabel).evaluate().isNotEmpty);
        expect(find.textContaining('无需再次导入备份'), findsOneWidget);
        expect(f.io.replacements, before + 1);
        await tester.ensureVisible(find.text(retryLabel));
        final opens = f.store.opens + f.store.reads;
        await tester.tap(find.text(retryLabel));
        await drive(
          tester,
          () =>
              f.store.opens + f.store.reads > opens &&
              find.text(retryLabel).evaluate().isNotEmpty,
        );
        expect(f.io.replacements, before + 1);
        expect(picks, 1);
        f.store.failOpens = false;
        f.store.failReads = false;
        await tester.tap(find.text(retryLabel));
        await drive(tester, () => find.text('日常会话').evaluate().isNotEmpty);
        expect(f.io.replacements, before + 1);
        expect(picks, 1);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets(
    'home restore read failure has reopen-only action and no duplicate restore',
    (tester) async {
      tester.view.physicalSize = const Size(700, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final (f, backup) = (await tester.runAsync(fixture))!;
      addTearDown(() async => tester.runAsync(f.dispose));
      f.store.failReads = true;
      var picks = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: HomePage(
            initialVault: f.vault,
            pickBackup: () async {
              picks++;
              return StreamSelection.file(backup);
            },
          ),
        ),
      );
      await drive(tester, () => find.text('无法打开日记库').evaluate().isNotEmpty);
      await tester.tap(find.text('从加密备份恢复'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), secret);
      await tester.tap(find.text('继续'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('替换'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), CommitFixture.password);
      final before = f.io.replacements;
      await tester.tap(find.text('继续'));
      await drive(
        tester,
        () => find.text('备份已恢复，暂时无法读取').evaluate().isNotEmpty,
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('无需再次导入备份'), findsOneWidget);
      expect(f.io.replacements, before + 1);
      final reads = f.store.reads;
      await tester.tap(find.text('重新打开'));
      await drive(
        tester,
        () =>
            f.store.reads > reads &&
            find.text('备份已恢复，暂时无法读取').evaluate().isNotEmpty,
      );
      f.store.failReads = false;
      await tester.tap(find.text('重新打开'));
      await drive(tester, () => find.text('日常会话').evaluate().isNotEmpty);
      expect(f.io.replacements, before + 1);
      expect(picks, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
