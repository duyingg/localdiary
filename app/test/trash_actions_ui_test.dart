import 'package:app/core/diary_entry.dart';
import 'package:app/ui/home_page.dart';
import 'package:app/ui/pages/trash_page.dart';
import 'package:app/ui/trash_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'home_user_flows_test.dart' as flow;
import 'support/commit_fixture.dart';
import 'trash_controller_test.dart' show trashEntry;

Future<CommitFixture> prepare(
  WidgetTester tester, {
  int trashCount = 1,
  bool wide = false,
}) async {
  tester.view.physicalSize = Size(wide ? 1500 : 430, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final f = (await tester.runAsync(CommitFixture.create))!;
  addTearDown(() async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(f.dispose);
  });
  await tester.runAsync(() async {
    if (trashCount > 0) await f.vault.deleteEntry('record');
    if (trashCount > 1) {
      await f.vault.putEntry(
        DiaryEntry.fromJson({
          ...commitEntry('second', id: 'second').toJson(),
          'title': '第二条',
        }),
      );
      await f.vault.deleteEntry('second');
    }
  });
  await tester.pumpWidget(MaterialApp(home: HomePage(initialVault: f.vault)));
  await flow.until(
    tester,
    () => find
        .byType(wide ? NavigationRail : NavigationBar)
        .evaluate()
        .isNotEmpty,
  );
  if (trashCount > 0) {
    await flow.tap(tester, find.text('设置').last);
    await flow.tap(tester, find.text('回收站'));
  }
  return f;
}

Future<void> selectAll(WidgetTester tester) async {
  await flow.tap(tester, find.text('选择'));
  await flow.tap(tester, find.byType(Checkbox).first);
}

