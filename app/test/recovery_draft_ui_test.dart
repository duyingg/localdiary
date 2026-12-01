import 'package:app/core/space_metadata.dart';

import 'dart:io';

import 'package:app/core/deniable_store.dart';
import 'package:app/core/independent_vault.dart';
import 'package:app/core/recovery_policy.dart';
import 'package:app/core/diary_entry.dart';
import 'package:app/ui/entry_editor.dart';
import 'package:app/ui/home_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> waitFor(WidgetTester tester, bool Function() ready) async {
  final elapsed = Stopwatch()..start();
  while (!ready() && elapsed.elapsed < const Duration(seconds: 10)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    expect(tester.takeException(), isNull);
  }
  expect(
    ready(),
    isTrue,
    reason:
        'Expected recovery UI within 10 seconds; '
        'visible text: ${tester.widgetList<Text>(find.byType(Text)).map((t) => t.data).join(" | ")}',
  );
  // A finder becomes available as soon as a route starts entering. Wait for
  // its transition before tapping, otherwise its hit target is still moving.
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

void main() {
  testWidgets(
    'idle lock checkpoints a failed editor and keeps login reachable',
    (tester) async {
      late Directory dir;
      late IndependentVault vault;
      const password = 'full-quota-lock-password-123456789';
      await tester.runAsync(() async {
        dir = await Directory.systemTemp.createTemp('failed_lock_ui_');
        final store = DeniableStore(
          File('${dir.path}/diary.spaces'),

          memoryPower: 12,
          spaceSlots: 4,
          recordSlots: 8,
          spaceBytes: 8192,
          recordBytes: 8192,
        );
        await store.initialize(
          creationPassword: 'synthetic-creation-credential-v5',
          initialPassword: password,
        );
        vault = IndependentVault(
          store,
          recoveryPolicy: RecoveryPolicy.unavailable,
        );
        await vault.load();
        await vault.unlock(password);
        await vault.setIdleMinutes(1);
        for (final id in ['a', 'b']) {
          await vault.putEntry(
            DiaryEntry(
              id: id,

              type: '日记',
              title: id,
              body: '占用记录容量',
              tags: '',
              date: '2026-10-13',
              pinned: false,
            ),
          );
        }
      });
      addTearDown(() async {
        vault.lock();
        await dir.delete(recursive: true);
      });
      var now = DateTime(2026, 10, 13, 12);
      await tester.pumpWidget(
        MaterialApp(
          home: HomePage(initialVault: vault, now: () => now),
        ),
      );
      await waitFor(
        tester,
        () => find.byType(FloatingActionButton).evaluate().isNotEmpty,
      );
      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('日记').last);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, '容量不足时的编辑草稿');
      now = now.add(const Duration(seconds: 80));
      await tester.pump(const Duration(seconds: 15));
      await waitFor(
        tester,
        () =>
            vault.isFree &&
            find.textContaining('草稿已加密暂存').evaluate().isNotEmpty,
      );
      expect(vault.isFree, isTrue);
      expect(find.textContaining('草稿已加密暂存'), findsOneWidget);
      await tester.tap(find.text('切换密码'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), password);
      await tester.pump();
      await tester.ensureVisible(find.text('进入'));
      await tester.tap(find.text('进入'));
      await waitFor(
        tester,
        () => find.byType(EntryEditor).evaluate().isNotEmpty,
      );
      expect(find.byType(EntryEditor), findsOneWidget);
      expect(find.text('容量不足时的编辑草稿'), findsOneWidget);
      expect(vault.store.recoveryDraft(vault.session!), isNotNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('login restores encrypted checkpoint and saving consumes it', (
    tester,
  ) async {
    late Directory dir;
    late IndependentVault vault;
    const password = 'ui-draft-recovery-password-123456789';
    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('draft_ui_');
      final store = DeniableStore(
        File('${dir.path}/diary.spaces'),

        memoryPower: 12,
        spaceSlots: 4,
        recordSlots: 8,
        spaceBytes: 8192,
        recordBytes: 8192,
      );
      await store.initialize(
        creationPassword: 'synthetic-creation-credential-v5',
        initialPassword: password,
      );
      final writer = IndependentVault(
        store,
        recoveryPolicy: RecoveryPolicy.unavailable,
      );
      await writer.unlock(password);
      final entry = DiaryEntry(
        id: 'draft',

        type: '日记',
        title: '重新启动后的草稿',
        body: '不应丢失的正文',
        tags: '',
        date: '2026-10-13',
        pinned: false,
      );
      await writer.checkpointDraft(RecoveryDraft(entry: entry, base: null));
      writer.lock();
      vault = IndependentVault(
        store,
        recoveryPolicy: RecoveryPolicy.unavailable,
      );
      await vault.load();
      await vault.enterFree();
    });
    addTearDown(() async {
      vault.lock();
      await dir.delete(recursive: true);
    });
    await tester.pumpWidget(MaterialApp(home: HomePage(initialVault: vault)));
    await waitFor(tester, () => find.text('日常会话').evaluate().isNotEmpty);
    expect(find.text('重新启动后的草稿'), findsNothing);
    await tester.tap(find.text('日常会话').first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), password);
    await tester.pump();
    await tester.ensureVisible(find.text('进入'));
    await tester.tap(find.text('进入'));
    await waitFor(tester, () => find.byType(EntryEditor).evaluate().isNotEmpty);
    expect(find.byType(EntryEditor), findsOneWidget);
    expect(find.text('不应丢失的正文'), findsOneWidget);
    await tester.tap(find.text('完成'));
    await waitFor(
      tester,
      () =>
          find.byType(EntryEditor).evaluate().isEmpty &&
          find.text('重新启动后的草稿').evaluate().isNotEmpty,
    );
    expect(find.byType(EntryEditor), findsNothing);
    expect(vault.store.recoveryDraft(vault.session!), isNull);
    expect(
      (await tester.runAsync(() => vault.listEntries()))!.single.body,
      '不应丢失的正文',
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
