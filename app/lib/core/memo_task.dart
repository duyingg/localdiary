import 'diary_entry.dart';
import 'vault_exception.dart';

class TodoItem {
  TodoItem(this.entry, this.lineIndex, this.title, this.done)
    : date = DateTime.parse(entry.date);
  final DiaryEntry entry;
  final int? lineIndex;
  final String title;
  final bool done;
  final DateTime date;

  /// Checkboxes are positional in the stored text. Only completion markers
  /// may change between selecting a row and applying its command.
  DiaryEntry applyTo(DiaryEntry current, bool completed) {
    if (current.id != entry.id || current.deleted || current.type != '备忘录') {
      throw VaultException('待办已删除或改变，请重新读取');
    }
    final lines = current.body.split('\n');
    final before = entry.body.split('\n');
    String structure(String line) =>
        isTaskLine(line) ? '- [ ] ${line.substring(6)}' : line;
    if (lines.length != before.length) {
      throw VaultException('待办内容已改变，请重新读取');
    }
    for (var i = 0; i < lines.length; i++) {
      if (structure(lines[i]) != structure(before[i])) {
        throw VaultException('待办内容已改变，请重新读取');
      }
    }
    final index = lineIndex;
    if (index == null) {
      if (lines.any(isTaskLine)) throw VaultException('待办内容已改变，请重新读取');
      if (current.completed == completed) return current;
    } else {
      if (index < 0 ||
          index >= lines.length ||
          !isTaskLine(lines[index]) ||
          lines[index].substring(6) != title) {
        throw VaultException('待办内容已改变，请重新读取');
      }
      if (lines[index].startsWith('- [x] ') == completed) return current;
      lines[index] =
          '- [${completed ? 'x' : ' '}] ${lines[index].substring(6)}';
    }
    return DiaryEntry(
      id: current.id,
      type: current.type,
      title: current.title,
      body: index == null ? current.body : lines.join('\n'),
      tags: current.tags,
      date: current.date,
      pinned: current.pinned,
      deleted: current.deleted,
      mood: current.mood,
      completed: index == null ? completed : current.completed,
      images: current.images,
    );
  }

  static List<TodoItem> fromEntry(DiaryEntry entry) {
    final lines = entry.body.split('\n');
    final tasks = <TodoItem>[
      for (var i = 0; i < lines.length; i++)
        if (isTaskLine(lines[i]))
          TodoItem(
            entry,
            i,
            lines[i].substring(6),
            lines[i].startsWith('- [x] '),
          ),
    ];
    return tasks.isNotEmpty
        ? tasks
        : [
            TodoItem(
              entry,
              null,
              entry.title.isEmpty ? '无标题待办' : entry.title,
              entry.completed,
            ),
          ];
  }

  static bool isTaskLine(String line) =>
      line.startsWith('- [ ] ') || line.startsWith('- [x] ');
}
