import 'package:app/core/entry_catalog.dart';
import 'package:app/platform/device_calendar.dart';
import 'package:app/ui/credential_prompts.dart';
import 'package:app/ui/selection_prompts.dart';
import 'package:app/ui/widgets/owned_modal.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<(BuildContext, SelectionPrompts)> host(
  WidgetTester tester, {
  VoidCallback? activity,
  double scale = 1,
  double keyboard = 0,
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
  final prompts = SelectionPrompts(
    context: context,
    onActivity: activity ?? () {},
  );
  addTearDown(() async {
    prompts.dispose();
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
  });
  return (context, prompts);
}

Future<void> cover(WidgetTester tester, BuildContext context) async {
  Navigator.of(context).push<void>(
    MaterialPageRoute(builder: (_) => const Scaffold(body: Text('new route'))),
  );
  await tester.pumpAndSettle();
}

VoidCallback choice(WidgetTester tester, String text) =>
    tester.widget<ListTile>(find.widgetWithText(ListTile, text)).onTap!;

void main() {
  testWidgets(
    'idle route cancellation requests its own frame without user input',
    (tester) async {
      final (context, _) = await host(tester);
      final sheet = OwnedModal<void>();
      final result = sheet.show(context, (_, _) => const Text('idle sheet'));
      await tester.pumpAndSettle();
      expect(tester.binding.hasScheduledFrame, isFalse);
      sheet.dismiss();
      expect(tester.binding.hasScheduledFrame, isTrue);
      await tester.pumpAndSettle();
      await result;
      expect(find.text('idle sheet'), findsNothing);
      expect(find.text('root'), findsOneWidget);
    },
  );

  testWidgets(
    'selection results keep typed session, record, appearance and idle values',
    (tester) async {
      final (_, prompts) = await host(tester);
      final record = prompts.recordKind(isCurrent: () => true);
      await tester.pumpAndSettle();
      choice(tester, '待办清单')();
      await tester.pumpAndSettle();
      expect(await record, RecordKind.memo);
      final appearance = prompts.appearance(true, isCurrent: () => true);
      await tester.pumpAndSettle();
      choice(tester, '浅色')();
      await tester.pumpAndSettle();
      expect(await appearance, isFalse);
      final idle = prompts.idle('space', 5, isCurrent: () => true);
      await tester.pumpAndSettle();
      choice(tester, '15 分钟')();
      await tester.pumpAndSettle();
      expect(await idle, 15);
      final session = prompts.session(isCurrent: () => true);
      await tester.pumpAndSettle();
      choice(tester, '使用其他密码')();
      await tester.pumpAndSettle();
      expect(await session, SessionChoice.anotherPassword);
    },
  );

  testWidgets(
    'duplicate openings and completed buttons cannot affect the next selection',
    (tester) async {
      final (_, prompts) = await host(tester);
      final first = prompts.appearance(false, isCurrent: () => true);
      expect(await prompts.session(isCurrent: () => true), isNull);
      await tester.pumpAndSettle();
      final old = choice(tester, '深色');
      old();
      old();
      await tester.pumpAndSettle();
      expect(await first, isTrue);
      final next = prompts.session(isCurrent: () => true);
      await tester.pumpAndSettle();
      old();
      await tester.pumpAndSettle();
      expect(find.text('当前会话'), findsOneWidget);
      choice(tester, '返回日常会话')();
      await tester.pumpAndSettle();
      expect(await next, SessionChoice.public);
    },
  );

  testWidgets(
    'covered choice dismisses only its own route and returns no accepted value',
    (tester) async {
      final (context, prompts) = await host(tester);
      final result = prompts.appearance(false, isCurrent: () => true);
      await tester.pumpAndSettle();
      final old = choice(tester, '深色');
      await cover(tester, context);
      old();
      await tester.pumpAndSettle();
      expect(await result, isNull);
      expect(find.text('new route'), findsOneWidget);
      Navigator.of(context).pop();
      await tester.pumpAndSettle();
      expect(find.text('root'), findsOneWidget);
      expect(find.text('外观与皮肤'), findsNothing);
    },
  );

  testWidgets(
    'expired predicate rejects an old callback without recording activity',
    (tester) async {
      var current = true, activities = 0;
      final (_, prompts) = await host(tester, activity: () => activities++);
      final result = prompts.session(isCurrent: () => current);
      await tester.pumpAndSettle();
      final old = choice(tester, '返回日常会话');
      current = false;
      old();
      await tester.pumpAndSettle();
      expect(await result, isNull);
      expect(activities, 0);
      expect(await prompts.recordKind(isCurrent: () => current), isNull);
    },
  );

  testWidgets(
    'invalidation before first build never shows the code and permits a later selection',
    (tester) async {
      final (_, prompts) = await host(tester);
      final code = prompts.code(
        'private-source-code',
        author: true,
        isCurrent: () => true,
      );
      prompts.invalidate();
      await tester.pumpAndSettle();
      await code;
      expect(find.text('private-source-code'), findsNothing);
      final next = prompts.appearance(false, isCurrent: () => true);
      await tester.pumpAndSettle();
      choice(tester, '深色')();
      await tester.pumpAndSettle();
      expect(await next, isTrue);
    },
  );

  testWidgets(
    'disposing the owner closes its pending sheet and forbids later openings',
    (tester) async {
      final (_, prompts) = await host(tester);
      final result = prompts.name('original', isCurrent: () => true);
      await tester.pumpAndSettle();
      prompts.dispose();
      await tester.pumpAndSettle();
      expect(await result, isNull);
      expect(find.byType(TextField), findsNothing);
      expect(await prompts.session(isCurrent: () => true), isNull);
    },
  );

  testWidgets(
    'name validation stays inline, accepts once and tolerates retained disposed callbacks',
    (tester) async {
      final (_, prompts) = await host(tester);
      final result = prompts.name('original', isCurrent: () => true);
      await tester.pumpAndSettle();
      final field = tester.widget<TextField>(find.byType(TextField));
      final submit = tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '保存'))
          .onPressed!;
      await tester.enterText(find.byType(TextField), '   ');
      submit();
      await tester.pumpAndSettle();
      expect(find.text('名称需为 1～24 个字符'), findsOneWidget);
      await tester.enterText(find.byType(TextField), ' corrected ');
      submit();
      submit();
      await tester.pumpAndSettle();
      expect(await result, 'corrected');
      field.onChanged!('late');
      field.onSubmitted!('late');
      submit();
      await tester.pump();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'calendar input is frozen and returned selections cannot be changed by old callbacks',
    (tester) async {
      final (_, prompts) = await host(tester);
      final sources = [
        const DeviceCalendarSource(1, 'first'),
        const DeviceCalendarSource(2, 'second'),
      ];
      final selected = {1, 99};
      final result = prompts.calendars(
        sources,
        selected,
        isCurrent: () => true,
      );
      sources.clear();
      selected
        ..clear()
        ..add(2);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<CheckboxListTile>(
              find.widgetWithText(CheckboxListTile, 'first'),
            )
            .value,
        isTrue,
      );
      final old = tester
          .widget<CheckboxListTile>(
            find.widgetWithText(CheckboxListTile, 'second'),
          )
          .onChanged!;
      old(true);
      await tester.pump();
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      final accepted = (await result)!;
      expect(accepted, {1, 2});
      expect(() => accepted.add(3), throwsUnsupportedError);
      old(false);
      await tester.pump();
      expect(accepted, {1, 2});
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'covered calendar callbacks neither change selection nor accept a result',
    (tester) async {
      var activities = 0;
      final (context, prompts) = await host(
        tester,
        activity: () => activities++,
      );
      final result = prompts.calendars(
        [const DeviceCalendarSource(1, 'calendar')],
        {},
        isCurrent: () => true,
      );
      await tester.pumpAndSettle();
      final oldChange = tester
          .widget<CheckboxListTile>(find.byType(CheckboxListTile))
          .onChanged!;
      final oldDone = tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '完成'))
          .onPressed!;
      await cover(tester, context);
      oldChange(true);
      oldDone();
      await tester.pumpAndSettle();
      expect(await result, isNull);
      expect(activities, 0);
      expect(find.text('new route'), findsOneWidget);
    },
  );

  testWidgets(
    'small large-text choices and long calendar names keep actions reachable with a keyboard',
    (tester) async {
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final (_, prompts) = await host(tester, scale: 1.4, keyboard: 160);
      final idle = prompts.idle('很长的空间名称' * 3, 1, isCurrent: () => true);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('30 分钟'));
      await tester.tap(find.text('30 分钟'));
      await tester.pumpAndSettle();
      expect(await idle, 30);
      final calendars = prompts.calendars(
        List.generate(
          1024,
          (i) => DeviceCalendarSource(i, i == 0 ? '长' * 1000 : 'calendar $i'),
        ),
        {1023},
        isCurrent: () => true,
      );
      await tester.pumpAndSettle();
      expect(find.byType(CheckboxListTile).evaluate().length, lessThan(30));
      await tester.ensureVisible(find.text('完成'));
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();
      expect(await calendars, {1023});
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'the shared owned route also rejects covered credential confirmations',
    (tester) async {
      final (context, _) = await host(tester);
      final prompts = CredentialPrompts(
        context: context,
        isCurrent: () => true,
        onActivity: () {},
      );
      final result = prompts.confirm('original confirmation', 'body', 'accept');
      await tester.pumpAndSettle();
      final old = tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'accept'))
          .onPressed!;
      await cover(tester, context);
      old();
      await tester.pumpAndSettle();
      expect(await result, isFalse);
      expect(find.text('new route'), findsOneWidget);
    },
  );

  testWidgets(
    'an owned sheet cannot accept a value before its route is built',
    (tester) async {
      final (context, _) = await host(tester);
      final sheet = OwnedModal<String>();
      final result = sheet.show(
        context,
        (_, _) => const Text('must not be shown'),
      );
      sheet.close('unconfirmed');
      await tester.pumpAndSettle();
      expect(await result, isNull);
      expect(find.text('must not be shown'), findsNothing);
      expect(find.text('root'), findsOneWidget);
    },
  );
}
