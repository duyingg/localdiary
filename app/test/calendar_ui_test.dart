import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:app/core/calendar_data.dart';
import 'package:app/platform/device_calendar.dart';
import 'package:app/core/holiday_ics.dart';
import 'package:app/ui/calendar_controller.dart';
import 'package:app/ui/entry_editor.dart';
import 'package:app/ui/home_page.dart';
import 'package:app/ui/pages/calendar_page.dart';
import 'package:app/ui/widgets/diary_components.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'home_user_flows_test.dart' as flow;
import 'support/commit_fixture.dart';
import 'support/transfer_fixture.dart';

class PendingCalendar extends DeviceCalendar {
  PendingCalendar() : super(supported: true);
  final reads = <(CalendarWindow, Completer<List<HolidayEvent>>)>[];
  @override
  Future<List<HolidayEvent>> holidays(CalendarWindow window, List<int> ids) {
    final done = Completer<List<HolidayEvent>>();
    reads.add((window, done));
    return done.future;
  }

  void finish() {
    for (final item in reads) {
      if (!item.$2.isCompleted) item.$2.complete([]);
    }
  }
}

StreamSelection selection() => StreamSelection(
  () => Stream.value(
    Uint8List.fromList(
      utf8.encode(
        'BEGIN:VCALENDAR\nBEGIN:VEVENT\n'
        'DTSTART;VALUE=DATE:20261112\nSUMMARY:新导入节日\n'
        'END:VEVENT\nEND:VCALENDAR',
      ),
    ),
  ),
);

Future<CommitFixture> show(
  WidgetTester tester,
  PendingCalendar device, {
  Future<PlatformFile?> Function()? pick,
}) async {
  tester.view.physicalSize = const Size(430, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final f = (await tester.runAsync(() async {
    final f = await CommitFixture.create();
    await f.vault.setHolidayCalendarIds([7]);
    await f.vault.importHolidays([
      ImportedHoliday(
        date: DateTime(2026, 11, 12),
        title: '私人节日',
        yearly: false,
      ),
    ]);
    return f;
  }))!;
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    device.finish();
    await tester.pump();
    await tester.runAsync(f.dispose);
  });
  await tester.pumpWidget(
    MaterialApp(
      home: HomePage(
        initialVault: f.vault,
        now: () => DateTime(2026, 11, 12),
        calendarDevice: device,
        pickHolidays: pick,
      ),
    ),
  );
  await flow.until(
    tester,
    () => find.byType(NavigationBar).evaluate().isNotEmpty,
  );
  await flow.tap(tester, find.text('日历').last);
  expect(device.reads, hasLength(1));
  return f;
}

CalendarPage page(WidgetTester tester) =>
    tester.widget<CalendarPage>(find.byType(CalendarPage));

