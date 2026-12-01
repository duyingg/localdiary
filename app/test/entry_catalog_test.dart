import 'package:app/core/diary_entry.dart';
import 'package:app/core/entry_catalog.dart';
import 'package:app/core/series_document.dart';
import 'package:flutter_test/flutter_test.dart';

DiaryEntry row(
  String id, {
  String type = '便签',
  String? title,
  String body = '',
  String tags = '',
  String date = '2026-11-12T12:00:00',
  bool pinned = false,
  bool completed = false,
}) => DiaryEntry(
  id: id,
  type: type,
  title: title ?? id,
  body: body,
  tags: tags,
  date: date,
  pinned: pinned,
  completed: completed,
);

void main() {
  test('record query combines exact tags, type, day and case-insensitive body search', () {
    final catalog = EntryCatalog([
      row('match', type: '日记', body: 'Hello WORLD', tags: ' 工作, 周记 '),
      row(
        'wrong-day',
        type: '日记',
        body: 'world',
        tags: '工作',
        date: '2026-11-11',
      ),
      row('wrong-tag', type: '日记', body: 'world', tags: '工作笔记'),
      row('wrong-type', body: 'world', tags: '工作'),
      row('serial', type: '连载', tags: '隐藏标签'),
    ]);
    expect(
      catalog
          .selectRecords(
            RecordQuery(
              text: ' WORLD ',
              kind: RecordKind.diary,
              tag: '工作',
              day: DateTime(2026, 11, 12, 23),
            ),
          )
          .map((e) => e.id),
      ['match'],
    );
    expect(catalog.tags, ['周记', '工作', '工作笔记']);
  });
  test('pinned and chronological modes are deterministic without changing source order', () {
    final source = [
      row('z'),
      row('a'),
      row('old', pinned: true, date: '2026-11-01'),
    ];
    final catalog = EntryCatalog(source);
    expect(catalog.selectRecords(const RecordQuery()).map((e) => e.id), [
      'old',
      'a',
      'z',
    ]);
    expect(
      catalog
          .selectRecords(const RecordQuery(order: RecordOrder.date))
          .map((e) => e.id),
      ['a', 'z', 'old'],
    );
    expect(source.map((e) => e.id), ['z', 'a', 'old']);
    expect(() => catalog.records.clear(), throwsUnsupportedError);
  });
  test(
    'memo checklist preserves physical row numbers and standalone completion',
    () {
      final catalog = EntryCatalog([
        row('check', type: '备忘录', body: '说明\n- [ ] 事项 A\n\n- [x] 事项 B'),
        row(
          'standalone',
          type: '备忘录',
          title: '',
          body: '普通说明',
          completed: true,
        ),
        row('note', body: '- [ ] 不是待办'),
      ]);
      expect(catalog.todos.map((e) => e.lineIndex), [1, 3, null]);
      expect(catalog.todos.map((e) => e.title), ['事项 A', '事项 B', '无标题待办']);
      expect(catalog.todos.map((e) => e.done), [false, true, true]);
    },
  );
  test(
    'todo day boundaries and searches use one supplied clock per grouping',
    () {
      final catalog = EntryCatalog([
        row('old', type: '备忘录', title: 'Work old', date: '2026-11-11T23:59:59'),
        row(
          'today',
          type: '备忘录',
          title: 'Work today',
          date: '2026-11-12T00:00:00',
        ),
        row(
          'late',
          type: '备忘录',
          title: 'Work late',
          date: '2026-11-12T23:59:59',
        ),
        row(
          'next',
          type: '备忘录',
          title: 'Work next',
          date: '2026-11-13T00:00:00',
        ),
        row('done', type: '备忘录', title: 'Work done', completed: true),
      ]);
      final groups = catalog.selectTodos(' WORK ', DateTime(2026, 11, 12, 23));
      expect(groups.overdue.map((e) => e.entry.id), ['old']);
      expect(groups.today.map((e) => e.entry.id), ['today', 'late']);
      expect(groups.later.map((e) => e.entry.id), ['next']);
      expect(groups.finished.map((e) => e.entry.id), ['done']);
      expect(
        catalog.selectTodos('absent', DateTime(2026, 11, 12)).isEmpty,
        isTrue,
      );
    },
  );
  test(
    'series filters use manual completion independent of reaching the target',
    () {
      final catalog = EntryCatalog([
        row(
          'ongoing',
          type: '连载',
          body: SeriesDocument(
            synopsis: '',
            chapters: [],
            startedAt: '2026-11-12',
          ).encode(),
        ),
        row(
          'finished',
          type: '连载',
          body: SeriesDocument(
            synopsis: '',
            chapters: [],
            startedAt: '2026-11-12',
            finished: true,
          ).encode(),
        ),
      ]);
      expect(catalog.selectSeries(SeriesFilter.all).length, 2);
      expect(
        catalog.selectSeries(SeriesFilter.ongoing).single.entry.id,
        'ongoing',
      );
      expect(
        catalog.selectSeries(SeriesFilter.finished).single.entry.id,
        'finished',
      );
    },
  );
}
