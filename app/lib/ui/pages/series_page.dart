import 'package:flutter/material.dart';

import '../../core/diary_entry.dart';
import '../../core/entry_catalog.dart';
import '../widgets/diary_components.dart';

class SeriesPage extends StatelessWidget {
  const SeriesPage({
    super.key,
    required this.catalog,
    required this.browser,
    required this.session,
    required this.onCreate,
    required this.onOpen,
  });
  final EntryCatalog catalog;
  final ValueNotifier<SeriesFilter> browser;
  final Widget session;
  final VoidCallback onCreate;
  final ValueChanged<DiaryEntry> onOpen;
  String _label(SeriesFilter filter) => switch (filter) {
    SeriesFilter.all => '全部',
    SeriesFilter.ongoing => '更新中',
    SeriesFilter.finished => '已完结',
  };
  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: browser,
    builder: (context, _, child) => _body(context),
  );
  Widget _body(BuildContext context) {
    final serials = catalog.selectSeries(browser.value);
    return ListView(
      padding: const EdgeInsets.only(bottom: 100),
      children: [
        ReferencePageHeader(
          title: '连载',
          session: session,
          actions: Wrap(
            spacing: 8,
            children: [
              for (final filter in SeriesFilter.values)
                ChoiceChip(
                  label: Text(_label(filter)),
                  selected: browser.value == filter,
                  onSelected: (_) => browser.value = filter,
                ),
            ],
          ),
        ),
        if (serials.isEmpty)
          DiaryEmptyState(
            title: browser.value == SeriesFilter.all ? '还没有连载' : '当前筛选没有连载',
            message: browser.value == SeriesFilter.all
                ? '新建一个连载，然后逐章记录。'
                : '试试切换上方筛选条件。',
            action: OutlinedButton.icon(
              onPressed: onCreate,
              icon: const Icon(Icons.add),
              label: const Text('新建连载'),
            ),
          ),
        for (final item in serials) ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: _seriesTile(context, item),
          ),
          Divider(
            height: 1,
            indent: 24,
            endIndent: 24,
            color: Theme.of(context).dividerColor,
          ),
        ],
      ],
    );
  }

  Widget _seriesTile(BuildContext context, SeriesItem item) {
    final entry = item.entry;
    final doc = item.document;
    final date = DateTime.tryParse(entry.date);
    final progress = doc.progress;
    return InkWell(
      onTap: () => onOpen(entry),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 22),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    entry.title.isEmpty ? '未命名连载' : entry.title,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                if (doc.finished) const Chip(label: Text('已完结')),
                const Icon(Icons.chevron_right),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              doc.synopsis.isEmpty ? '暂无简介' : doc.synopsis,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodyMedium,
            ),
            const SizedBox(height: 12),
            if (progress != null) ...[
              Row(
                children: [
                  Expanded(
                    child: LinearProgressIndicator(
                      value: progress,
                      minHeight: 6,
                      borderRadius: BorderRadius.circular(6),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text('${(progress * 100).round()}%'),
                ],
              ),
              const SizedBox(height: 8),
            ],
            Text(
              '更新 ${doc.updatedDays} 天 · ${doc.chapters.length} 篇内容 · '
              '${doc.wordCount} 字   最近 ${date?.month ?? '-'}月${date?.day ?? '-'}日',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
    );
  }
}
