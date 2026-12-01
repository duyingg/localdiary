import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:app/core/recovery_policy.dart';
import 'package:app/core/transfer_area.dart';
import 'package:app/ui/home_page.dart';
import 'package:app/ui/independent_home.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'home_user_flows_test.dart' as flow;
import 'support/commit_fixture.dart';
import 'support/transfer_fixture.dart';

void size(WidgetTester tester) {
  tester.view.physicalSize = const Size(700, 1100);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> openImport(
  WidgetTester tester,
  CommitFixture f,
  Future<PlatformFile?> Function() pick,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: HomePage(initialVault: f.vault, pickVisible: pick),
    ),
  );
  await flow.until(
    tester,
    () => find.byType(NavigationBar).evaluate().isNotEmpty,
  );
  await flow.tap(tester, find.text('设置').last);
  await flow.tap(tester, find.text('本地备份'));
  await flow.tap(tester, find.text('导入加密资料包'));
  await flow.until(tester, () => find.text('输入资料包密码').evaluate().isNotEmpty);
  await tester.pumpAndSettle();
}

Future<bool> stagingClean(CommitFixture f) async {
  final root = Directory('${f.directory.path}/.runtime-temp');
  if (!await root.exists()) return true;
  return await root.list().every(
    (file) => file.uri.pathSegments.last == TransferArea.coordinatorLock,
  );
}

Future<void> waitForCleanup(WidgetTester tester, CommitFixture f) async {
  final watch = Stopwatch()..start();
  while (watch.elapsed < const Duration(seconds: 5)) {
    if ((await tester.runAsync(() => stagingClean(f)))!) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
  expect(await tester.runAsync(() => stagingClean(f)), isTrue);
}

void main() {
  testWidgets(
    'visible import commits once and read failures offer a read-only retry',
    (tester) async {
      size(tester);
      final f = (await tester.runAsync(CommitFixture.create))!;
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(f.dispose);
      });
      const secret = 'visible-package-password-123456789';
      final package = File('${f.directory.path}/visible.enc');
      await tester.runAsync(
        () => f.vault.exportVisiblePackage(package, secret),
      );
      var picks = 0;
      await openImport(tester, f, () async {
        picks++;
        return StreamSelection.file(package);
      });
      await tester.enterText(find.byType(TextField), secret);
      final before = f.io.replacements;
      f.store.failReads = true;
      await tester.tap(find.text('继续'));
      await flow.until(
        tester,
        () => find.text('更改已保存，列表待刷新').evaluate().isNotEmpty,
      );
      expect(f.io.replacements, before + 1);
      await tester.pumpAndSettle();
      final reads = f.store.reads;
      await tester.tap(find.text('重新读取'));
      await flow.until(tester, () => f.store.reads > reads);
      expect(f.io.replacements, before + 1);
      f.store.failReads = false;
      await tester.tap(find.text('重新读取'));
      await flow.until(
        tester,
        () => find.byType(NavigationBar).evaluate().isNotEmpty,
      );
      final rows = await flow.readWhilePumping(tester, f.vault.listEntries);
      expect(rows, hasLength(2));
      expect(rows.map((e) => e.id).toSet(), hasLength(2));
      expect(rows.every((e) => e.body == 'original'), isTrue);
      expect(picks, 1);
      expect(f.io.replacements, before + 1);
      expect(await tester.runAsync(() => stagingClean(f)), isTrue);
    },
  );

  testWidgets(
    'locking interrupts a stalled imported stream and removes only its staging files',
    (tester) async {
      size(tester);
      final f = (await tester.runAsync(CommitFixture.create))!;
      final listened = Completer<void>(), releaseCancel = Completer<void>();
      var cancelled = false;
      final stream = StreamController<Uint8List>(
        onListen: listened.complete,
        onCancel: () {
          cancelled = true;
          return releaseCancel.future;
        },
      );
      addTearDown(() async {
        if (!releaseCancel.isCompleted) releaseCancel.complete();
        await tester.pumpWidget(const SizedBox.shrink());
        unawaited(stream.close());
        await tester.pump();
        await tester.runAsync(f.dispose);
      });
      final bytes = await tester.runAsync(() => f.store.file.readAsBytes());
      final sentinel = File('${f.directory.path}/keep.txt');
      await tester.runAsync(() => sentinel.writeAsString('keep'));
      await openImport(
        tester,
        f,
        () async => StreamSelection(() => stream.stream),
      );
      await tester.enterText(find.byType(TextField), 'secret');
      await tester.tap(find.text('继续'));
      await flow.until(tester, () => listened.isCompleted);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await flow.until(tester, () => f.vault.isFree && cancelled);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await waitForCleanup(tester, f);
      expect(await tester.runAsync(() => f.store.file.readAsBytes()), bytes);
      expect(await tester.runAsync(sentinel.readAsString), 'keep');
      expect(find.textContaining('已导入'), findsNothing);
      expect(find.textContaining('等待文件数据超时'), findsNothing);
      releaseCancel.complete();
      await tester.pump();
      await flow.readWhilePumping(tester, stream.close);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'disposing startup during backup copy stops before replacement and clears staging',
    (tester) async {
      size(tester);
      final f = (await tester.runAsync(CommitFixture.create))!;
      final listened = Completer<void>();
      var cancelled = false;
      final stream = StreamController<Uint8List>(
        onListen: listened.complete,
        onCancel: () {
          cancelled = true;
        },
      );
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        unawaited(stream.close());
        await tester.pump();
        await tester.runAsync(f.dispose);
      });
      await tester.runAsync(
        () => RecoveryPolicyStore(
          File('${f.directory.path}/recovery-policy.json'),
        ).choose(RecoveryPolicy.available),
      );
      final bytes = await tester.runAsync(() => f.store.file.readAsBytes());
      f.store.failOpens = true;
      await tester.pumpWidget(
        MaterialApp(
          home: IndependentHome(
            initialStore: f.store,
            pickBackup: () async => StreamSelection(() => stream.stream),
          ),
        ),
      );
      await flow.until(
        tester,
        () => find.textContaining('档案无法打开').evaluate().isNotEmpty,
      );
      await flow.tap(tester, find.text('从加密备份恢复'));
      await tester.enterText(find.byType(TextField).at(0), 'backup');
      await tester.enterText(
        find.byType(TextField).at(1),
        CommitFixture.password,
      );
      await tester.ensureVisible(find.text('选择备份并恢复'));
      await tester.tap(find.text('选择备份并恢复'));
      await flow.until(
        tester,
        () => find.text('覆盖现有档案？').evaluate().isNotEmpty,
      );
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.widgetWithText(FilledButton, '恢复'));
      await flow.until(tester, () => listened.isCompleted);
      final commits = f.io.replacements;
      await tester.pumpWidget(const SizedBox.shrink());
      await flow.until(tester, () => cancelled);
      await waitForCleanup(tester, f);
      expect(f.io.replacements, commits);
      expect(await tester.runAsync(() => f.store.file.readAsBytes()), bytes);
      await flow.readWhilePumping(tester, stream.close);
    },
  );
}
