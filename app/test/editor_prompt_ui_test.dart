import 'dart:async';

import 'package:app/core/diary_entry.dart';
import 'package:app/ui/entry_editor.dart';
import 'package:app/ui/widgets/record_dialog_forms.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

DiaryEntry memo() => DiaryEntry(
  id: 'memo',
  type: '备忘录',
  title: '计划',
  body: '- [ ] 原清单',
  tags: '',
  date: '2026-11-13T12:34:00',
  pinned: false,
);

Future<EntryEditorState> host(
  WidgetTester tester,
  List<DiaryEntry> writes,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: EntryEditor(
        id: 'memo',
        initial: memo(),
        onAutosave: (entry) async => writes.add(entry),
      ),
    ),
  );
  await tester.ensureVisible(find.text('原清单'));
  await tester.tap(find.text('原清单'));
  await tester.pumpAndSettle();
  return tester.state<EntryEditorState>(find.byType(EntryEditor));
}

void main() {
  testWidgets(
    'accepted checklist edit saves once and date selection preserves time',
    (tester) async {
      final writes = <DiaryEntry>[];
      final editor = await host(tester, writes);
      await tester.enterText(find.byType(TextFormField), ' 修改内容 ');
      await tester.tap(find.widgetWithText(FilledButton, '完成').last);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 1));
      expect(writes.single.body, '- [ ] 修改内容');
      await tester.ensureVisible(find.text('日期'));
      await tester.tap(find.text('日期'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('15').last);
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 1));
      expect(editor.editor.date, DateTime(2026, 11, 15, 12, 34));
      expect(writes.last.date, '2026-11-15T12:34:00.000');
      expect(writes.length, 2);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'disposing the editor dismisses its checklist and ignores retained submit',
    (tester) async {
      final writes = <DiaryEntry>[];
      await host(tester, writes);
      final submit = tester
          .widget<TextField>(
            find.descendant(
              of: find.byType(ChecklistItemDialog),
              matching: find.byType(TextField),
            ),
          )
          .onSubmitted!;
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      submit('disposed');
      await tester.pumpAndSettle();
      expect(writes, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'force close dismisses date input while a save finishes without popping a newer route',
    (tester) async {
      final gate = Completer<void>();
      final writes = <DiaryEntry>[];
      final key = GlobalKey<EntryEditorState>();
      late BuildContext root;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              root = context;
              return const Scaffold(body: Text('root'));
            },
          ),
        ),
      );
      Navigator.of(root).push<void>(
        MaterialPageRoute(
          builder: (_) => EntryEditor(
            key: key,
            id: 'memo',
            initial: memo(),
            onAutosave: (entry) async {
              writes.add(entry);
              await gate.future;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      final editor = key.currentState!;
      editor.editor.title.text = '保存中的标题';
      await tester.tap(find.text('日期'));
      await tester.pumpAndSettle();
      final old = tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'OK'))
          .onPressed!;
      final closing = editor.flushAndClose(force: true);
      await tester.pumpAndSettle();
      expect(find.byType(RecordDateDialog), findsNothing);
      old();
      Navigator.of(root).push<void>(
        MaterialPageRoute(
          builder: (_) => const Scaffold(body: Text('new route')),
        ),
      );
      await tester.pumpAndSettle();
      gate.complete();
      await tester.pumpAndSettle();
      await closing;
      expect(find.text('new route'), findsOneWidget);
      expect(key.currentState, isNull);
      expect(writes, hasLength(1));
      expect(writes.single.title, '保存中的标题');
      expect(writes.single.date, '2026-11-13T12:34:00.000');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'retained checklist row callbacks cannot edit toggle or delete replacement text',
    (tester) async {
      final writes = <DiaryEntry>[];
      final editor = await host(tester, writes);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      final row = tester.widget<ListTile>(find.widgetWithText(ListTile, '原清单'));
      final toggle = tester
          .widget<Checkbox>(find.byType(Checkbox).first)
          .onChanged!;
      final remove = tester
          .widget<IconButton>(
            find.byWidgetPredicate(
              (widget) => widget is IconButton && widget.tooltip == '删除清单项',
            ),
          )
          .onPressed!;
      editor.editor.body.text = '- [ ] 替换清单';
      row.onTap!();
      toggle(true);
      remove();
      await tester.pumpAndSettle();
      expect(editor.editor.body.text, '- [ ] 替换清单');
      expect(find.byType(ChecklistItemDialog), findsNothing);
      await tester.pump(const Duration(seconds: 1));
      expect(writes.single.body, '- [ ] 替换清单');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'covered checklist confirmation cannot pop a newer route or change the draft',
    (tester) async {
      final writes = <DiaryEntry>[];
      final editor = await host(tester, writes);
      await tester.enterText(find.byType(TextFormField), '迟到修改');
      final confirm = tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '完成').last)
          .onPressed!;
      Navigator.of(editor.context).push<void>(
        MaterialPageRoute(builder: (_) => const Scaffold(body: Text('后来页面'))),
      );
      await tester.pumpAndSettle();
      confirm();
      await tester.pumpAndSettle();
      expect(find.text('后来页面'), findsOneWidget);
      expect(editor.editor.body.text, '- [ ] 原清单');
      expect(writes, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'checklist confirmation never overwrites a body changed while it was open',
    (tester) async {
      final writes = <DiaryEntry>[];
      final editor = await host(tester, writes);
      await tester.enterText(find.byType(TextFormField), '迟到修改');
      editor.editor.body.text = '- [ ] 新清单\n说明';
      await tester.tap(find.widgetWithText(FilledButton, '完成').last);
      await tester.pumpAndSettle();
      expect(editor.editor.body.text, '- [ ] 新清单\n说明');
      await tester.pump(const Duration(seconds: 1));
      expect(writes.last.body, '- [ ] 新清单\n说明');
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
