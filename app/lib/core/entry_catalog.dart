import 'calendar_data.dart';
import 'memo_task.dart';
export 'memo_task.dart';
import 'diary_entry.dart';
import 'series_document.dart';

enum RecordKind {
  all('全部'),
  diary('日记'),
  note('便签'),
  memo('备忘录');

  const RecordKind(this.label);
  final String label;
}

enum RecordOrder { pinned, date }

enum TodoFilter { all, today, completed }

enum SeriesFilter { all, ongoing, finished }

class RecordQuery {
  const RecordQuery({
    this.text = '',
    this.kind = RecordKind.all,
    this.tag,
    this.day,
    this.order = RecordOrder.pinned,
  });
  final String text;
  final RecordKind kind;
  final String? tag;
  final DateTime? day;
  final RecordOrder order;
  bool get hasConstraints =>
      text.trim().isNotEmpty || tag != null || day != null;
}

/// A snapshot index, discarded when its published session view changes.
/// Expensive derived content is created only when its page is first visited.
/// Search does not retain a second lowercase copy of every record body.
class EntryCatalog {
  EntryCatalog(Iterable<DiaryEntry> entries)
    : records = List.unmodifiable(entries.where((e) => e.type != '连载')),
      _series = List.unmodifiable(entries.where((e) => e.type == '连载'));
  final List<DiaryEntry> records;
  final List<DiaryEntry> _series;
  late final CalendarRecords calendar = CalendarRecords(records);
  late final List<String> tags = List.unmodifiable(
    (<String>{
      for (final entry in records)
        ...entry.tags
            .split(',')
            .map((t) => t.trim())
            .where((t) => t.isNotEmpty),
    }.toList()..sort()),
  );
  late final List<TodoItem> todos = List.unmodifiable(
    [
      for (final entry in records.where((e) => e.type == '备忘录'))
        ...TodoItem.fromEntry(entry),
    ]..sort((a, b) => a.date.compareTo(b.date)),
  );
  late final List<SeriesItem> series = List.unmodifiable([
    for (final entry in _series)
      SeriesItem(entry, SeriesDocument.parse(entry.body)),
  ]);

  List<DiaryEntry> selectRecords(RecordQuery query) {
    final search = query.text.trim().toLowerCase();
    final result = records.where((entry) {
      if (query.kind != RecordKind.all && entry.type != query.kind.label) {
        return false;
      }
      if (query.day != null &&
          !sameDay(DateTime.parse(entry.date), query.day!)) {
        return false;
      }
      if (query.tag != null &&
          !entry.tags.split(',').map((t) => t.trim()).contains(query.tag)) {
        return false;
      }
      return search.isEmpty ||
          '${entry.title} ${entry.body} ${entry.tags}'.toLowerCase().contains(
            search,
          );
    }).toList();
    result.sort((a, b) {
      if (query.order == RecordOrder.date) {
        final date = b.date.compareTo(a.date);
        if (date != 0) return date;
      }
      if (a.pinned != b.pinned) return a.pinned ? -1 : 1;
      final date = b.date.compareTo(a.date);
      return date != 0 ? date : a.id.compareTo(b.id);
    });
    return List.unmodifiable(result);
  }

  List<SeriesItem> selectSeries(SeriesFilter filter) => List.unmodifiable(
    series.where(
      (s) => switch (filter) {
        SeriesFilter.all => true,
        SeriesFilter.ongoing => !s.document.finished,
        SeriesFilter.finished => s.document.finished,
      },
    ),
  );

  TodoGroups selectTodos(String query, DateTime now) {
    final search = query.trim().toLowerCase();
    final today = DateTime(now.year, now.month, now.day);
    final tomorrow = DateTime(now.year, now.month, now.day + 1);
    final overdue = <TodoItem>[],
        dueToday = <TodoItem>[],
        later = <TodoItem>[],
        finished = <TodoItem>[];
    for (final item in todos) {
      if (!item.title.toLowerCase().contains(search)) continue;
      if (item.done) {
        finished.add(item);
      } else if (item.date.isBefore(today)) {
        overdue.add(item);
      } else if (item.date.isBefore(tomorrow)) {
        dueToday.add(item);
      } else {
        later.add(item);
      }
    }
    return TodoGroups(overdue, dueToday, later, finished);
  }
}

bool sameDay(DateTime left, DateTime right) =>
    left.year == right.year &&
    left.month == right.month &&
    left.day == right.day;

class TodoGroups {
  TodoGroups(
    List<TodoItem> overdue,
    List<TodoItem> today,
    List<TodoItem> later,
    List<TodoItem> finished,
  ) : overdue = List.unmodifiable(overdue),
      today = List.unmodifiable(today),
      later = List.unmodifiable(later),
      finished = List.unmodifiable(finished);
  final List<TodoItem> overdue, today, later, finished;
  bool get isEmpty =>
      overdue.isEmpty && today.isEmpty && later.isEmpty && finished.isEmpty;
}

class SeriesItem {
  const SeriesItem(this.entry, this.document);
  final DiaryEntry entry;
  final SeriesDocument document;
}
