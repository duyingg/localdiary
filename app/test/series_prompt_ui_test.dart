import 'package:app/core/diary_entry.dart';
import 'package:app/core/series_document.dart';
import 'package:app/ui/series_editor.dart';
import 'package:app/ui/series_chapter_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<SeriesEditorState> host(
  WidgetTester tester, {
  required VoidCallback onDelete,
  required ValueChanged<DiaryEntry> onSave,
}) async {
  final entry = DiaryEntry(
    id: 'series',
    type: '连载',
    title: '连载',
    body: SeriesDocument(
      synopsis: '',
      startedAt: '2026-11-13',
      chapters: [
        SeriesChapter(title: '首篇', body: '正文', createdAt: '2026-11-13'),
      ],
    ).encode(),
    tags: '',
    date: '2026-11-13',
    pinned: false,
  );
  await tester.pumpWidget(
    MaterialApp(
      home: SeriesEditor(
        entry: entry,
        isNew: false,
        spaceName: '私人',
        onSave: (entry) async => onSave(entry),
        onMove: () async => false,
        onDelete: () async => onDelete(),
      ),
    ),
  );
  return tester.state<SeriesEditorState>(find.byType(SeriesEditor));
}

Future<void> deleteDialog(WidgetTester tester) async {
  await tester.tap(find.byTooltip('连载操作'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('删除连载'));
  await tester.pumpAndSettle();
}

Future<void> cover(WidgetTester tester, BuildContext context) async {
  Navigator.of(context).push<void>(
    MaterialPageRoute(builder: (_) => const Scaffold(body: Text('new route'))),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('covered series deletion cannot commit or pop the new route', (
    tester,
  ) async {
    var deletes = 0;
    final editor = await host(
      tester,
      onDelete: () => deletes++,
      onSave: (_) {},
    );
    await deleteDialog(tester);
    final old = tester
        .widget<FilledButton>(find.widgetWithText(FilledButton, '删除'))
        .onPressed!;
    await cover(tester, editor.context);
    old();
    await tester.pumpAndSettle();
    expect(find.text('new route'), findsOneWidget);
    expect(deletes, 0);
    expect(editor.document.chapters, hasLength(1));
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets(
    'locking a series cancels its pending confirmation without waiting for input',
    (tester) async {
      var deletes = 0;
      final editor = await host(
        tester,
        onDelete: () => deletes++,
        onSave: (_) {},
      );
      await deleteDialog(tester);
      final old = tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '删除'))
          .onPressed!;
      await editor.flushForLock();
      await tester.pumpAndSettle();
      expect(find.text('删除连载？'), findsNothing);
      old();
      await tester.pumpAndSettle();
      expect(deletes, 0);
      expect(editor.editor.locked, isTrue);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'a retained chapter completion cannot close a covering route or finish twice',
    (tester) async {
      final writes = <DiaryEntry>[];
      final editor = await host(tester, onDelete: () {}, onSave: writes.add);
      await tester.tap(find.byTooltip('新增内容'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).first, '第二篇');
      await tester.enterText(find.byType(TextField).last, '新内容');
      final complete = tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '完成'))
          .onPressed!;
      final chapter = tester.state<SeriesChapterEditorState>(
        find.byType(SeriesChapterEditor),
      );
      await cover(tester, chapter.context);
      complete();
      await tester.pumpAndSettle();
      expect(find.text('new route'), findsOneWidget);
      Navigator.of(chapter.context).pop();
      await tester.pumpAndSettle();
      complete();
      complete();
      await tester.pumpAndSettle();
      expect(find.byType(SeriesChapterEditor), findsNothing);
      expect(editor.document.chapters, hasLength(2));
      expect(editor.document.chapters.last.title, '第二篇');
      expect(writes, isNotEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
