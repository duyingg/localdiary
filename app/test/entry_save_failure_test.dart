import 'dart:async';

import 'package:app/ui/entry_editor.dart';
import 'package:app/core/diary_entry.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('close drains edits made while its first write is in flight', (
    tester,
  ) async {
    final key = GlobalKey<EntryEditorState>();
    final gate = Completer<void>();
    final writes = <DiaryEntry>[];
    await tester.pumpWidget(
      MaterialApp(
        home: EntryEditor(
          key: key,
          initial: null,
          id: 'latest-close',
          onAutosave: (entry) async {
            writes.add(entry);
            if (writes.length == 1) await gate.future;
          },
        ),
      ),
    );
    await tester.enterText(find.byType(TextField).first, 'first');
    final closing = key.currentState!.flushAndClose();
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, 'latest');
    gate.complete();
    await closing;
    expect(writes.map((v) => v.title), ['first', 'latest']);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('clearing a newly autosaved record writes the empty content', (
    tester,
  ) async {
    final key = GlobalKey<EntryEditorState>();
    final gate = Completer<void>();
    final writes = <DiaryEntry>[];
    await tester.pumpWidget(
      MaterialApp(
        home: EntryEditor(
          key: key,
          initial: null,
          id: 'clear-saved',
          onAutosave: (entry) async {
            writes.add(entry);
            if (writes.length == 1) await gate.future;
          },
        ),
      ),
    );
    await tester.enterText(find.byType(TextField).first, 'erase me');
    await tester.pump(const Duration(milliseconds: 800));
    expect(writes, hasLength(1));
    await tester.enterText(find.byType(TextField).first, '');
    final closing = key.currentState!.flushAndClose(force: true);
    gate.complete();
    await closing;
    expect(writes.map((v) => v.title), ['erase me', '']);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('forced lock joins an already pending normal close', (
    tester,
  ) async {
    final key = GlobalKey<EntryEditorState>();
    final pending = Completer<void>();
    await tester.pumpWidget(
      MaterialApp(
        home: EntryEditor(
          key: key,
          initial: null,
          id: 'join-close',
          onAutosave: (_) => pending.future,
        ),
      ),
    );
    await tester.enterText(find.byType(TextField).first, '保存中的编辑');
    final normal = key.currentState!.flushAndClose();
    var locked = false;
    final force = key.currentState!
        .flushAndClose(force: true)
        .then((_) => locked = true);
    await tester.pump();
    expect(locked, isFalse);
    pending.complete();
    await normal;
    await force;
    expect(locked, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('restored existing draft is saved without another edit', (
    tester,
  ) async {
    final key = GlobalKey<EntryEditorState>();
    final writes = <DiaryEntry>[];
    await tester.pumpWidget(
      MaterialApp(
        home: EntryEditor(
          key: key,
          initial: DiaryEntry(
            id: 'existing',

            type: '日记',
            title: '恢复的新标题',
            body: '修改后的正文',
            tags: '',
            date: '2026-10-13',
            pinned: false,
          ),
          restoredAfterFailedSave: true,
          recoveryWasPersisted: true,

          id: 'existing',
          onAutosave: (entry) async => writes.add(entry),
        ),
      ),
    );
    expect(key.currentState!.recoveryWasPersisted, isTrue);
    await key.currentState!.flushAndClose(force: true);
    expect(writes.single.title, '恢复的新标题');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('lock waits for failed in-flight autosave and preserves draft', (
    tester,
  ) async {
    final key = GlobalKey<EntryEditorState>();
    final pending = Completer<void>();
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: EntryEditor(
          key: key,
          initial: null,

          id: 'pending',
          onAutosave: (_) {
            calls++;
            return calls == 1
                ? pending.future
                : Future.error(Exception('disk full'));
          },
        ),
      ),
    );
    await tester.enterText(find.byType(TextField).first, '正在保存的草稿');
    await tester.pump(const Duration(milliseconds: 800));
    expect(calls, 1);
    final closing = key.currentState!.flushAndClose(force: true);
    final failed = expectLater(closing, throwsException);
    pending.completeError(Exception('disk full'));
    await failed;
    await tester.pump();
    expect(calls, 2);
    expect(key.currentState!.recoverySnapshot.title, '正在保存的草稿');
    expect(find.byType(EntryEditor), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('forced close keeps a failed draft available for recovery', (
    tester,
  ) async {
    final key = GlobalKey<EntryEditorState>();
    await tester.pumpWidget(
      MaterialApp(
        home: EntryEditor(
          key: key,
          initial: null,

          id: 'failed-draft',
          onAutosave: (_) async => throw Exception('disk full'),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField).first, '未保存的标题');
    await expectLater(
      key.currentState!.flushAndClose(force: true),
      throwsException,
    );
    await tester.pump();
    expect(key.currentState!.recoverySnapshot.title, '未保存的标题');
    expect(find.byType(EntryEditor), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