void main() {
  testWidgets(
    'a purge confirmation cannot delete a record restored while it was open',
    (tester) async {
      final f = await prepare(tester);
      await flow.tap(tester, find.byTooltip('回收站操作'));
      await flow.tap(tester, find.text('彻底删除'));
      expect(find.text('彻底删除 1 条记录？'), findsOneWidget);
      await tester.runAsync(() => f.vault.restoreEntry('record'));
      final bytes = await tester.runAsync(() => f.store.file.readAsBytes());
      await tester.tap(find.text('彻底删除').last);
      await flow.until(
        tester,
        () => find.textContaining('已完成 0/1').evaluate().isNotEmpty,
      );
      final entries = await flow.readWhilePumping(tester, f.vault.listEntries);
      expect(entries.single.id, 'record');
      expect(await tester.runAsync(() => f.store.file.readAsBytes()), bytes);
    },
  );
  testWidgets(
    'partial batch failure keeps only remaining selections for a new confirmation',
    (tester) async {
      final f = await prepare(tester, trashCount: 2);
      await selectAll(tester);
      await flow.tap(tester, find.text('恢复 (2)'));
      final commits = f.io.replacements;
      f.io.afterReplace = () async => f.io.fail = 'replace';
      await tester.tap(find.text('恢复').last);
      await flow.until(
        tester,
        () => find.textContaining('已完成 1/2').evaluate().isNotEmpty,
      );
      await flow.until(tester, () => find.text('恢复 (1)').evaluate().isNotEmpty);
      expect(
        (await flow.readWhilePumping(tester, f.vault.listEntries)).length,
        1,
      );
      expect(f.io.replacements, commits + 1);
      f.io.fail = null;
      await flow.tap(tester, find.text('恢复 (1)'));
      await tester.tap(find.text('恢复').last);
      await flow.until(tester, () => find.text('回收站为空').evaluate().isNotEmpty);
      expect(
        (await flow.readWhilePumping(tester, f.vault.listEntries)).length,
        2,
      );
      expect(f.io.replacements, commits + 2);
    },
  );
  testWidgets(
    'read failure after batch commit offers a read retry without duplicate writes',
    (tester) async {
      final f = await prepare(tester, trashCount: 2);
      await selectAll(tester);
      await flow.tap(tester, find.text('恢复 (2)'));
      final commits = f.io.replacements;
      f.io.afterReplace = () async => f.store.failReads = true;
      await tester.tap(find.text('恢复').last);
      await flow.until(
        tester,
        () => find.text('更改已保存，列表待刷新').evaluate().isNotEmpty,
      );
      expect(f.io.replacements, commits + 2);
      final reads = f.store.reads;
      await tester.tap(find.text('重新读取'));
      await flow.until(tester, () => f.store.reads > reads);
      expect(f.io.replacements, commits + 2);
      f.store.failReads = false;
      await tester.pumpAndSettle();
      await tester.tap(find.text('重新读取'));
      await flow.until(tester, () => find.text('回收站为空').evaluate().isNotEmpty);
      expect(f.io.replacements, commits + 2);
    },
  );
  testWidgets(
    'locking after the first accepted write stops the rest of the batch',
    (tester) async {
      final f = await prepare(tester, trashCount: 2);
      await selectAll(tester);
      await flow.tap(tester, find.text('恢复 (2)'));
      final commits = f.io.replacements;
      f.io.afterReplace = () async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
      };
      await tester.tap(find.text('恢复').last);
      await flow.until(
        tester,
        () =>
            f.vault.isFree && find.byType(NavigationBar).evaluate().isNotEmpty,
      );
      expect(f.io.replacements, commits + 1);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() => f.vault.unlock(CommitFixture.password));
      expect((await tester.runAsync(f.vault.listEntries))!.length, 1);
      expect(
        (await tester.runAsync(() => f.vault.listEntries(trash: true)))!.length,
        1,
      );
    },
  );
  for (final share in [false, true]) {
    testWidgets(
      '${share ? 'sharing' : 'deletion'} uses the version before confirmation',
      (tester) async {
        final f = await prepare(tester, trashCount: 0, wide: true);
        await flow.tap(tester, find.byTooltip('记录操作'));
        await flow.tap(tester, find.text(share ? '逐篇授权' : '删除').last);
        if (share) {
          await tester.enterText(find.byType(TextField).last, '是');
        }
        await tester.runAsync(
          () => f.vault.putEntry(
            DiaryEntry.fromJson({
              ...commitEntry('newer').toJson(),
              'title': '新版本',
            }),
          ),
        );
        final bytes = await tester.runAsync(() => f.store.file.readAsBytes());
        if (share) {
          await flow.tap(tester, find.text('确认').last);
          expect(find.text('确认新的授权范围？'), findsOneWidget);
        }
        await tester.tap(find.text(share ? '确认' : '删除').last);
        await flow.until(
          tester,
          () => find.textContaining('记录内容或权限已变化').evaluate().isNotEmpty,
        );
        expect(
          (await flow.readWhilePumping(
            tester,
            f.vault.listEntries,
          )).single.title,
          '新版本',
        );
        expect(await tester.runAsync(() => f.store.file.readAsBytes()), bytes);
      },
    );
  }
  testWidgets(
    'small large-text trash excludes read-only rows and disables repeated actions',
    (tester) async {
      tester.view.physicalSize = const Size(320, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      var calls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.4)),
            child: Scaffold(
              body: TrashPage(
                entries: [trashEntry('own'), trashEntry('shared')],
                manageable: {'own'},
                session: const Text('测试空间'),
                onBack: () {},
                onApply: (r) async {
                  calls++;
                  expect(r.entries.single.id, 'own');
                  return TrashResult(cancelled: true);
                },
              ),
            ),
          ),
        ),
      );
      await selectAll(tester);
      expect(find.text('恢复 (1)'), findsOneWidget);
      expect(find.text('只读'), findsOneWidget);
      expect(
        tester.widgetList<Checkbox>(find.byType(Checkbox)).last.onChanged,
        isNull,
      );
      await flow.tap(tester, find.text('恢复 (1)'));
      expect(calls, 1);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
