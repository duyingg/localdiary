import 'dart:io';

import 'package:flutter/services.dart';

import '../core/calendar_data.dart';
import '../core/encoded_data.dart';
import '../core/vault_exception.dart';
export '../core/calendar_data.dart' show HolidayEvent;

class DeviceCalendarSource {
  const DeviceCalendarSource(this.id, this.name);
  final int id;
  final String name;
}

class DeviceCalendar {
  DeviceCalendar({MethodChannel? channel, bool? supported})
    : _channel = channel ?? const MethodChannel('sengmao.diary/calendar'),
      supported = supported ?? Platform.isAndroid;
  final MethodChannel _channel;
  final bool supported;
  Future<List<DeviceCalendarSource>> sources() async {
    if (!supported) return const [];
    final raw = await _channel.invokeMethod<Object?>('listCalendars');
    final rows = dataList(raw, max: 1024);
    final seen = <int>{};
    return List.unmodifiable(
      rows.map((value) {
        if (value is! Map) throw VaultException('设备日历对象无效');
        final id = dataInt(value['id'], max: 0x7fffffffffffffff);
        final name = dataString(value['name'], min: 1, max: 1000).trim();
        if (name.isEmpty || !seen.add(id)) throw VaultException('设备日历名称或身份无效');
        return DeviceCalendarSource(id, name);
      }),
    );
  }

  Future<List<HolidayEvent>> holidays(
    CalendarWindow window,
    List<int> ids,
  ) async {
    final selected = List<int>.unmodifiable(ids);
    if (selected.length > 1024 || selected.toSet().length != selected.length) {
      throw VaultException('设备日历选择无效');
    }
    for (final id in selected) {
      dataInt(id, max: 0x7fffffffffffffff);
    }
    if (!supported || selected.isEmpty) return const [];
    // Native all-day rows use UTC, timed rows use local civil dates. Query a
    // one-day margin at both edges, then retain exactly the visible grid.
    final from = DateTime.utc(
      window.start.year,
      window.start.month,
      window.start.day - 1,
    );
    final until = DateTime.utc(
      window.end.year,
      window.end.month,
      window.end.day + 1,
    );
    final raw = await _channel.invokeMethod<Object?>('readHolidays', {
      'start': from.millisecondsSinceEpoch,
      'end': until.millisecondsSinceEpoch,
      'calendarIds': selected,
    });
    final events = <HolidayEvent>[];
    for (final value in dataList(raw, max: 10000)) {
      if (value is! Map) throw VaultException('设备日历事件无效');
      final text = dataString(value['date'], min: 10, max: 10);
      final event = HolidayEvent(
        DateTime.parse(dataDate(text)),
        dataString(value['title'], min: 1, max: 1000),
      );
      if (window.contains(event.date)) events.add(event);
    }
    return List.unmodifiable(events);
  }
}
