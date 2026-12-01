import 'package:app/core/series_document.dart';
import 'package:app/ui/home_page.dart';
import 'package:app/ui/series_editor.dart';
import 'package:app/ui/series_chapter_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/commit_fixture.dart';
import 'series_edit_controller_test.dart' show seriesEntry;
import 'home_user_flows_test.dart' as flow;

Future<CommitFixture> openSeries(WidgetTester tester) async {
  tester.view.physicalSize = const Size(430, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final f = (await tester.runAsync(CommitFixture.create))!;
  await tester.runAsync(() => f.vault.putEntry(seriesEntry(title: '独立连载')));
  await tester.pumpWidget(MaterialApp(home: HomePage(initialVault: f.vault)));
  await flow.until(
    tester,
    () => find.byType(NavigationBar).evaluate().isNotEmpty,
  );
  await flow.tap(tester, find.text('连载').last);
  await flow.tap(tester, find.text('独立连载'));
  return f;
}

Future<void> dispose(WidgetTester tester, CommitFixture f) async {
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.runAsync(f.dispose);
}

void main() {
  testWidgets(
    'deleted series closes and read retry does not submit deletion twice',
    (tester) async {
      final f = await openSeries(tester);
      await flow.tap(tester, find.byTooltip('连载操作'));
      await flow.tap(tester, find.text('删除连载'));
      expect(find.textContaining('尚未保存的改动会放弃'), findsOneWidget);
      final replacements = f.io.replacements;
      f.io.afterReplace = () async {
        f.store.failReads = true;
      };
      await tester.tap(find.text('删除'));
      await flow.until(
        tester,
        () => find.text('更改已保存，列表待刷新').evaluate().isNotEmpty,
      );
      await tester.pumpAndSettle();
      expect(find.byType(SeriesEditor), findsNothing);
      expect(f.io.replacements, replacements + 1);
      final reads = f.store.reads;
      await tester.tap(find.text('重新读取'));
      await flow.until(
        tester,
        () =>
            f.store.reads > reads &&
            find.text('更改已保存，列表待刷新').evaluate().isNotEmpty,
      );
      expect(f.io.replacements, replacements + 1);
      f.store.failReads = false;
      await tester.tap(find.text('重新读取'));
      await flow.until(tester, () => find.text('还没有连载').evaluate().isNotEmpty);
      final trash = await flow.readWhilePumping(
        tester,
        () => f.vault.listEntries(trash: true),
      );
      expect(trash.single.title, '独立连载');
      expect(f.io.replacements, replacements + 1);
      await dispose(tester, f);
    },
  );
  testWidgets(
    'background lock closes delete confirmation without waiting for user input',
    (tester) async {
      final f = await openSeries(tester);
      await flow.tap(tester, find.byTooltip('连载操作'));
      await flow.tap(tester, find.text('删除连载'));
      final bytes = await tester.runAsync(() => f.store.file.readAsBytes());
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await flow.until(
        tester,
        () =>
            f.vault.isFree && find.byType(NavigationBar).evaluate().isNotEmpty,
      );
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(SeriesEditor), findsNothing);
      expect(await tester.runAsync(() => f.store.file.readAsBytes()), bytes);
      await dispose(tester, f);
    },
  );
  testWidgets(
    'background lock saves the unfinished child once and ignores its late callback',
    (tester) async {
      final f = await openSeries(tester);
      await flow.tap(tester, find.byTooltip('新增内容'));
      await tester.enterText(find.byType(TextField).last, '尚未点完成的私密内容');
      final child = tester.widget<SeriesChapterEditor>(
        find.byType(SeriesChapterEditor),
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await flow.until(
        tester,
        () =>
            f.vault.isFree && find.byType(NavigationBar).evaluate().isNotEmpty,
      );
      await tester.pumpAndSettle();
      expect(find.byType(SeriesChapterEditor), findsNothing);
      expect(find.text('尚未点完成的私密内容'), findsNothing);
      final bytes = await tester.runAsync(() => f.store.file.readAsBytes());
      final late = SeriesChapter(
        title: 'late',
        body: 'late',
        createdAt: child.edit.createdAt,
      );
      child.owner.updateChapter(child.edit, late);
      await child.owner.finishChapter(child.edit, late);
      expect(await tester.runAsync(() => f.store.file.readAsBytes()), bytes);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(() => f.vault.unlock(CommitFixture.password));
      final entries = (await tester.runAsync(() => f.vault.listEntries()))!;
      final document = SeriesDocument.parse(
        entries.singleWhere((e) => e.id == 'series').body,
      );
      expect(document.chapters.single.body, '尚未点完成的私密内容');
      expect(document.chapters.single.title, '未命名内容');
      expect(
        await tester.runAsync(() => f.vault.pendingRecoveryDraft()),
        isNull,
      );
      await dispose(tester, f);
    },
  );
  testWidgets(
    'standalone series and chapter editors fit a small window with large text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 780),
              textScaler: TextScaler.linear(1.4),
            ),
            child: SeriesEditor(
              entry: seriesEntry(),
              isNew: false,
              spaceName: '测试空间',
              onSave: (_) async {},
              onMove: () async => false,
              onDelete: () async {},
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      await flow.tap(tester, find.byTooltip('新增内容'));
      await tester.enterText(find.byType(TextField).first, '标题');
      await tester.enterText(find.byType(TextField).last, '正文');
      await flow.tap(tester, find.text('完成').last);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
