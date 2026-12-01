import 'dart:convert';

import 'encoded_data.dart';
import 'vault_exception.dart';

class ImportedHoliday {
  ImportedHoliday({
    required DateTime date,
    required String title,
    required this.yearly,
  }) : date = DateTime(date.year, date.month, date.day),
       title = title.trim() {
    if (date.year < 1 || date.year > 9999) throw VaultException('节日日期无效');
    if (this.title.isEmpty || this.title.length > 1000) {
      throw VaultException('节日标题格式无效');
    }
  }
  final DateTime date;
  final String title;
  final bool yearly;
  Map<String, dynamic> toJson() => {
    'date': date.toIso8601String().substring(0, 10),
    'title': title,
    'yearly': yearly,
  };
  factory ImportedHoliday.fromJson(Object? value) {
    final json = dataMap(value);
    dataKeys(json, {'date', 'title', 'yearly'});
    final date = dataString(json['date'], min: 10, max: 10);
    return ImportedHoliday(
      date: DateTime.parse(dataDate(date)),
      title: dataString(json['title'], min: 1, max: 1000),
      yearly: dataBool(json['yearly']),
    );
  }
  DateTime? occurrenceIn(int year) {
    if (year < date.year || year > 9999) return null;
    if (!yearly) return date.year == year ? date : null;
    final value = DateTime(year, date.month, date.day);
    return value.month == date.month ? value : null;
  }

  @override
  bool operator ==(Object other) =>
      other is ImportedHoliday &&
      date == other.date &&
      title == other.title &&
      yearly == other.yearly;
  @override
  int get hashCode => Object.hash(date, title, yearly);
}

/// A bounded holiday importer, not a general appointment/recurrence engine.
/// RFC 5545 DATE, line unfolding, TEXT escapes and simple yearly recurrence.
/// Unsupported temporal semantics fail the entire candidate before writing.
List<ImportedHoliday> parseHolidayIcs(String contents) {
  if (contents.length > 4 * 1024 * 1024 ||
      utf8.encode(contents).length > 4 * 1024 * 1024) {
    throw const FormatException('节日日历文件过大');
  }
  final stack = <String>[];
  final holidays = <ImportedHoliday>{};
  Map<String, (String, String)>? event;
  var calendars = 0, eventCount = 0;
  for (final line in _unfold(contents)) {
    if (line.isEmpty) continue;
    final split = _separator(line, ':');
    if (split < 1) throw const FormatException('日历属性行不完整');
    final head = line.substring(0, split), value = line.substring(split + 1);
    final divider = _separator(head, ';');
    final name = (divider < 0 ? head : head.substring(0, divider))
        .toUpperCase();
    if (!RegExp(r'^[A-Z0-9-]+$').hasMatch(name)) {
      throw const FormatException('日历属性名称无效');
    }
    if (name == 'BEGIN') {
      final component = value.toUpperCase();
      if (stack.isEmpty) {
        if (component != 'VCALENDAR' || ++calendars != 1) {
          throw const FormatException('需要一个完整的 VCALENDAR');
        }
      } else if (component == 'VCALENDAR' || stack.length >= 8) {
        throw const FormatException('日历组件嵌套无效');
      }
      if (component == 'VEVENT') {
        if (stack.length != 1 || ++eventCount > 10000) {
          throw const FormatException('日历事件过多或嵌套无效');
        }
        event = {};
      }
      stack.add(component);
      continue;
    }
    if (name == 'END') {
      if (stack.isEmpty || stack.last != value.toUpperCase()) {
        throw const FormatException('日历组件未正确闭合');
      }
      if (stack.last == 'VEVENT') {
        holidays.add(_holiday(event!));
        event = null;
      }
      stack.removeLast();
      continue;
    }
    if (stack.isEmpty) throw const FormatException('日历属性位于组件外');
    if (stack.last != 'VEVENT') continue;
    if (const {'RDATE', 'EXDATE', 'RECURRENCE-ID'}.contains(name)) {
      throw const FormatException('不支持例外日期或替代事件，请导出独立全天节日');
    }
    if (const {
      'DTSTART',
      'SUMMARY',
      'RRULE',
      'DTEND',
      'DURATION',
      'STATUS',
    }.contains(name)) {
      if (event!.containsKey(name)) throw const FormatException('日历事件包含重复关键属性');
      event[name] = (divider < 0 ? '' : head.substring(divider + 1), value);
    }
  }
  if (calendars != 1 || stack.isNotEmpty || eventCount == 0) {
    throw const FormatException('日历缺少完整事件');
  }
  return List.unmodifiable(holidays);
}

