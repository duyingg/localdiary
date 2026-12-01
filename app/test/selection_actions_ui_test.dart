import 'dart:async';

import 'package:app/core/calendar_data.dart';
import 'package:app/core/holiday_ics.dart';
import 'package:app/platform/device_calendar.dart';
import 'package:app/ui/entry_editor.dart';
import 'package:app/ui/home_page.dart';
import 'package:app/ui/pages/calendar_page.dart';
import 'package:app/ui/unlock_page.dart';
import 'package:app/ui/widgets/diary_components.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'home_user_flows_test.dart' as flow;
import 'support/commit_fixture.dart';

class SourceCalendar extends DeviceCalendar {
  SourceCalendar() : super(supported: true);
  final requests = <Completer<List<DeviceCalendarSource>>>[];
  @override
  Future<List<DeviceCalendarSource>> sources() {
    final result = Completer<List<DeviceCalendarSource>>();
    requests.add(result);
    return result.future;
  }

  @override
  Future<List<HolidayEvent>> holidays(
    CalendarWindow window,
    List<int> ids,
  ) async => [];
  void finish() {
    for (final request in requests) {
      if (!request.isCompleted) request.complete([]);
    }
  }
}

Future<CommitFixture> show(
  WidgetTester tester, {
  SourceCalendar? device,
}) async {
  tester.view.physicalSize = const Size(430, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final f = (await tester.runAsync(() async {
    final f = await CommitFixture.create();
    await f.vault.importHolidays([
      ImportedHoliday(
        date: DateTime(2026, 11, 13),
        title: '私人节日',
        yearly: true,
      ),
    ]);
    await f.vault.setHolidayCalendarIds([7]);
    return f;
  }))!;
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    device?.finish();
    await tester.pump();
    await tester.runAsync(f.dispose);
  });
  await tester.pumpWidget(
    MaterialApp(
      home: HomePage(
        initialVault: f.vault,
        now: () => DateTime(2026, 11, 13),
        calendarDevice: device,
      ),
    ),
  );
  await flow.until(
    tester,
    () => find.byType(NavigationBar).evaluate().isNotEmpty,
  );
  return f;
}

Future<void> cover(WidgetTester tester) async {
  Navigator.of(tester.element(find.byType(HomePage))).push<void>(
    MaterialPageRoute(builder: (_) => const Scaffold(body: Text('later page'))),
  );
  await tester.pumpAndSettle();
}

CalendarPage calendar(WidgetTester tester) =>
    tester.widget<CalendarPage>(find.byType(CalendarPage));

