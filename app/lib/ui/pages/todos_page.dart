import 'package:flutter/material.dart';

import '../../core/diary_entry.dart';
import '../../core/entry_catalog.dart';
import '../browse_state.dart';
import '../widgets/diary_components.dart';

class TodosPage extends StatelessWidget {
  const TodosPage({
    super.key,
    required this.catalog,
    required this.browser,
    required this.session,
    required this.onActivity,
    required this.onOpen,
    required this.onCreate,
    required this.onSetTask,
    required this.canManage,
    this.now,
  });
  final EntryCatalog catalog;
  final TodosBrowser browser;
  final Widget session;
  final VoidCallback onActivity, onCreate;
  final ValueChanged<DiaryEntry> onOpen;
  final void Function(TodoItem, bool) onSetTask;
  final bool Function(String) canManage;
  final DateTime Function()? now;
  String _label(TodoFilter filter) => switch (filter) {
    TodoFilter.all => '全部',
    TodoFilter.today => '今天',
    TodoFilter.completed => '已完成',
  };
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: browser,
    builder: (context, _) => _body(context),
  );
  Widget _body(BuildContext context) {
    final groups = catalog.selectTodos(
      browser.search.text,
      (now ?? DateTime.now)(),
    );
    return ListView(
      padding: const EdgeInsets.only(bottom: 100),
      children: [
        ReferencePageHeader(
          title: '待办',
          session: session,
          actions: Column(
            children: [
              Row(
                children: [
                  for (final filter in TodoFilter.values)
                    Expanded(
                      child: InkWell(
                        onTap: () => browser.selectFilter(filter),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: Center(
                            child: Text(
                              _label(filter),
                              style: TextStyle(
                                color: browser.filter == filter
                                    ? Theme.of(context).colorScheme.primary
                                    : null,
                                fontWeight: browser.filter == filter
                                    ? FontWeight.bold
                                    : FontWeight.normal,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  IconButton(
                    tooltip: '搜索待办',
                    onPressed: browser.toggleSearch,
                    icon: const Icon(Icons.search),
                  ),
                ],
              ),
              if (browser.searchVisible)
                TextField(
                  controller: browser.search,
                  decoration: const InputDecoration(hintText: '搜索待办'),
                  onChanged: (_) => onActivity(),
                ),
            ],
          ),
        ),
        if (browser.filter != TodoFilter.completed) ...[
          if (groups.overdue.isNotEmpty)
            _todoSection(context, '已逾期', groups.overdue),
          if (groups.today.isNotEmpty)
            _todoSection(context, '今天', groups.today),
          if (browser.filter == TodoFilter.all && groups.later.isNotEmpty)
            _todoSection(context, '之后', groups.later),
        ],
        if (browser.filter == TodoFilter.completed)
          _todoSection(context, '已完成', groups.finished),
        if (browser.filter == TodoFilter.all && groups.finished.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                '已完成  ${groups.finished.length}',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              trailing: Icon(
                browser.showCompleted ? Icons.expand_less : Icons.expand_more,
              ),
              onTap: browser.toggleCompleted,
            ),
          ),
        if (browser.filter == TodoFilter.all && browser.showCompleted)
          _todoSection(context, '', groups.finished),
        if (groups.isEmpty ||
            (browser.filter == TodoFilter.today &&
                groups.overdue.isEmpty &&
                groups.today.isEmpty) ||
            (browser.filter == TodoFilter.completed && groups.finished.isEmpty))
          DiaryEmptyState(
            title: groups.isEmpty ? '暂无待办' : '当前筛选没有待办',
            message: groups.isEmpty ? '点击加号创建待办清单。' : '试试切换上方筛选条件。',
            action: OutlinedButton.icon(
              onPressed: onCreate,
              icon: const Icon(Icons.add),
              label: const Text('新建待办'),
            ),
          ),
      ],
    );
  }

  Widget _todoSection(
    BuildContext context,
    String title,
    List<TodoItem> items,
  ) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 24),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (title.isNotEmpty) ...[
          const SizedBox(height: 12),
          Text(
            '$title  ${items.length}',
            style: Theme.of(context).textTheme.titleLarge,
          ),
        ],
        for (final item in items) ...[
          Row(
            children: [
              Checkbox(
                value: item.done,
                onChanged: canManage(item.entry.id)
                    ? (value) => onSetTask(item, value!)
                    : null,
              ),
              Expanded(
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    item.title,
                    style: TextStyle(
                      decoration: item.done ? TextDecoration.lineThrough : null,
                      color: item.done
                          ? Theme.of(context).colorScheme.onSurfaceVariant
                          : null,
                    ),
                  ),
                  subtitle: Text('${item.date.month}月${item.date.day}日'),
                  onTap: () => onOpen(item.entry),
                ),
              ),
            ],
          ),
          Divider(height: 1, color: Theme.of(context).dividerColor),
        ],
      ],
    ),
  );
}
