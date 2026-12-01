import 'dart:async';

import 'package:app/core/diary_entry.dart';
import 'package:app/core/series_document.dart';
import 'package:app/ui/series_edit_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';

DiaryEntry seriesEntry({
  String title = '连载',
  List<SeriesChapter> chapters = const [],
}) => DiaryEntry(
  id: 'series',
  type: '连载',
  title: title,
  body: SeriesDocument(
    synopsis: '',
    chapters: chapters,
    startedAt: '2026-11-12',
  ).encode(),
  tags: '标签',
  date: '2026-11-12',
  pinned: true,
);
SeriesChapter chapter(ChapterEdit edit, String text) =>
    SeriesChapter(title: '章节', body: text, createdAt: edit.createdAt);

void main() {
  test(
    'caret changes and untouched child routes do not write the archive',
    () async {
      var writes = 0, activities = 0;
      final editor = SeriesEditController(
        entry: seriesEntry(),
        isNew: false,
        onSave: (_) async => writes++,
        onActivity: () => activities++,
      );
      addTearDown(editor.dispose);
      editor.title.selection = const TextSelection.collapsed(offset: 1);
      final child = editor.beginChapter();
      editor.updateChapter(child, null);
      await editor.finishChapter(child, null);
      await editor.saver.flush();
      expect(writes, 0);
      expect(activities, greaterThan(0));
      editor.setFinished(true);
      await editor.saver.flush();
      expect(writes, 1);
    },
  );
  test(
    'chapter autosave and route completion merge once with one creation time',
    () async {
      final gate = Completer<void>();
      final writes = <DiaryEntry>[];
      var now = DateTime(2026, 11, 12);
      final editor = SeriesEditController(
        entry: seriesEntry(),
        isNew: false,
        now: () => now,
        onSave: (e) async {
          writes.add(e);
          if (writes.length == 1) await gate.future;
        },
      );
      addTearDown(editor.dispose);
      final edit = editor.beginChapter();
      editor.updateChapter(edit, chapter(edit, 'first'));
      final firstSave = editor.saver.flush();
      now = DateTime(2026, 11, 13);
      editor.updateChapter(edit, chapter(edit, 'latest'));
      final closing = editor.finishChapter(edit, chapter(edit, 'latest'));
      gate.complete();
      await Future.wait([firstSave, closing]);
      final doc = SeriesDocument.parse(writes.last.body);
      expect(doc.chapters.single.body, 'latest');
      expect(doc.chapters.single.createdAt, '2026-11-12T00:00:00.000');
      expect(editor.document.chapters, hasLength(1));
      expect(writes.last.tags, '标签');
      expect(writes.last.pinned, isTrue);
    },
  );
  test(
    'late child callbacks cannot rewrite a completed or different chapter edit',
    () async {
      final writes = <DiaryEntry>[];
      final editor = SeriesEditController(
        entry: seriesEntry(),
        isNew: false,
        onSave: (e) async => writes.add(e),
      );
      addTearDown(editor.dispose);
      final first = editor.beginChapter();
      editor.updateChapter(first, chapter(first, 'kept'));
      await editor.finishChapter(first, null);
      final second = editor.beginChapter();
      editor.updateChapter(first, chapter(first, 'late'));
      await editor.finishChapter(first, chapter(first, 'late result'));
      editor.updateChapter(second, chapter(second, 'second'));
      await editor.finishChapter(second, null);
      expect(
        SeriesDocument.parse(writes.last.body).chapters.map((e) => e.body),
        ['kept', 'second'],
      );
    },
  );
  test('clearing an autosaved new chapter removes only that draft', () async {
    final writes = <DiaryEntry>[];
    final editor = SeriesEditController(
      entry: seriesEntry(
        chapters: [
          const SeriesChapter(
            title: 'existing',
            body: 'keep',
            createdAt: '2026-11-11',
          ),
        ],
      ),
      isNew: false,
      onSave: (e) async => writes.add(e),
    );
    addTearDown(editor.dispose);
    final edit = editor.beginChapter();
    editor.updateChapter(edit, chapter(edit, 'temporary'));
    await editor.saver.flush();
    expect(SeriesDocument.parse(writes.last.body).chapters, hasLength(2));
    editor.updateChapter(edit, null);
    await editor.finishChapter(edit, null);
    expect(SeriesDocument.parse(writes.last.body).chapters.single.body, 'keep');
  });
  test('locking retains unfinished chapter and ignores route results after the mask', () async {
    final writes = <DiaryEntry>[];
    final editor = SeriesEditController(
      entry: seriesEntry(),
      isNew: false,
      onSave: (e) async => writes.add(e),
    );
    addTearDown(editor.dispose);
    final edit = editor.beginChapter();
    editor.updateChapter(edit, chapter(edit, 'private draft'));
    await editor.flushForLock();
    editor.updateChapter(edit, chapter(edit, 'late'));
    await editor.finishChapter(edit, chapter(edit, 'late result'));
    expect(
      SeriesDocument.parse(editor.recoverySnapshot.body).chapters.single.body,
      'private draft',
    );
    expect(
      SeriesDocument.parse(writes.single.body).chapters.single.body,
      'private draft',
    );
  });
  test('confirmed deletion can discard invalid unsaved input and rejects later edits', () async {
    var saves = 0, deletes = 0;
    final editor = SeriesEditController(
      entry: seriesEntry(),
      isNew: false,
      onSave: (_) async => saves++,
    );
    addTearDown(editor.dispose);
    editor.title.clear();
    editor.setGoalKind('words');
    editor.goal.text = '-1';
    await editor.delete(() async => deletes++);
    expect(deletes, 1);
    expect(saves, 0);
    expect(editor.finished, isTrue);
    editor.title.text = 'late';
    await editor.flushForLock();
    expect(saves, 0);
  });
  test(
    'delete failure preserves the current draft and allows a later save',
    () async {
      final writes = <DiaryEntry>[];
      final editor = SeriesEditController(
        entry: seriesEntry(),
        isNew: false,
        onSave: (e) async => writes.add(e),
      );
      addTearDown(editor.dispose);
      editor.title.text = 'unsaved title';
      await expectLater(
        editor.delete(() async => throw StateError('denied')),
        throwsStateError,
      );
      expect(editor.acceptsEdits, isTrue);
      await editor.finish();
      expect(writes.single.title, 'unsaved title');
    },
  );
  test(
    'lock does not wait for a pending share dialog or start a late share',
    () async {
      final prompt = Completer<bool>();
      final editor = SeriesEditController(
        entry: seriesEntry(),
        isNew: false,
        onSave: (_) async {},
      );
      addTearDown(editor.dispose);
      final sharing = editor.share(() => prompt.future);
      await Future<void>.delayed(Duration.zero);
      await editor.flushForLock();
      expect(editor.locked, isTrue);
      prompt.complete(false);
      expect(await sharing, isFalse);
    },
  );
  test(
    'metadata-only new draft survives locking with a default title',
    () async {
      final writes = <DiaryEntry>[];
      final editor = SeriesEditController(
        entry: seriesEntry(title: ''),
        isNew: true,
        onSave: (e) async => writes.add(e),
      );
      addTearDown(editor.dispose);
      editor.setFinished(true);
      await editor.flushForLock();
      expect(writes.single.title, '未命名连载');
      expect(SeriesDocument.parse(writes.single.body).finished, isTrue);
    },
  );
}
