import 'package:app/core/diary_entry.dart';
import 'package:app/core/entry_catalog.dart';
import 'package:app/core/series_document.dart';
import 'package:app/ui/browse_state.dart';
import 'package:app/ui/home_page.dart';
import 'package:app/ui/pages/records_page.dart';
import 'package:app/ui/pages/todos_page.dart';
import 'package:app/ui/pages/series_page.dart';
import 'package:app/ui/widgets/record_detail.dart';
import 'package:flutter/material.dart';
import 'package:app/ui/widgets/record_dialog_forms.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/commit_fixture.dart';
import 'home_user_flows_test.dart' as flow;

DiaryEntry sample(
  String id, {
  String type = '便签',
  String body = '',
  String date = '2026-11-12',
  bool done = false,
}) => DiaryEntry(
  id: id,
  type: type,
  title: id,
  body: body,
  tags: '',
  date: date,
  pinned: false,
  completed: done,
);
Widget frame(Widget child) => MaterialApp(home: Scaffold(body: child));
RecordsPage records(
  RecordsBrowser browser, {
  EntryCatalog? catalog,
  bool editable = true,
  Widget Function(DiaryEntry?)? detail,
  ValueChanged<DiaryEntry>? onDelete,
}) => RecordsPage(
  catalog: catalog ?? EntryCatalog([sample('Alpha'), sample('Beta')]),
  browser: browser,
  session: const Text('日常会话'),
  onActivity: () {},
  onOpen: (_) async {},
  onCreate: (_, _) {},
  onShare: (_) {},
  onDelete: onDelete ?? (_) {},
  canManage: (_) => editable,
  detailBuilder: detail ?? (_) => const SizedBox.shrink(),
);

