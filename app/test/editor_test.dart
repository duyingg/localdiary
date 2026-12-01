import 'package:app/ui/entry_editor.dart';
import 'package:app/core/diary_entry.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/image_fixtures.dart';

void main() {
  testWidgets('text edits automatically save to the current level', (
    tester,
  ) async {
    final writes = <DiaryEntry>[];
    await tester.pumpWidget(
      MaterialApp(
        home: EntryEditor(
          initial: null,

          id: 'draft',
          onAutosave: (entry) async {
            writes.add(entry);
          },
        ),
      ),
    );

    await tester.enterText(find.byType(TextField).first, '自动保存的标题');
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pump();

    expect(writes, hasLength(1));
    expect(writes.single.title, '自动保存的标题');

    expect(find.text('已保存'), findsOneWidget);
  });

  testWidgets('memo checklist can be toggled and autosaved', (tester) async {
    final writes = <DiaryEntry>[];
    await tester.pumpWidget(
      MaterialApp(
        home: EntryEditor(
          initial: DiaryEntry(
            id: 'memo',

            type: '备忘录',
            title: '计划',
            body: '- [ ] 阅读',
            tags: '',
            date: '2026-10-03',
            pinned: false,
          ),

          id: 'memo',
          onAutosave: (entry) async {
            writes.add(entry);
          },
        ),
      ),
    );
    await tester.scrollUntilVisible(
      find.text('阅读'),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byType(Checkbox).first);
    await tester.pump(const Duration(milliseconds: 800));
    await tester.pump();
    expect(writes.last.body, contains('- [x] 阅读'));
  });

  testWidgets(
    'editor shows only the current space and back saves pending changes',
    (tester) async {
      final writes = <DiaryEntry>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => Navigator.push<void>(
                  context,
                  MaterialPageRoute(
                    builder: (_) => EntryEditor(
                      initial: DiaryEntry(
                        id: 'private',

                        type: '便签',
                        title: '秘密',
                        body: '原内容',
                        tags: '',
                        date: '2026-10-10',
                        pinned: false,
                      ),

                      spaceName: '私密档案',
                      id: 'private',
                      onAutosave: (entry) async => writes.add(entry),
                    ),
                  ),
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      expect(find.text('私密档案'), findsOneWidget);
      expect(find.text('访问等级'), findsNothing);
      expect(find.text('公开记录'), findsNothing);
      await tester.enterText(find.byType(TextField).first, '修改后标题');
      await tester.tap(find.byIcon(Icons.arrow_back_ios_new));
      await tester.pumpAndSettle();
      expect(writes, hasLength(1));

      expect(find.text('打开'), findsOneWidget);
    },
  );

  testWidgets('an image-only new record is saved on completion', (
    tester,
  ) async {
    final writes = <DiaryEntry>[];
    await tester.pumpWidget(
      MaterialApp(
        home: EntryEditor(
          initial: null,

          id: 'photo-only',
          onAutosave: (entry) async => writes.add(entry),
        ),
      ),
    );
    final editor = tester.state<EntryEditorState>(find.byType(EntryEditor));
    editor.editor.addImage(photoFixture(id: 'photo'));
    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(writes, hasLength(1));
    expect(writes.single.title, isEmpty);
    expect(writes.single.images.single.id, 'photo');
  });
}
