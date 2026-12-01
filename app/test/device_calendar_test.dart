import 'package:app/core/calendar_data.dart';
import 'package:app/platform/device_calendar.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('calendar-bridge-test');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final device = DeviceCalendar(channel: channel, supported: true);
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));
  test(
    'bridge validates source identity types, duplicates and bounds',
    () async {
      for (final value in [
        null,
        [
          {'id': 1.5, 'name': 'bad'},
        ],
        [
          {'id': -1, 'name': 'bad'},
        ],
        [
          {'id': 1, 'name': ''},
        ],
        [
          {'id': 1, 'name': 'a'},
          {'id': 1, 'name': 'b'},
        ],
      ]) {
        messenger.setMockMethodCallHandler(channel, (_) async => value);
        await expectLater(device.sources(), throwsA(isA<VaultException>()));
      }
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => [
          {'id': 42, 'name': ' 日历 '},
        ],
      );
      final sources = await device.sources();
      expect(sources.single.id, 42);
      expect(sources.single.name, '日历');
      expect(() => sources.clear(), throwsUnsupportedError);
    },
  );
  test(
    'bridge uses a civil-date margin and trims results to the displayed grid',
    () async {
      final window = CalendarWindow(DateTime(2026, 12));
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'readHolidays');
        final args = call.arguments as Map;
        expect(args['calendarIds'], [42]);
        expect(
          args['start'],
          DateTime.utc(2026, 11, 29).millisecondsSinceEpoch,
        );
        expect(args['end'], DateTime.utc(2027, 1, 5).millisecondsSinceEpoch);
        return [
          {'date': '2026-11-29', 'title': 'outside'},
          {'date': '2027-01-01', 'title': ' new year '},
        ];
      });
      final events = await device.holidays(window, [42]);
      expect(events.single.date, DateTime(2027, 1, 1));
      expect(events.single.title, 'new year');
    },
  );
  test('invalid event dates and large native results are rejected, never rolled over or truncated', () async {
    for (final value in [
      [
        {'date': '2026-02-30', 'title': 'bad'},
      ],
      [
        {'date': '2026-12-01', 'title': false},
      ],
      List.filled(10001, {'date': '2026-12-01', 'title': 'too many'}),
    ]) {
      messenger.setMockMethodCallHandler(channel, (_) async => value);
      await expectLater(
        device.holidays(CalendarWindow(DateTime(2026, 12)), [1]),
        throwsA(isA<VaultException>()),
      );
    }
  });
  test(
    'unsupported platforms and empty selection never invoke a native query',
    () async {
      var calls = 0;
      messenger.setMockMethodCallHandler(channel, (_) async {
        calls++;
        return [];
      });
      final offline = DeviceCalendar(channel: channel, supported: false);
      expect(await offline.sources(), isEmpty);
      expect(
        await offline.holidays(CalendarWindow(DateTime(2026, 12)), [1]),
        isEmpty,
      );
      expect(
        await device.holidays(CalendarWindow(DateTime(2026, 12)), []),
        isEmpty,
      );
      expect(calls, 0);
      await expectLater(
        device.holidays(CalendarWindow(DateTime(2026, 12)), [1, 1]),
        throwsA(isA<VaultException>()),
      );
      expect(calls, 0);
    },
  );
}