void main() {
  for (final option in ['返回日常会话', '使用其他密码']) {
    testWidgets(
      'covered session action $option cannot lock or open another login',
      (tester) async {
        final f = await show(tester);
        final original = f.vault.session, opens = f.store.opens;
        await flow.tap(tester, find.byType(SessionPill));
        final old = tester
            .widget<ListTile>(find.widgetWithText(ListTile, option))
            .onTap!;
        await cover(tester);
        old();
        await tester.pumpAndSettle();
        expect(identical(f.vault.session, original), isTrue);
        expect(f.store.opens, opens);
        expect(find.text('later page'), findsOneWidget);
        expect(find.byType(UnlockPage, skipOffstage: false), findsNothing);
      },
    );
  }

  testWidgets(
    'covered appearance selection cannot commit or pop a later page',
    (tester) async {
      final f = await show(tester);
      final before = (await tester.runAsync(f.store.file.readAsBytes))!;
      await flow.tap(tester, find.text('设置').last);
      await flow.tap(tester, find.text('外观与皮肤'));
      final old = tester
          .widget<ListTile>(find.widgetWithText(ListTile, '深色'))
          .onTap!;
      await cover(tester);
      old();
      await tester.pumpAndSettle();
      expect(f.vault.darkAppearance, isFalse);
      expect(await tester.runAsync(f.store.file.readAsBytes), before);
      expect(find.text('later page'), findsOneWidget);
    },
  );

  testWidgets(
    'covered holiday clear confirmation cannot erase the original calendar',
    (tester) async {
      final f = await show(tester);
      await flow.tap(tester, find.text('日历').last);
      final before = f.io.replacements;
      calendar(tester).onClear();
      await tester.pumpAndSettle();
      final old = tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '清除'))
          .onPressed!;
      await cover(tester);
      old();
      await tester.pumpAndSettle();
      expect(f.io.replacements, before);
      expect(
        (await tester.runAsync(f.vault.importedHolidays))!.single.title,
        '私人节日',
      );
      expect(find.text('later page'), findsOneWidget);
    },
  );

  testWidgets(
    'covered record-kind callback cannot create an editor behind a later route',
    (tester) async {
      final f = await show(tester);
      final before = f.io.replacements;
      await flow.tap(tester, find.byType(FloatingActionButton));
      final old = tester
          .widget<ListTile>(find.widgetWithText(ListTile, '便签'))
          .onTap!;
      await cover(tester);
      old();
      await tester.pumpAndSettle();
      expect(find.text('later page'), findsOneWidget);
      expect(find.byType(EntryEditor, skipOffstage: false), findsNothing);
      expect(f.io.replacements, before);
    },
  );

  testWidgets(
    'switch-password selection locks once then opens one login; old session buttons expire',
    (tester) async {
      final f = await show(tester);
      final oldPill = tester
          .widget<SessionPill>(find.byType(SessionPill))
          .onPressed;
      final opens = f.store.opens;
      await flow.tap(tester, find.byType(SessionPill));
      final oldChoice = tester
          .widget<ListTile>(find.widgetWithText(ListTile, '使用其他密码'))
          .onTap!;
      oldChoice();
      oldChoice();
      await flow.until(
        tester,
        () => find.byType(UnlockPage).evaluate().isNotEmpty,
      );
      expect(f.vault.isFree, isTrue);
      expect(f.store.opens, opens + 1);
      oldChoice();
      oldPill();
      await tester.pumpAndSettle();
      expect(find.byType(UnlockPage), findsOneWidget);
      expect(f.store.opens, opens + 1);
    },
  );

  testWidgets(
    'locking ends a pending source enumeration and ignores its later error',
    (tester) async {
      final device = SourceCalendar();
      final f = await show(tester, device: device);
      await flow.tap(tester, find.text('日历').last);
      final oldPage = calendar(tester);
      oldPage.onChoose();
      oldPage.onChoose();
      await tester.pump();
      expect(device.requests, hasLength(1));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await flow.until(
        tester,
        () =>
            f.vault.isFree && find.byType(NavigationBar).evaluate().isNotEmpty,
      );
      final before = f.io.replacements;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      device.requests.single.completeError(StateError('old-source-error'));
      oldPage.onChoose();
      await tester.pumpAndSettle();
      expect(device.requests, hasLength(1));
      expect(find.text('选择节日日历'), findsNothing);
      expect(find.textContaining('old-source-error'), findsNothing);
      expect(f.io.replacements, before);
      expect(f.vault.holidayCalendarIds, isEmpty);
    },
  );

  testWidgets(
    'source enumeration timeout permits retry without a late old response changing the accepted selection',
    (tester) async {
      final device = SourceCalendar();
      final f = await show(tester, device: device);
      await flow.tap(tester, find.text('日历').last);
      final before = f.io.replacements;
      calendar(tester).onChoose();
      await tester.pump();
      expect(calendar(tester).controller.busyAction, isTrue);
      await tester.pump(const Duration(seconds: 21));
      await tester.pump();
      expect(calendar(tester).controller.busyAction, isFalse);
      expect(find.textContaining('读取设备日历来源超时'), findsOneWidget);
      expect(f.io.replacements, before);
      calendar(tester).onChoose();
      await tester.pump();
      expect(device.requests, hasLength(2));
      device.requests.last.complete([
        const DeviceCalendarSource(7, 'existing'),
        const DeviceCalendarSource(8, 'new calendar'),
      ]);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(CheckboxListTile, 'new calendar'));
      await tester.pump();
      await tester.tap(find.text('完成'));
      await flow.until(
        tester,
        () =>
            f.vault.holidayCalendarIds.contains(8) &&
            !calendar(tester).controller.busyAction,
      );
      expect(f.vault.holidayCalendarIds, [7, 8]);
      expect(f.io.replacements, before + 1);
      device.requests.first.complete([
        const DeviceCalendarSource(9, 'late old source'),
      ]);
      await tester.pumpAndSettle();
      expect(find.text('选择节日日历'), findsNothing);
      expect(f.vault.holidayCalendarIds, [7, 8]);
      expect(f.io.replacements, before + 1);
    },
  );

  for (final failed in [false, true]) {
    testWidgets(
      'covered source enumeration ${failed ? 'error' : 'empty response'} cannot notify or open a sheet',
      (tester) async {
        final device = SourceCalendar();
        final f = await show(tester, device: device);
        await flow.tap(tester, find.text('日历').last);
        calendar(tester).onChoose();
        await tester.pump();
        await cover(tester);
        final before = f.io.replacements;
        if (failed) {
          device.requests.single.completeError(
            StateError('covered-source-error'),
          );
        } else {
          device.requests.single.complete([]);
        }
        await tester.pumpAndSettle();
        expect(find.text('later page'), findsOneWidget);
        expect(find.byType(SnackBar, skipOffstage: false), findsNothing);
        expect(f.io.replacements, before);
      },
    );
  }
}