void main() {
  testWidgets(
    'record search stays visible and effective after leaving and returning',
    (tester) async {
      final browser = RecordsBrowser();
      addTearDown(browser.dispose);
      await tester.pumpWidget(frame(records(browser)));
      await tester.tap(find.byTooltip('搜索记录'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'Alpha');
      await tester.pumpAndSettle();
      expect(find.text('Beta'), findsNothing);
      await tester.pumpWidget(frame(const Text('另一页')));
      await tester.pumpWidget(frame(records(browser)));
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'Alpha',
      );
      expect(find.text('Beta'), findsNothing);
      await tester.tap(find.byTooltip('搜索记录'));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      expect(find.text('Beta'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'session reset clears every record control including the pending date result',
    (tester) async {
      final browser = RecordsBrowser();
      addTearDown(browser.dispose);
      browser.toggleSearch();
      browser.search.text = 'private';
      browser.selectKind(RecordKind.diary);
      browser.selectTag('private tag');
      browser.selectRecord('private id');
      browser.toggleOrder();
      browser.selectDay(DateTime(2026, 11, 12));
      await tester.pumpWidget(frame(records(browser)));
      await tester.tap(find.byTooltip('按日期筛选'));
      await tester.pumpAndSettle();
      browser.reset();
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(browser.day, isNull);
      expect(browser.tag, isNull);
      expect(browser.selectedId, isNull);
      expect(browser.kind, RecordKind.all);
      expect(browser.order, RecordOrder.pinned);
      expect(find.byType(TextField), findsNothing);
      expect(find.text('Alpha'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'wide detail follows filtering and never retains a now-hidden row',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final browser = RecordsBrowser();
      addTearDown(browser.dispose);
      browser.selectRecord('Beta');
      await tester.pumpWidget(
        frame(records(browser, detail: (e) => Text('detail:${e?.id}'))),
      );
      expect(find.text('detail:Beta'), findsOneWidget);
      await tester.tap(find.byTooltip('搜索记录'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'Alpha');
      await tester.pumpAndSettle();
      expect(find.text('detail:Alpha'), findsOneWidget);
      expect(find.text('detail:Beta'), findsNothing);
      await tester.enterText(find.byType(TextField), 'missing');
      await tester.pumpAndSettle();
      expect(find.text('detail:null'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'readonly record detail shows source verification and disables checklist changes',
    (tester) async {
      var changes = 0, verifications = 0;
      await tester.pumpWidget(
        frame(
          RecordDetail(
            entry: sample('shared', type: '备忘录', body: '- [ ] shared task'),
            access: const RecordAccess(
              canManage: false,
              verified: false,
              authorCode: 'code',
              spaceName: '共享空间',
            ),
            onSetTask: (_, _) => changes++,
            onVerify: () => verifications++,
          ),
        ),
      );
      expect(
        tester
            .widget<CheckboxListTile>(find.byType(CheckboxListTile))
            .onChanged,
        isNull,
      );
      await tester.tap(find.text('核对'));
      await tester.pump();
      expect(verifications, 1);
      expect(changes, 0);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'todo search, today including overdue, and readonly checkbox work without HomePage',
    (tester) async {
      final browser = TodosBrowser();
      addTearDown(browser.dispose);
      final catalog = EntryCatalog([
        sample('old', type: '备忘录', date: '2026-11-11'),
        sample('today', type: '备忘录'),
        sample('later', type: '备忘录', date: '2026-11-13'),
      ]);
      Widget page() => frame(
        TodosPage(
          catalog: catalog,
          browser: browser,
          session: const Text('会话'),
          onActivity: () {},
          onOpen: (_) {},
          onCreate: () {},
          onSetTask: (_, _) {},
          canManage: (id) => id != 'today',
          now: () => DateTime(2026, 11, 12),
        ),
      );
      await tester.pumpWidget(page());
      await tester.tap(find.text('今天').first);
      await tester.pumpAndSettle();
      expect(find.text('old'), findsOneWidget);
      expect(find.text('later'), findsNothing);
      final checks = tester
          .widgetList<Checkbox>(find.byType(Checkbox))
          .toList();
      expect(checks[0].onChanged, isNotNull);
      expect(checks[1].onChanged, isNull);
      await tester.tap(find.byTooltip('搜索待办'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), ' OLD ');
      await tester.pumpAndSettle();
      expect(find.text('today'), findsNothing);
      await tester.pumpWidget(frame(const SizedBox.shrink()));
      await tester.pumpWidget(page());
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        ' OLD ',
      );
      expect(find.text('old'), findsOneWidget);
      browser.reset();
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsNothing);
      expect(find.text('later'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'series completion filter preserves its selection across page mounts',
    (tester) async {
      final browser = ValueNotifier(SeriesFilter.all);
      addTearDown(browser.dispose);
      final catalog = EntryCatalog([
        for (final done in [false, true])
          sample(
            done ? 'finished story' : 'ongoing story',
            type: '连载',
            body: SeriesDocument(
              synopsis: '',
              chapters: [],
              startedAt: '2026-11-12',
              finished: done,
            ).encode(),
          ),
      ]);
      Widget page() => frame(
        SeriesPage(
          catalog: catalog,
          browser: browser,
          session: const Text('会话'),
          onCreate: () {},
          onOpen: (_) {},
        ),
      );
      await tester.pumpWidget(page());
      await tester.tap(find.widgetWithText(ChoiceChip, '更新中'));
      await tester.pumpAndSettle();
      expect(find.text('ongoing story'), findsOneWidget);
      expect(find.text('finished story'), findsNothing);
      await tester.pumpWidget(frame(const SizedBox.shrink()));
      await tester.pumpWidget(page());
      expect(find.text('finished story'), findsNothing);
      await tester.tap(find.widgetWithText(ChoiceChip, '已完结'));
      await tester.pumpAndSettle();
      expect(find.text('finished story'), findsOneWidget);
      expect(find.text('ongoing story'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets(
    'private session lock clears browser state and rejects retained page callbacks',
    (tester) async {
      final f = (await tester.runAsync(CommitFixture.create))!;
      await tester.pumpWidget(
        MaterialApp(home: HomePage(initialVault: f.vault)),
      );
      await flow.until(
        tester,
        () => find.byType(RecordsPage).evaluate().isNotEmpty,
      );
      final previous = tester.widget<RecordsPage>(find.byType(RecordsPage));
      final privateEntry = previous.catalog.records.single;
      await tester.tap(find.byTooltip('搜索记录'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'private search');
      await tester.pump();
      await tester.tap(find.byTooltip('按日期筛选'));
      await tester.pumpAndSettle();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await flow.until(
        tester,
        () => f.vault.isFree && find.byType(RecordsPage).evaluate().isNotEmpty,
      );
      expect(find.byType(RecordDateDialog), findsNothing);
      expect(find.byType(TextField), findsNothing);
      expect(previous.browser.search.text, isEmpty);
      final bytes = await tester.runAsync(() => f.store.file.readAsBytes());
      previous.onDelete(privateEntry);
      await previous.onOpen(privateEntry);
      await tester.pumpAndSettle();
      expect(await tester.runAsync(() => f.store.file.readAsBytes()), bytes);
      expect(find.text('删除记录？'), findsNothing);
      expect(find.text('原始标题'), findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.runAsync(f.dispose);
    },
  );
}
