import 'package:app/core/diary_entry.dart';
import 'package:app/core/vault_exception.dart';
import 'package:app/ui/entry_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

DiaryEntry original() => DiaryEntry(
  id: 'entry',
  type: '日记',
  title: 'private title',
  body: 'private body',
  tags: 'tag',
  date: '2026-11-13',
  pinned: false,
);

void main() {
  testWidgets(
    'selection and composing-only changes do not save unchanged content',
    (tester) async {
      final writes = <DiaryEntry>[];
      await tester.pumpWidget(
        MaterialApp(
          home: EntryEditor(
            initial: original(),
            id: 'entry',
            onAutosave: (entry) async => writes.add(entry),
          ),
        ),
      );
      final state = tester.state<EntryEditorState>(find.byType(EntryEditor));
      state.editor.title.selection = const TextSelection.collapsed(offset: 2);
      state.editor.body.value = state.editor.body.value.copyWith(
        composing: const TextRange(start: 0, end: 2),
      );
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(writes, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'failed forced close keeps its editor masked and its draft available',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: EntryEditor(
            initial: original(),
            id: 'entry',
            onAutosave: (_) async => throw VaultException('injected failure'),
          ),
        ),
      );
      final state = tester.state<EntryEditorState>(find.byType(EntryEditor));
      state.editor.title.text = 'pending private draft';
      await expectLater(
        state.flushAndClose(force: true),
        throwsA(isA<VaultException>()),
      );
      await tester.pump();
      expect(find.byType(TextField), findsNothing);
      expect(state.recoverySnapshot.title, 'pending private draft');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
