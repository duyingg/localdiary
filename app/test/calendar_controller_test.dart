import 'dart:async';

import 'package:app/core/calendar_data.dart';
import 'package:app/core/holiday_ics.dart';
import 'package:app/ui/calendar_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/commit_fixture.dart' show commitEntry;

Future<void> tick() => Future<void>.delayed(Duration.zero);

void main() {
  late CalendarController state;
  late List<(CalendarWindow, Completer<List<HolidayEvent>>)> calls;
  final identity = Object();
  CalendarFeed feed({
    Object? owner,
    List<int> ids = const [1],
    List<ImportedHoliday> imported = const [],
  }) => CalendarFeed(
    identity: owner ?? identity,
    ids: ids,
    imported: imported,
    isCurrent: () => true,
    read: (window, ids) {
      final done = Completer<List<HolidayEvent>>();
      calls.add((window, done));
      return done.future;
    },
  );
  setUp(() {
    calls = [];
    state = CalendarController(now: () => DateTime(2026, 11, 12));
  });
  tearDown(() => state.dispose());
  test('rapid month changes keep one running query and only the latest pending month', () async {
    state.bind(feed());
    state.activate(true);
    state.shift(1);
    state.shift(1);
    expect(calls.length, 1);
    calls[0].$2.complete([HolidayEvent(DateTime(2026, 11, 12), 'old')]);
    await tick();
    expect(calls.length, 2);
    expect(calls.last.$1.month, DateTime(2027, 1));
    calls.last.$2.complete([HolidayEvent(DateTime(2027, 1, 1), 'latest')]);
    await tick();
    expect(state.holidays.on(DateTime(2027, 1, 1)).single.title, 'latest');
    expect(state.holidays.on(DateTime(2026, 11, 12)), isEmpty);
    expect(state.loading, isFalse);
  });
  test(
    'local events cover adjacent grid years and remain visible during failure',
    () async {
      state.select(DateTime(2026, 12, 20));
      state.bind(
        feed(
          imported: [
            ImportedHoliday(
              date: DateTime(2026, 1, 1),
              title: 'annual',
              yearly: true,
            ),
          ],
        ),
      );
      state.activate(true);
      expect(state.holidays.on(DateTime(2027, 1, 1)).single.title, 'annual');
      calls.single.$2.completeError(StateError('denied'));
      await tick();
      expect(state.error, contains('本地导入的节日仍可查看'));
      expect(state.holidays.on(DateTime(2027, 1, 1)).single.title, 'annual');
      final retry = state.reload();
      calls.last.$2.complete([
        HolidayEvent(DateTime(2027, 1, 1), 'annual'),
        HolidayEvent(DateTime(2027, 1, 1), 'device'),
      ]);
      await retry;
      expect(state.holidays.on(DateTime(2027, 1, 1)).map((e) => e.title), [
        'annual',
        'device',
      ]);
      expect(state.error, isNull);
    },
  );
  test(
    'reset clears private results and a late failure cannot reach a new space',
    () async {
      state.bind(feed());
      state.activate(true);
      state.shift(1);
      state.reset();
      expect(state.selected, DateTime(2026, 11, 12));
      expect(state.window.month, DateTime(2026, 11));
      state.bind(feed(owner: Object()));
      state.activate(true);
      calls.first.$2.completeError(StateError('private error'));
      await tick();
      expect(calls.length, 2);
      expect(state.error, isNull);
      calls.last.$2.complete([
        HolidayEvent(DateTime(2026, 11, 12), 'new space'),
      ]);
      await tick();
      expect(state.holidays.on(state.selected).single.title, 'new space');
    },
  );
  test('equivalent feed bindings do not issue duplicate reads; changed selection does', () async {
    state.bind(feed());
    state.activate(true);
    state.bind(feed());
    state.select(DateTime(2026, 11, 13));
    expect(calls.length, 1);
    calls.single.$2.complete([]);
    await tick();
    state.bind(feed(ids: [2]));
    expect(calls.length, 2);
    calls.last.$2.complete([]);
    await tick();
  });
  test(
    'leaving the page cancels pending reads and ignores the running result',
    () async {
      state.bind(feed());
      state.activate(true);
      state.shift(1);
      state.activate(false);
      calls.single.$2.completeError(StateError('late'));
      await tick();
      expect(calls.length, 1);
      expect(state.loading, isFalse);
      expect(state.error, isNull);
      state.activate(true);
      expect(calls.length, 2);
      calls.last.$2.complete([]);
      await tick();
    },
  );
  test('a timeout leaves local data and allows an explicit retry', () async {
    final timed = CalendarController(
      now: () => DateTime(2026, 11, 12),
      readTimeout: const Duration(milliseconds: 5),
    );
    timed.bind(
      feed(
        imported: [
          ImportedHoliday(
            date: DateTime(2026, 11, 12),
            title: 'local',
            yearly: false,
          ),
        ],
      ),
    );
    timed.activate(true);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(timed.error, contains('TimeoutException'));
    expect(timed.holidays.on(timed.selected).single.title, 'local');
    final retry = timed.reload();
    calls.last.$2.complete([]);
    await retry;
    expect(timed.error, isNull);
    calls.first.$2.complete([]);
    await tick();
    timed.dispose();
  });
  test('action gate rejects repeated actions and old completion cannot clear a new gate', () async {
    final first = Completer<void>(), second = Completer<void>();
    var count = 0;
    final a = state.runAction(() {
      count++;
      return first.future;
    });
    await state.runAction(() async {
      count++;
    });
    expect(count, 1);
    state.reset();
    final b = state.runAction(() {
      count++;
      return second.future;
    });
    first.complete();
    await a;
    expect(state.busyAction, isTrue);
    second.complete();
    await b;
    expect(state.busyAction, isFalse);
    expect(count, 2);
  });
  test('calendar index and civil grid preserve leap days without scanning on lookup', () {
    final window = CalendarWindow(DateTime(2024, 2));
    expect(window.start.weekday, DateTime.monday);
    expect(window.count % 7, 0);
    expect(window.days, contains(DateTime(2024, 2, 29)));
    expect(window.end.weekday, DateTime.monday);
    final index = CalendarRecords([commitEntry('body')]);
    final first = index.on(DateTime(2026, 11, 12));
    expect(identical(first, index.on(DateTime.utc(2026, 11, 12, 18))), isTrue);
    expect(() => first.clear(), throwsUnsupportedError);
    expect(index.on(DateTime(2026, 11, 13)), isEmpty);
  });
}
