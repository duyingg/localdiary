import 'package:app/ui/record_dialogs.dart';
import 'package:app/ui/widgets/record_dialog_forms.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<(BuildContext, RecordDialogs)> host(
  WidgetTester tester, {
  double scale = 1,
  double keyboard = 0,
  VoidCallback? onActivity,
}) async {
  late BuildContext context;
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(scale),
          viewInsets: EdgeInsets.only(bottom: keyboard),
        ),
        child: child!,
      ),
      home: Builder(
        builder: (value) {
          context = value;
          return const Scaffold(body: Text('root'));
        },
      ),
    ),
  );
  final dialogs = RecordDialogs(context: context, onActivity: onActivity);
  addTearDown(() async {
    dialogs.dispose();
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
  });
  return (context, dialogs);
}

VoidCallback button(WidgetTester tester, String text) => tester
    .widget<FilledButton>(find.widgetWithText(FilledButton, text))
    .onPressed!;

void main() {
  testWidgets(
    'checklist typing reports activity but retired calendar callbacks cannot change typed dates',
    (tester) async {
      var activity = 0;
      final (_, dialogs) = await host(tester, onActivity: () => activity++);
      final item = dialogs.checklistItem(null, isCurrent: () => true);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), 'typing');
      expect(activity, 1);
      dialogs.invalidate();
      await tester.pumpAndSettle();
      expect(await item, isNull);
      final date = dialogs.date(DateTime(2026, 11, 13), isCurrent: () => true);
      await tester.pumpAndSettle();
      final old = tester
          .widget<CalendarDatePicker>(find.byType(CalendarDatePicker))
          .onDateChanged;
      await tester.tap(find.byTooltip('输入日期'));
      await tester.pumpAndSettle();
      final form = tester.widget<RecordDateDialog>(
        find.byType(RecordDateDialog),
      );
      expect(form.initial, DateTime(2026, 11, 13));
      old(DateTime(2026, 11, 22));
      await tester.tap(find.byTooltip('使用日历选择'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<CalendarDatePicker>(find.byType(CalendarDatePicker))
            .initialDate,
        DateTime(2026, 11, 13),
      );
      await tester.tap(find.byTooltip('输入日期'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), '11/14/2026');
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(await date, DateTime(2026, 11, 14));
    },
  );
  testWidgets(
    'calendar selection and typed date validation return one bounded day',
    (tester) async {
      final (_, dialogs) = await host(tester);
      final first = dialogs.date(DateTime(2026, 11, 13), isCurrent: () => true);
      await tester.pumpAndSettle();
      await tester.tap(find.text('15').last);
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(await first, DateTime(2026, 11, 15));
      final typed = dialogs.date(DateTime(2026, 11, 13), isCurrent: () => true);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('输入日期'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), '13/50/2026');
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(find.byType(RecordDateDialog), findsOneWidget);
      await tester.enterText(find.byType(TextFormField), '11/16/2200');
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(find.byType(RecordDateDialog), findsOneWidget);
      await tester.enterText(find.byType(TextFormField), '11/16/2026');
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(await typed, DateTime(2026, 11, 16));
    },
  );

  testWidgets('calendar and input switching retains the accepted selection', (
    tester,
  ) async {
    final (_, dialogs) = await host(tester);
    final result = dialogs.date(DateTime(2026, 11, 13), isCurrent: () => true);
    await tester.pumpAndSettle();
    await tester.tap(find.text('18').last);
    await tester.tap(find.byTooltip('输入日期'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextFormField>(find.byType(TextFormField)).controller!.text,
      contains('18'),
    );
    await tester.enterText(find.byType(TextFormField), '11/19/2026');
    await tester.tap(find.byTooltip('使用日历选择'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(await result, DateTime(2026, 11, 19));
  });

  testWidgets(
    'duplicate openings are rejected and a completed button cannot finish a later dialog',
    (tester) async {
      final (_, dialogs) = await host(tester);
      final first = dialogs.checklistItem(null, isCurrent: () => true);
      await tester.pumpAndSettle();
      expect(await dialogs.date(DateTime.now(), isCurrent: () => true), isNull);
      await tester.enterText(find.byType(TextFormField), ' first ');
      final old = button(tester, '完成');
      old();
      old();
      await tester.pumpAndSettle();
      expect(await first, 'first');
      final second = dialogs.confirm(
        title: 'new confirm',
        isCurrent: () => true,
      );
      await tester.pumpAndSettle();
      old();
      await tester.pumpAndSettle();
      expect(find.text('new confirm'), findsOneWidget);
      button(tester, '删除')();
      await tester.pumpAndSettle();
      expect(await second, isTrue);
    },
  );

  testWidgets(
    'covered date confirmation cannot remove the newer route or accept input',
    (tester) async {
      final (context, dialogs) = await host(tester);
      final result = dialogs.date(
        DateTime(2026, 11, 13),
        isCurrent: () => true,
      );
      await tester.pumpAndSettle();
      final old = button(tester, 'OK');
      Navigator.of(context).push<void>(
        MaterialPageRoute(
          builder: (_) => const Scaffold(body: Text('new route')),
        ),
      );
      await tester.pumpAndSettle();
      old();
      await tester.pumpAndSettle();
      expect(await result, isNull);
      expect(find.text('new route'), findsOneWidget);
    },
  );

  testWidgets(
    'invalidation before building dismisses only its own dialog and permits retry',
    (tester) async {
      final (_, dialogs) = await host(tester);
      final result = dialogs.checklistItem('secret', isCurrent: () => true);
      dialogs.invalidate();
      await tester.pumpAndSettle();
      expect(await result, isNull);
      expect(find.byType(ChecklistItemDialog), findsNothing);
      final retry = dialogs.checklistItem(null, isCurrent: () => true);
      await tester.pumpAndSettle();
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(await retry, isNull);
    },
  );

  testWidgets(
    'owner invalidation and disposal make retained text submit callbacks inert',
    (tester) async {
      final (_, dialogs) = await host(tester);
      var current = true;
      final first = dialogs.checklistItem('secret', isCurrent: () => current);
      await tester.pumpAndSettle();
      final submit = tester
          .widget<TextField>(
            find.descendant(
              of: find.byType(ChecklistItemDialog),
              matching: find.byType(TextField),
            ),
          )
          .onSubmitted!;
      current = false;
      submit('late');
      await tester.pumpAndSettle();
      expect(await first, isNull);
      current = true;
      final next = dialogs.checklistItem('new', isCurrent: () => current);
      await tester.pumpAndSettle();
      dialogs.dispose();
      await tester.pumpAndSettle();
      submit('after disposal');
      expect(await next, isNull);
      expect(tester.takeException(), isNull);
      expect(await dialogs.date(DateTime.now(), isCurrent: () => true), isNull);
    },
  );

  for (final value in [DateTime(1800), DateTime(2200)]) {
    testWidgets(
      'out-of-range initial date ${value.year} opens safely without accepting on cancel',
      (tester) async {
        final (_, dialogs) = await host(tester);
        final result = dialogs.date(value, isCurrent: () => true);
        await tester.pumpAndSettle();
        final calendar = tester.widget<CalendarDatePicker>(
          find.byType(CalendarDatePicker),
        );
        expect(
          calendar.initialDate,
          value.year < 1900 ? DateTime(1900) : DateTime(2100),
        );
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(await result, isNull);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'narrow large-text date and checklist forms remain usable with keyboard insets',
    (tester) async {
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final (_, dialogs) = await host(tester, scale: 1.4, keyboard: 240);
      final date = dialogs.date(DateTime(2026, 11, 13), isCurrent: () => true);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip('输入日期'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), '11/14/2026');
      await tester.ensureVisible(find.text('OK'));
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(await date, DateTime(2026, 11, 14));
      final task = dialogs.checklistItem('长内容' * 200, isCurrent: () => true);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), '修改后');
      await tester.tap(find.widgetWithText(FilledButton, '完成'));
      await tester.pumpAndSettle();
      expect(await task, '修改后');
      expect(tester.takeException(), isNull);
    },
  );
}
