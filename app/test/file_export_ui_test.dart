import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:app/core/independent_vault.dart';
import 'package:app/core/recovery_policy.dart';
import 'package:app/platform/file_save_dialogs.dart';
import 'package:app/ui/home_page.dart';
import 'package:app/ui/widgets/diary_components.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'home_user_flows_test.dart' as flow;
import 'support/commit_fixture.dart';
import 'support/transfer_fixture.dart';
import 'transfer_workflow_ui_test.dart' as transfer;

const secret = 'export-password-123456789';

class SaveDialogs extends FileSaveDialogs {
  SaveDialogs(this.request, {this.native = false});
  final Future<String?> Function() request;
  final bool native;
  int calls = 0;
  Uint8List? submitted;
  @override
  bool get selectsDirectory => !native;
  @override
  Future<String?> directory(String title) {
    calls++;
    return request();
  }

  @override
  Future<String?> save(String title, String name, Uint8List bytes) {
    calls++;
    submitted = bytes;
    return request();
  }
}

class PausedExport extends IndependentVault {
  PausedExport(super.store) : super(recoveryPolicy: RecoveryPolicy.available);
  final prepared = Completer<void>(), release = Completer<void>();
  bool first = true;
  @override
  Future<void> exportVisiblePackage(File destination, String password) async {
    await super.exportVisiblePackage(destination, password);
    if (first) {
      first = false;
      prepared.complete();
      await release.future;
    }
  }
}

class PausedImport extends IndependentVault {
  PausedImport(super.store) : super(recoveryPolicy: RecoveryPolicy.available);
  final committed = Completer<void>(), release = Completer<void>();
  @override
  Future<int> importVisiblePackage(File source, String password) async {
    final count = await super.importVisiblePackage(source, password);
    committed.complete();
    await release.future;
    return count;
  }
}

Future<void> show(
  WidgetTester tester,
  IndependentVault vault,
  SaveDialogs dialogs, {
  DateTime Function()? now,
  Future<PlatformFile?> Function()? pickVisible,
}) async {
  tester.view.physicalSize = const Size(430, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      home: HomePage(
        initialVault: vault,
        saveDialogs: dialogs,
        now: now,
        pickVisible: pickVisible,
      ),
    ),
  );
  await flow.until(
    tester,
    () => find.byType(NavigationBar).evaluate().isNotEmpty,
  );
}

Future<void> export(WidgetTester tester) async {
  await flow.tap(tester, find.text('设置').last);
  await flow.tap(tester, find.text('本地备份'));
  await flow.tap(tester, find.text('导出当前可见记录'));
  await tester.enterText(find.byType(TextField), secret);
  await tester.pump();
  await tester.tap(find.text('继续'));
  await tester.pump();
}

Future<void> lock(WidgetTester tester, CommitFixture f) async {
  await flow.tap(tester, find.byType(SessionPill));
  await tester.tap(find.text('返回日常会话'));
  await flow.until(
    tester,
    () => f.vault.isFree && find.byType(NavigationBar).evaluate().isNotEmpty,
  );
}

