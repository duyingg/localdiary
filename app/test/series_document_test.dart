import 'dart:async';

import 'package:app/core/holiday_ics.dart';
import 'package:app/core/diary_entry.dart';
import 'package:app/core/series_document.dart';
import 'package:app/ui/series_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'invalid goal remains available in the draft and can be corrected',
    (tester) async {
      final writes = <DiaryEntry>[];
      await tester.pumpWidget(
        MaterialApp(
          home: SeriesEditor(
            entry: DiaryEntry(
              id: 'series',
              type: '连载',
              title: '目标测试',
              body: SeriesDocument(
                synopsis: '',
                chapters: [],
                startedAt: '2026-11-12',
                goalKind: 'chapters',
                goalInput: '2',
              ).encode(),
              tags: '',
              date: '2026-11-12',
              pinned: false,
            ),
            isNew: false,
            spaceName: '测试空间',
            onSave: (entry) async => writes.add(entry),
            onMove: () async => false,
            onDelete: () async {},
          ),
        ),
      );
      final goal = find.widgetWithText(TextField, '2');
      await tester.ensureVisible(goal);
      await tester.pumpAndSettle();
      await tester.enterText(goal, '-1');
      await tester.pump(const Duration(milliseconds: 800));
      expect(writes, isEmpty);
      final dynamic state = tester.state(find.byType(SeriesEditor));
      final DiaryEntry draft = state.recoverySnapshot;
      expect(SeriesDocument.parse(draft.body).goalInput, '-1');
      await tester.enterText(find.widgetWithText(TextField, '-1'), '3');
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      expect(SeriesDocument.parse(writes.last.body).goalValue, 3);
    },
  );

  testWidgets('series close includes text entered during an in-flight save', (
    tester,
  ) async {
    final gate = Completer<void>();
    final writes = <DiaryEntry>[];
    await tester.pumpWidget(
      MaterialApp(
        home: SeriesEditor(
          entry: DiaryEntry(
            id: 'series-latest',
            type: '连载',
            title: 'original',
            body: SeriesDocument(
              synopsis: '',
              chapters: [],
              startedAt: '2026-11-12',
            ).encode(),
            tags: '',
            date: '2026-11-12',
            pinned: false,
          ),
          isNew: false,
          spaceName: '测试',
          onSave: (entry) async {
            writes.add(entry);
            if (writes.length == 1) await gate.future;
          },
          onMove: () async => false,
          onDelete: () async {},
        ),
      ),
    );
    await tester.enterText(find.byType(TextField).first, 'first');
    await tester.tap(find.text('完成').last);
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, 'latest');
    gate.complete();
    await tester.pumpAndSettle();
    expect(writes.map((v) => v.title), ['first', 'latest']);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('unfinished chapter text is autosaved before leaving its route', (
    tester,
  ) async {
    final writes = <DiaryEntry>[];
    await tester.pumpWidget(
      MaterialApp(
        home: SeriesEditor(
          entry: DiaryEntry(
            id: 'draft-series',
            type: '连载',
            title: '章节草稿测试',
            body: SeriesDocument(
              synopsis: '',
              chapters: const [],
              startedAt: '2026-11-12',
            ).encode(),
            tags: '',
            date: '2026-10-12',
            pinned: false,
          ),
          isNew: false,
          spaceName: '当前空间',
          onSave: (entry) async => writes.add(entry),
          onMove: () async => false,
          onDelete: () async {},
        ),
      ),
    );
    await tester.tap(find.byTooltip('新增内容'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '尚未点完成的章节正文');
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pump();
    expect(
      SeriesDocument.parse(writes.last.body).chapters.single.body,
      '尚未点完成的章节正文',
    );
    expect(
      SeriesDocument.parse(writes.last.body).chapters.single.title,
      '未命名内容',
    );
    await tester.enterText(find.byType(TextField).first, '补充标题');
    await tester.tap(find.text('完成').last);
    await tester.pumpAndSettle();
    expect(SeriesDocument.parse(writes.last.body).chapters, hasLength(1));
    expect(
      SeriesDocument.parse(writes.last.body).chapters.single.title,
      '补充标题',
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('连载编辑页手动完结会保存，默认没有目标进度', (tester) async {
    final writes = <DiaryEntry>[];
    await tester.pumpWidget(
      MaterialApp(
        home: SeriesEditor(
          entry: DiaryEntry(
            id: 'series',
            type: '连载',
            title: '测试连载',
            body: SeriesDocument(
              synopsis: '',
              chapters: const [],
              startedAt: '2026-11-12',
            ).encode(),
            tags: '',
            date: DateTime.now().toIso8601String(),
            pinned: false,
          ),
          isNew: false,
          spaceName: '测试空间',
          onSave: (entry) async => writes.add(entry),
          onMove: () async => false,
          onDelete: () async {},
        ),
      ),
    );
    expect(find.byType(LinearProgressIndicator), findsNothing);
    await tester.tap(find.byType(SwitchListTile));
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pump();
    expect(writes, isNotEmpty);
    expect(SeriesDocument.parse(writes.last.body).finished, isTrue);
  });

  test('连载目标进度不会自动设置完结，当前格式可往返', () {
    final old = SeriesDocument(
      synopsis: '初稿',
      startedAt: '2026-11-12',
      chapters: [
        SeriesChapter(title: '一', body: '正文', createdAt: '2026-11-12'),
      ],
    );
    expect(old.finished, isFalse);
    expect(old.updatedDays, 1);
    final updated = old.copyWith(goalKind: 'chapters', goalInput: '1');
    expect(updated.progress, 1);
    expect(updated.finished, isFalse);
    expect(
      SeriesDocument.parse(updated.copyWith(finished: true).encode()).finished,
      isTrue,
    );
    expect(updated.copyWith(goalKind: 'none', goalInput: '').progress, isNull);
  });

  test('ICS 读取折行、年度重复和一次性节日', () {
    final values = parseHolidayIcs('''BEGIN:VCALENDAR
BEGIN:VEVENT
DTSTART;VALUE=DATE:20261001
SUMMARY:国庆
 节
RRULE:FREQ=YEARLY
END:VEVENT
BEGIN:VEVENT
DTSTART;VALUE=DATE:20261009
SUMMARY:纪念日
END:VEVENT
END:VCALENDAR''');
    expect(values.length, 2);
    expect(values.first.title, '国庆节');
    expect(values.first.occurrenceIn(2027), DateTime(2027, 10, 1));
    expect(values.last.occurrenceIn(2027), isNull);
  });
}
