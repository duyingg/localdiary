import 'diary_entry.dart';
import 'encoded_data.dart';
import 'vault_exception.dart';

DateTime calendarDay(DateTime value) =>
    DateTime(value.year, value.month, value.day);
int calendarDayKey(DateTime value) =>
    value.year * 10000 + value.month * 100 + value.day;

class CalendarWindow {
  CalendarWindow(DateTime value) : month = DateTime(value.year, value.month) {
    if (month.year < 1 || month.year > 9999) throw VaultException('日历年份超出范围');
  }
  final DateTime month;
  late final DateTime start = DateTime(
    month.year,
    month.month,
    2 - month.weekday,
  );
  late final int count =
      ((month.weekday - 1 + DateTime(month.year, month.month + 1, 0).day + 6) ~/
          7) *
      7;
  late final DateTime end = DateTime(
    start.year,
    start.month,
    start.day + count,
  );
  late final List<DateTime> days = List.unmodifiable([
    for (var i = 0; i < count; i++)
      DateTime(start.year, start.month, start.day + i),
  ]);
  bool contains(DateTime day) =>
      calendarDayKey(day) >= calendarDayKey(start) &&
      calendarDayKey(day) < calendarDayKey(end);
}

class HolidayEvent {
  HolidayEvent(DateTime value, String label)
    : date = calendarDay(value),
      title = label.trim() {
    dataDate(date.toIso8601String().substring(0, 10));
    if (title.isEmpty || title.length > 1000) throw VaultException('节日标题格式无效');
  }
  final DateTime date;
  final String title;
}

/// Created once per visible snapshot; rendering 42 cells performs lookups,
/// without parsing/scanning every record for each cell or selection change.
class CalendarRecords {
  CalendarRecords(Iterable<DiaryEntry> entries) {
    final grouped = <int, List<DiaryEntry>>{};
    for (final entry in entries) {
      if (entry.deleted || entry.type == '连载') continue;
      final day = DateTime.parse(entry.date);
      (grouped[calendarDayKey(day)] ??= []).add(entry);
    }
    _days = Map.unmodifiable({
      for (final pair in grouped.entries)
        pair.key: List<DiaryEntry>.unmodifiable(pair.value),
    });
  }
  late final Map<int, List<DiaryEntry>> _days;
  List<DiaryEntry> on(DateTime day) => _days[calendarDayKey(day)] ?? const [];
}

class CalendarHolidays {
  CalendarHolidays(Iterable<HolidayEvent> events, CalendarWindow window) {
    final grouped = <int, Map<String, HolidayEvent>>{};
    for (final event in events) {
      if (window.contains(event.date)) {
        (grouped[calendarDayKey(event.date)] ??= {})[event.title] = event;
      }
    }
    _days = Map.unmodifiable({
      for (final pair in grouped.entries)
        pair.key: List<HolidayEvent>.unmodifiable(pair.value.values),
    });
  }
  late final Map<int, List<HolidayEvent>> _days;
  List<HolidayEvent> on(DateTime day) => _days[calendarDayKey(day)] ?? const [];
}