void main() {
  testWidgets(
    'free idle cover remains after an acknowledged import without replaying its commit',
    (tester) async {
      final f = (await tester.runAsync(CommitFixture.create))!;
      final package = File('${f.directory.path}/source.odpkg');
      final encoded = (await tester.runAsync(() async {
        await f.vault.exportVisiblePackage(package, secret);
        return package.readAsBytes();
      }))!;
      f.vault.lock();
      final vault = PausedImport(f.store);
      await tester.runAsync(() async {
        await vault.load();
        await vault.enterFree();
        await vault.setIdleMinutes(1);
      });
      addTearDown(() async {
        if (!vault.release.isCompleted) vault.release.complete();
        await tester.pumpWidget(const SizedBox.shrink());
        await transfer.waitForCleanup(tester, f);
        vault.lock();
        await tester.runAsync(f.dispose);
      });
      var now = DateTime(2026, 11, 13, 12);
      await show(
        tester,
        vault,
        SaveDialogs(() async => null),
        now: () => now,
        pickVisible: () async => StreamSelection(() => Stream.value(encoded)),
      );
      await flow.tap(tester, find.text('设置').last);
      await flow.tap(tester, find.text('本地备份'));
      await flow.tap(tester, find.text('导入加密资料包'));
      await tester.enterText(find.byType(TextField), secret);
      await tester.pump();
      await tester.tap(find.text('继续'));
      await flow.until(tester, () => vault.committed.isCompleted);
      final committedBytes = await tester.runAsync(f.store.file.readAsBytes);
      final writes = f.io.replacements;
      now = now.add(const Duration(minutes: 2));
      await tester.pump(const Duration(seconds: 16));
      await flow.until(
        tester,
        () => find.text('继续查看日常记录').evaluate().isNotEmpty,
      );
      vault.release.complete();
      await transfer.waitForCleanup(tester, f);
      expect(find.text('继续查看日常记录'), findsOneWidget);
      expect(find.text('已导入 1 条记录到当前空间'), findsNothing);
      expect(f.io.replacements, writes);
      expect(await tester.runAsync(f.store.file.readAsBytes), committedBytes);
      await flow.tap(tester, find.text('继续查看日常记录'));
      await flow.until(
        tester,
        () => find.byType(NavigationBar).evaluate().isNotEmpty,
      );
      final entries = await flow.readWhilePumping(tester, vault.listEntries);
      expect(entries, hasLength(1));
      expect(entries.single.body, 'original');
      expect(f.io.replacements, writes);
    },
  );

  testWidgets(
    'free idle cover cancels prepared export and prevents its late save dialog',
    (tester) async {
      final f = (await tester.runAsync(CommitFixture.create))!;
      f.vault.lock();
      final vault = PausedExport(f.store);
      await tester.runAsync(() async {
        await vault.load();
        await vault.enterFree();
        await vault.setIdleMinutes(1);
        await vault.putEntry(commitEntry('public export', id: 'public'));
      });
      addTearDown(() async {
        if (!vault.release.isCompleted) vault.release.complete();
        await tester.pumpWidget(const SizedBox.shrink());
        await transfer.waitForCleanup(tester, f);
        vault.lock();
        await tester.runAsync(f.dispose);
      });
      var now = DateTime(2026, 11, 13, 12);
      final dialogs = SaveDialogs(() async => f.directory.path);
      final original = await tester.runAsync(f.store.file.readAsBytes);
      await show(tester, vault, dialogs, now: () => now);
      await export(tester);
      await flow.until(tester, () => vault.prepared.isCompleted);
      now = now.add(const Duration(minutes: 2));
      await tester.pump(const Duration(seconds: 16));
      await flow.until(
        tester,
        () => find.text('继续查看日常记录').evaluate().isNotEmpty,
      );
      expect(await tester.runAsync(() => transfer.stagingClean(f)), isFalse);
      vault.release.complete();
      await transfer.waitForCleanup(tester, f);
      expect(dialogs.calls, 0);
      expect(find.text('加密资料包已保存。'), findsNothing);
      expect(await tester.runAsync(f.store.file.readAsBytes), original);
      await flow.tap(tester, find.text('继续查看日常记录'));
      await flow.until(
        tester,
        () => find.byType(NavigationBar).evaluate().isNotEmpty,
      );
      await export(tester);
      await flow.until(
        tester,
        () => find.text('加密资料包已保存。').evaluate().isNotEmpty,
      );
      expect(dialogs.calls, 1);
      final content = await tester.runAsync(() async {
        final files = await f.directory
            .list()
            .where((p) => p.path.endsWith('.odpkg'))
            .toList();
        expect(files, hasLength(1));
        return f.store.readVisiblePackage(
          File(files.single.path),
          secret,
          maxEntries: f.store.recordSlots,
        );
      });
      expect(content!.entries.single.body, 'public export');
      expect(await tester.runAsync(f.store.file.readAsBytes), original);
    },
    skip: !Platform.isWindows,
  );

  testWidgets(
    'locking a pending export directory releases staging before a late selection',
    (tester) async {
      final f = (await tester.runAsync(CommitFixture.create))!;
      final chosen = Completer<String?>();
      final dialogs = SaveDialogs(() => chosen.future);
      addTearDown(() async {
        if (!chosen.isCompleted) chosen.complete(null);
        await tester.pumpWidget(const SizedBox.shrink());
        await transfer.waitForCleanup(tester, f);
        await tester.runAsync(f.dispose);
      });
      final original = await tester.runAsync(f.store.file.readAsBytes);
      await show(tester, f.vault, dialogs);
      await export(tester);
      await flow.until(tester, () => dialogs.calls == 1);
      await lock(tester, f);
      await transfer.waitForCleanup(tester, f);
      chosen.complete(f.directory.path);
      await tester.pumpAndSettle();
      expect(find.text('加密资料包已保存。'), findsNothing);
      expect(
        await tester.runAsync(
          () => f.directory
              .list()
              .where((p) => p.path.endsWith('.odpkg'))
              .isEmpty,
        ),
        isTrue,
      );
      expect(await tester.runAsync(f.store.file.readAsBytes), original);
    },
    skip: !Platform.isWindows,
  );

  testWidgets(
    'native acknowledgement after locking cleans staging without a new-session success message',
    (tester) async {
      final f = (await tester.runAsync(CommitFixture.create))!;
      final saved = Completer<String?>();
      final dialogs = SaveDialogs(() => saved.future, native: true);
      addTearDown(() async {
        if (!saved.isCompleted) saved.complete(null);
        await tester.pumpWidget(const SizedBox.shrink());
        await transfer.waitForCleanup(tester, f);
        await tester.runAsync(f.dispose);
      });
      await show(tester, f.vault, dialogs);
      await export(tester);
      await flow.until(tester, () => dialogs.calls == 1);
      await lock(tester, f);
      expect(await tester.runAsync(() => transfer.stagingClean(f)), isFalse);
      final content = await tester.runAsync(() async {
        final inspected = File('${f.directory.path}/inspect.odpkg');
        await inspected.writeAsBytes(dialogs.submitted!);
        return f.store.readVisiblePackage(
          inspected,
          secret,
          maxEntries: f.store.recordSlots,
        );
      });
      expect(content!.entries.single.body, 'original');
      saved.complete('native-acknowledged-export');
      await transfer.waitForCleanup(tester, f);
      expect(dialogs.calls, 1);
      expect(find.text('加密资料包已保存。'), findsNothing);
    },
  );
}
