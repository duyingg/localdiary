import 'package:app/core/diary_entry.dart';
import 'package:app/ui/entry_editor.dart';
import 'package:app/ui/home_page.dart';
import 'package:app/ui/series_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'home_user_flows_test.dart' as flow;
import 'series_edit_controller_test.dart' show seriesEntry;
import 'support/commit_fixture.dart';

Future<CommitFixture> prepare(WidgetTester tester, bool series) async {
  tester.view.physicalSize = const Size(430, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final f = (await tester.runAsync(CommitFixture.create))!;
  if (series) {
    await tester.runAsync(() => f.vault.putEntry(seriesEntry(title: '待编辑的连载')));
  }
  await tester.pumpWidget(MaterialApp(home: HomePage(initialVault: f.vault)));
  await flow.until(
    tester,
    () => find.byType(NavigationBar).evaluate().isNotEmpty,
  );
  if (series) await flow.tap(tester, find.text('连载').last);
  return f;
}

void main() {
  for (final series in [false, true]) {
    testWidgets(
      '${series ? 'series' : 'ordinary'} conflict keeps typed text and restores a separate record',
      (tester) async {
        final f = await prepare(tester, series);
        final editorType = series ? SeriesEditor : EntryEditor;
        await flow.tap(tester, find.text(series ? '待编辑的连载' : '原始标题').first);
        expect(find.byType(editorType), findsOneWidget);
        await tester.enterText(find.byType(TextField).first, '未保存的冲突草稿');
        await tester.runAsync(() async {
          if (series) {
            await f.vault.deleteEntry('series');
          } else {
            await f.vault.putEntry(
              DiaryEntry.fromJson({
                ...commitEntry('newer').toJson(),
                'title': '较新的记录',
              }),
            );
          }
        });
        final bytes = await tester.runAsync(() => f.store.file.readAsBytes());
        await tester.tap(find.text('完成'));
        await flow.until(
          tester,
          () => find.textContaining('记录已被修改').evaluate().isNotEmpty,
        );
        expect(find.byType(editorType), findsOneWidget);
        expect(
          tester
              .widget<TextField>(find.byType(TextField).first)
              .controller!
              .text,
          '未保存的冲突草稿',
        );
        expect(await tester.runAsync(() => f.store.file.readAsBytes()), bytes);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await flow.until(
          tester,
          () =>
              f.vault.isFree &&
              find.textContaining('草稿已加密暂存').evaluate().isNotEmpty,
        );
        await tester.pumpAndSettle();
        expect(find.byType(editorType), findsNothing);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await flow.tap(tester, find.text('切换密码'));
        await tester.enterText(find.byType(TextField), CommitFixture.password);
        await tester.pump();
        await tester.ensureVisible(find.text('进入'));
        await tester.tap(find.text('进入'));
        await flow.until(
          tester,
          () => find.byType(editorType).evaluate().isNotEmpty,
        );
        await tester.pumpAndSettle();
        expect(
          tester
              .widget<TextField>(find.byType(TextField).first)
              .controller!
              .text,
          '未保存的冲突草稿（恢复草稿）',
        );
        await tester.tap(find.text('完成'));
        await flow.until(
          tester,
          () => find.byType(editorType).evaluate().isEmpty,
        );
        await tester.pumpAndSettle();
        final entries = await flow.readWhilePumping(
          tester,
          f.vault.listEntries,
        );
        final restored = entries.singleWhere(
          (e) => e.title == '未保存的冲突草稿（恢复草稿）',
        );
        expect(restored.id, isNot(series ? 'series' : 'record'));
        if (series) {
          expect(
            (await flow.readWhilePumping(
              tester,
              () => f.vault.listEntries(trash: true),
            )).single.id,
            'series',
          );
        } else {
          expect(entries.singleWhere((e) => e.id == 'record').body, 'newer');
        }
        expect(
          await flow.readWhilePumping(tester, f.vault.pendingRecoveryDraft),
          isNull,
        );
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(f.dispose);
      },
    );

    testWidgets(
      '${series ? 'series' : 'ordinary'} stale list refreshes instead of opening an unbound editor',
      (tester) async {
        final f = await prepare(tester, series);
        final original = series
            ? seriesEntry(title: '待编辑的连载')
            : commitEntry('original');
        await tester.runAsync(
          () => f.vault.putEntry(
            DiaryEntry.fromJson({...original.toJson(), 'title': '较新的记录'}),
          ),
        );
        await flow.tap(tester, find.text(original.title).first);
        await flow.until(
          tester,
          () => find.text('较新的记录').evaluate().isNotEmpty,
        );
        expect(find.byType(series ? SeriesEditor : EntryEditor), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(f.dispose);
      },
    );
  }
}