ImportedHoliday _holiday(Map<String, (String, String)> event) {
  final start = event['DTSTART'], summary = event['SUMMARY'];
  if (start == null || summary == null) {
    throw const FormatException('每个节日需要 DTSTART 和 SUMMARY');
  }
  final date = _date(start);
  final rule = event['RRULE'];
  if (rule != null &&
      (rule.$1.isNotEmpty ||
          !const {
            'FREQ=YEARLY',
            'FREQ=YEARLY;INTERVAL=1',
            'INTERVAL=1;FREQ=YEARLY',
          }.contains(rule.$2.toUpperCase()))) {
    throw const FormatException('仅支持不重复或每年同日重复；不支持 COUNT、UNTIL、BYDAY 等规则');
  }
  final end = event['DTEND'], duration = event['DURATION'];
  if ((end != null && duration != null) ||
      (end != null &&
          _date(end) != DateTime(date.year, date.month, date.day + 1)) ||
      (duration != null &&
          (duration.$1.isNotEmpty || duration.$2.toUpperCase() != 'P1D'))) {
    throw const FormatException('仅支持单日全天节日');
  }
  if (event['STATUS']?.$2.toUpperCase() == 'CANCELLED') {
    throw const FormatException('不导入已取消的日历事件');
  }
  return ImportedHoliday(
    date: date,
    title: _text(summary.$2),
    yearly: rule != null,
  );
}

DateTime _date((String, String) field) {
  if (field.$1.toUpperCase() != 'VALUE=DATE' ||
      !RegExp(r'^\d{8}$').hasMatch(field.$2)) {
    throw const FormatException('仅支持 DTSTART/DTEND;VALUE=DATE 的全天日期');
  }
  final value = field.$2;
  final text =
      '${value.substring(0, 4)}-${value.substring(4, 6)}-${value.substring(6, 8)}';
  try {
    return DateTime.parse(dataDate(text));
  } on VaultException {
    throw const FormatException('节日日期无效');
  }
}

String _text(String value) {
  final output = StringBuffer();
  for (var i = 0; i < value.length; i++) {
    final character = value[i];
    if (character != r'\') {
      output.write(character);
      continue;
    }
    if (++i == value.length) throw const FormatException('节日文字转义不完整');
    switch (value[i]) {
      case 'n':
      case 'N':
        output.write(' ');
      case r'\':
      case ',':
      case ';':
        output.write(value[i]);
      default:
        throw const FormatException('节日文字转义无效');
    }
  }
  return output.toString();
}

int _separator(String value, String wanted) {
  var quoted = false;
  for (var i = 0; i < value.length; i++) {
    if (value[i] == '"') quoted = !quoted;
    if (!quoted && value[i] == wanted) return i;
  }
  if (quoted) throw const FormatException('日历参数引号未闭合');
  return -1;
}

Iterable<String> _unfold(String contents) sync* {
  StringBuffer? current;
  for (var line in const LineSplitter().convert(
    contents.startsWith('\ufeff') ? contents.substring(1) : contents,
  )) {
    final continuation = line.startsWith(' ') || line.startsWith('\t');
    if (continuation) {
      if (current == null) throw const FormatException('日历折行缺少前一行');
      line = line.substring(1);
    } else {
      if (current != null) yield current.toString();
      current = StringBuffer();
    }
    if (current.length + line.length > 65536) {
      throw const FormatException('日历属性行过长');
    }
    current.write(line);
  }
  if (current != null) yield current.toString();
}
