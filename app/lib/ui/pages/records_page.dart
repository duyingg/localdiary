import 'package:flutter/material.dart';

import '../../core/diary_entry.dart';
import '../../core/entry_catalog.dart';
import '../browse_state.dart';
import '../record_dialogs.dart';
import '../widgets/diary_components.dart';

class RecordsPage extends StatefulWidget {
  const RecordsPage({
    super.key,
    required this.catalog,
    required this.browser,
    required this.session,
    required this.onActivity,
    required this.onOpen,
    required this.onCreate,
    required this.onShare,
    required this.onDelete,
    required this.canManage,
    required this.detailBuilder,
  });
  final EntryCatalog catalog;
  final RecordsBrowser browser;
  final Widget session;
  final VoidCallback onActivity;
  final Future<void> Function(DiaryEntry) onOpen;
  final void Function(RecordKind, DateTime?) onCreate;
  final ValueChanged<DiaryEntry> onShare, onDelete;
  final bool Function(String) canManage;
  final Widget Function(DiaryEntry?) detailBuilder;
  @override
  State<RecordsPage> createState() => _RecordsPageState();
}

class _RecordsPageState extends State<RecordsPage> {
  RecordsBrowser get browser => widget.browser;
  late final dialogs = RecordDialogs(
    context: context,
    onActivity: widget.onActivity,
  );
  late int _generation;
  @override
  void initState() {
    super.initState();
    _generation = browser.generation;
    browser.addListener(_browserChanged);
  }

  void _browserChanged() {
    if (_generation == browser.generation) return;
    _generation = browser.generation;
    dialogs.invalidate();
  }

  @override
  void didUpdateWidget(covariant RecordsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.browser, browser)) {
      oldWidget.browser.removeListener(_browserChanged);
      dialogs.invalidate();
      _generation = browser.generation;
      browser.addListener(_browserChanged);
    }
  }

  @override
  void dispose() {
    browser.removeListener(_browserChanged);
    dialogs.dispose();
    super.dispose();
  }

  Future<void> _selectDate() async {
    final current = browser;
    final generation = current.generation;
    bool isCurrent() =>
        mounted &&
        identical(current, browser) &&
        generation == browser.generation;
    final day = await dialogs.date(
      current.day ?? DateTime.now(),
      isCurrent: isCurrent,
    );
    if (mounted &&
        isCurrent() &&
        ModalRoute.of(context)?.isCurrent == true &&
        day != null) {
      current.selectDay(day);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: browser,
    builder: (context, _) => LayoutBuilder(
      builder: (context, constraints) {
        final wide = constraints.maxWidth >= 1000;
        final visible = widget.catalog.selectRecords(browser.query);
        final selected =
            visible.where((e) => e.id == browser.selectedId).firstOrNull ??
            (wide && visible.isNotEmpty ? visible.first : null);
        final list = _recordList(visible, wide, selected?.id);
        if (!wide) return list;
        return Row(
          children: [
            Expanded(flex: 5, child: list),
            VerticalDivider(width: 1, color: Theme.of(context).dividerColor),
            Expanded(flex: 5, child: widget.detailBuilder(selected)),
          ],
        );
      },
    ),
  );

  Widget _recordList(List<DiaryEntry> visible, bool wide, String? selectedId) {
    final hasActiveFilter = browser.query.hasConstraints;
    final tags = widget.catalog.tags;
    return ListView(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(24, 28, 24, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ReferencePageHeader(
                padding: const EdgeInsets.fromLTRB(0, 0, 0, 20),
                title: browser.kind == RecordKind.all
                    ? '全部记录'
                    : browser.kind.label,
                subtitle: '${visible.length} 条记录',
                session: widget.session,
                actions: Row(
                  children: [
                    IconButton(
                      tooltip: '搜索记录',
                      icon: const Icon(Icons.search),
                      onPressed: browser.toggleSearch,
                    ),
                    IconButton(
                      tooltip: (browser.order == RecordOrder.date)
                          ? '当前按时间排序，切换为置顶优先'
                          : '当前按置顶排序，切换为时间优先',
                      icon: const Icon(Icons.sort),
                      onPressed: browser.toggleOrder,
                    ),
                    IconButton(
                      tooltip: '按日期筛选',
                      icon: const Icon(Icons.event_outlined),
                      onPressed: _selectDate,
                    ),
                  ],
                ),
              ),
              if (browser.searchVisible)
                TextField(
                  controller: browser.search,
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search),
                    hintText: '搜索记录与标签',
                  ),
                  onChanged: (_) => widget.onActivity(),
                ),
              const SizedBox(height: 16),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final type in RecordKind.values)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text(type.label),
                          selected: browser.kind == type,
                          onSelected: (_) => browser.selectKind(type),
                        ),
                      ),
                  ],
                ),
              ),
              if (tags.isNotEmpty || browser.day != null) ...[
                const SizedBox(height: 8),
                Wrap(
                  spacing: 7,
                  children: [
                    if (browser.day != null)
                      InputChip(
                        label: Text(
                          '${browser.day!.year}-${browser.day!.month}-${browser.day!.day}',
                        ),
                        onDeleted: () => browser.selectDay(null),
                      ),
                    for (final tag in tags)
                      FilterChip(
                        label: Text(tag),
                        selected: browser.tag == tag,
                        onSelected: (value) =>
                            browser.selectTag(value ? tag : null),
                      ),
                  ],
                ),
              ],
            ],
          ),
        ),
        if (visible.isEmpty)
          DiaryEmptyState(
            title: browser.kind == RecordKind.all
                ? '这里还没有记录'
                : '这里还没有${browser.kind.label}',
            message: hasActiveFilter ? '试试清除搜索或筛选条件。' : '写下此刻，未来的你会找到它。',
            action: hasActiveFilter
                ? OutlinedButton.icon(
                    onPressed: browser.clearConstraints,
                    icon: const Icon(Icons.filter_alt_off_outlined),
                    label: const Text('清除筛选'),
                  )
                : OutlinedButton.icon(
                    onPressed: () => widget.onCreate(browser.kind, browser.day),
                    icon: const Icon(Icons.add),
                    label: const Text('新建记录'),
                  ),
          ),
        for (final entry in visible) ...[
          Divider(
            height: 1,
            indent: 24,
            endIndent: 24,
            color: Theme.of(context).dividerColor,
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20),
            child: DiaryEntryTile(
              entry: entry,
              selected: wide && selectedId == entry.id,
              onTap: () async {
                if (wide) browser.selectRecord(entry.id);
                await widget.onOpen(entry);
              },
              trailing: !wide || !widget.canManage(entry.id)
                  ? null
                  : PopupMenuButton<String>(
                      tooltip: '记录操作',
                      onSelected: (action) {
                        if (action == 'move') widget.onShare(entry);
                        if (action == 'delete') widget.onDelete(entry);
                      },
                      itemBuilder: (_) => [
                        PopupMenuItem(value: 'move', child: Text('逐篇授权')),
                        PopupMenuItem(value: 'delete', child: Text('删除')),
                      ],
                    ),
            ),
          ),
        ],
        const SizedBox(height: 90),
      ],
    );
  }
}