Future<void> lock(WidgetTester tester, CommitFixture f) async {
  await flow.tap(tester, find.byType(SessionPill));
  await tester.tap(find.text('返回日常会话'));
  await flow.until(
    tester,
    () => f.vault.isFree && find.byType(NavigationBar).evaluate().isNotEmpty,
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'locking interrupts stalled ICS input without importing or waiting for native cancel',
    (tester) async {
      final device = PendingCalendar();
      final listened = Completer<void>(), release = Completer<void>();
      var cancelled = false;
      final stream = StreamController<Uint8List>(
        onListen: listened.complete,
        onCancel: () {
          cancelled = true;
          return release.future;
        },
      );
      addTearDown(() async {
        if (!release.isCompleted) release.complete();
        unawaited(stream.close());
        await tester.pump();
      });
      final f = await show(
        tester,
        device,
        pick: () async => StreamSelection(() => stream.stream),
      );
      device.reads.single.$2.complete([]);
      await tester.pumpAndSettle();
      final before = await tester.runAsync(f.store.file.readAsBytes);
      await flow.tap(tester, find.text('导入节日日历'));
      await flow.until(tester, () => listened.isCompleted);
      await lock(tester, f);
      await flow.until(tester, () => cancelled);
      expect(await tester.runAsync(f.store.file.readAsBytes), before);
      expect(find.textContaining('已导入'), findsNothing);
      expect(find.textContaining('导入失败'), findsNothing);
      release.complete();
      await flow.readWhilePumping(tester, stream.close);
    },
  );

  testWidgets(
    'device failure keeps imported holidays; retry only reads and does not write',
    (tester) async {
      final device = PendingCalendar();
      final f = await show(tester, device);
      final before = f.io.replacements;
      expect(
        page(tester).controller.holidays
            .on(DateTime(2026, 11, 12))
            .single
            .title,
        '私人节日',
      );
      device.reads.single.$2.completeError(StateError('device offline'));
      await tester.pumpAndSettle();
      expect(find.textContaining('本地导入的节日仍可查看'), findsOneWidget);
      await tester.ensureVisible(find.text('私人节日'));
      expect(find.text('私人节日'), findsOneWidget);
      await flow.tap(tester, find.text('重新读取节日'));
      expect(device.reads, hasLength(2));
      device.reads.last.$2.complete([
        HolidayEvent(DateTime(2026, 11, 12), '设备节日'),
      ]);
      await tester.pumpAndSettle();
      expect(page(tester).controller.error, isNull);
      expect(
        page(tester).controller.holidays
            .on(DateTime(2026, 11, 12))
            .map((e) => e.title),
        ['私人节日', '设备节日'],
      );
      expect(f.io.replacements, before);
    },
  );

  testWidgets(
    'import acknowledges one commit independently of device failure; duplicate import and retry do not write',
    (tester) async {
      final device = PendingCalendar();
      final f = await show(tester, device, pick: () async => selection());
      device.reads.single.$2.complete([]);
      await tester.pumpAndSettle();
      final before = f.io.replacements;
      await flow.tap(tester, find.text('导入节日日历'));
      await flow.until(
        tester,
        () => find.text('已导入 1 个日历事件').evaluate().isNotEmpty,
      );
      expect(f.io.replacements, before + 1);
      expect(device.reads, hasLength(2));
      device.reads.last.$2.completeError(
        StateError('read after commit failed'),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('导入失败'), findsNothing);
      expect(f.vault.holidayDefinitions.map((e) => e.title), ['私人节日', '新导入节日']);
      await flow.tap(tester, find.text('重新读取节日'));
      device.reads.last.$2.complete([]);
      await tester.pumpAndSettle();
      await flow.tap(tester, find.text('导入节日日历'));
      await flow.until(tester, () => !page(tester).controller.busyAction);
      expect(f.io.replacements, before + 1);
      expect(device.reads, hasLength(3));
      // Clear captures the original session and immediately removes local events.
      ScaffoldMessenger.of(tester.element(find.byType(CalendarPage)))
          .clearSnackBars();
      await flow.tap(tester, find.byTooltip('日历数据'));
      await flow.tap(tester, find.text('清除当前空间导入的节日'));
      await tester.tap(find.text('清除'));
      await flow.until(tester, () => !page(tester).controller.busyAction);
      expect(f.vault.holidayDefinitions, isEmpty);
      expect(f.io.replacements, before + 2);
      expect(
        page(tester).controller.holidays.on(DateTime(2026, 11, 12)),
        isEmpty,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      device.finish();
      await tester.pump();
    },
  );

  testWidgets(
    'locking drops pending months, private query errors and stale page actions',
    (tester) async {
      final device = PendingCalendar();
      var picks = 0;
      final f = await show(
        tester,
        device,
        pick: () async {
          picks++;
          return selection();
        },
      );
      final stale = page(tester);
      await flow.tap(tester, find.byTooltip('下个月'));
      await flow.tap(tester, find.byTooltip('下个月'));
      expect(device.reads, hasLength(1));
      await lock(tester, f);
      final before = await tester.runAsync(() => f.store.file.readAsBytes());
      stale.onImport();
      stale.onClear();
      stale.onChoose();
      device.reads.single.$2.completeError(StateError('PRIVATE SOURCE ERROR'));
      await tester.pumpAndSettle();
      expect(picks, 0);
      expect(device.reads, hasLength(1));
      await flow.tap(tester, find.text('日历').last);
      expect(find.text('2026年11月'), findsOneWidget);
      expect(
        page(tester).controller.holidays.on(DateTime(2026, 11, 12)),
        isEmpty,
      );
      expect(find.textContaining('PRIVATE SOURCE ERROR'), findsNothing);
      expect(find.text('私人节日'), findsNothing);
      expect(await tester.runAsync(() => f.store.file.readAsBytes()), before);
    },
  );

  for (final fails in [false, true]) {
    testWidgets(
      'late private picker ${fails ? 'failure' : 'selection'} after explicit lock cannot write or notify',
      (tester) async {
        final device = PendingCalendar();
        final picked = Completer<PlatformFile?>();
        var picks = 0;
        final f = await show(
          tester,
          device,
          pick: () {
            picks++;
            return picked.future;
          },
        );
        device.reads.single.$2.complete([]);
        await tester.pumpAndSettle();
        await flow.tap(tester, find.text('导入节日日历'));
        expect(page(tester).controller.busyAction, isTrue);
        expect(
          tester
              .widget<TextButton>(find.widgetWithText(TextButton, '导入节日日历'))
              .onPressed,
          isNull,
        );
        await lock(tester, f);
        final before = await tester.runAsync(() => f.store.file.readAsBytes());
        if (fails) {
          picked.completeError(StateError('PRIVATE PICKER ERROR'));
        } else {
          picked.complete(selection());
        }
        await tester.pumpAndSettle();
        expect(picks, 1);
        expect(find.textContaining('PRIVATE PICKER ERROR'), findsNothing);
        expect(find.textContaining('导入失败'), findsNothing);
        expect(find.textContaining('已导入'), findsNothing);
        expect(f.vault.holidayDefinitions, isEmpty);
        expect(await tester.runAsync(() => f.store.file.readAsBytes()), before);
      },
    );
  }

  testWidgets(
    'adjacent year day opens an editor with that date and its local annual holiday',
    (tester) async {
      final semantics = tester.ensureSemantics();
      try {
        final device = PendingCalendar();
        final f = await show(tester, device);
        device.reads.single.$2.complete([]);
        await tester.pumpAndSettle();
        await tester.runAsync(
          () => f.vault.importHolidays([
            ImportedHoliday(
              date: DateTime(2020, 1, 1),
              title: '新年',
              yearly: true,
            ),
          ]),
        );
        // Rebind by re-entering the authenticated view through normal navigation.
        await lock(tester, f);
        await flow.tap(tester, find.byType(SessionPill));
        await tester.enterText(find.byType(TextField), CommitFixture.password);
        await tester.pump();
        await tester.tap(find.text('进入'));
        await flow.until(
          tester,
          () =>
              !f.vault.isFree &&
              find.byType(NavigationBar).evaluate().isNotEmpty,
        );
        await tester.pumpAndSettle();
        await flow.tap(tester, find.text('日历').last);
        device.reads.last.$2.complete([]);
        await tester.pumpAndSettle();
        await flow.tap(tester, find.byTooltip('下个月'));
        expect(
          page(tester).controller.holidays
              .on(DateTime(2027, 1, 1))
              .single
              .title,
          '新年',
        );
        await flow.tap(
          tester,
          find.bySemanticsLabel(RegExp(r'^2027年1月1日，有节日')),
        );
        expect(find.text('2027年1月'), findsOneWidget);
        await flow.tap(tester, find.byTooltip('当天新建'));
        expect(
          tester.widget<EntryEditor>(find.byType(EntryEditor)).initialDate,
          DateTime(2027, 1, 1),
        );
        await tester.pumpWidget(const SizedBox.shrink());
        device.finish();
        await tester.pump();
      } finally {
        semantics.dispose();
      }
    },
  );

  testWidgets(
    'narrow scaled calendar keeps source controls disabled during an action',
    (tester) async {
      tester.view.physicalSize = const Size(320, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = CalendarController(now: () => DateTime(2026, 11, 12));
      addTearDown(controller.dispose);
      final done = Completer<void>();
      controller.runAction(() => done.future);
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(1.4)),
            child: Scaffold(
              body: CalendarPage(
                controller: controller,
                records: CalendarRecords([]),
                session: const Text('当前空间'),
                deviceSupported: true,
                onChoose: () {},
                onImport: () {},
                onClear: () {},
                onCreate: (_) {},
                onOpen: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, '设备日历'))
            .onPressed,
        isNull,
      );
      expect(
        tester
            .widget<PopupMenuButton<String>>(
              find.byType(PopupMenuButton<String>),
            )
            .enabled,
        isFalse,
      );
      done.complete();
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, '设备日历'))
            .onPressed,
        isNotNull,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
