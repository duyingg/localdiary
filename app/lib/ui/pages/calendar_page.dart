import 'package:flutter/material.dart';

import '../../core/calendar_data.dart';
import '../../core/diary_entry.dart';
import '../calendar_controller.dart';
import '../widgets/diary_components.dart';

class CalendarPage extends StatelessWidget {
  const CalendarPage({
    super.key,
    required this.controller,
    required this.records,
    required this.session,
    required this.deviceSupported,
    required this.onChoose,
    required this.onImport,
    required this.onClear,
    required this.onCreate,
    required this.onOpen,
  });
  final CalendarController controller;
  final CalendarRecords records;
  final Widget session;
  final bool deviceSupported;
  final VoidCallback onChoose, onImport, onClear;
  final ValueChanged<DateTime> onCreate;
  final ValueChanged<DiaryEntry> onOpen;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) => _content(context),
  );
  Widget _content(BuildContext context) {
    final month = controller.window.month;
    final grid = controller.window.days;
    final selected = controller.selected;
    final selectedHolidays = controller.holidays.on(selected);
    final daily = records.on(selected);
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        ReferencePageHeader(
          title: '日历',
          session: session,
          actions: Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              if (deviceSupported)
                TextButton.icon(
                  onPressed: controller.busyAction ? null : onChoose,
                  icon: const Icon(Icons.celebration_outlined),
                  label: const Text('设备日历'),
                ),
              TextButton.icon(
                onPressed: controller.busyAction ? null : onImport,
                icon: const Icon(Icons.file_upload_outlined),
                label: const Text('导入节日日历'),
              ),
              PopupMenuButton<String>(
                tooltip: '日历数据',
                enabled: !controller.busyAction,
                onSelected: (value) {
                  if (value == 'clear') onClear();
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'clear', child: Text('清除当前空间导入的节日')),
                ],
              ),
            ],
          ),
          padding: const EdgeInsets.fromLTRB(0, 0, 0, 20),
        ),
        const Text('可导入单日全天节日，支持每年同日重复。'),
        const SizedBox(height: 12),
        Row(
          children: [
            IconButton(
              tooltip: '上个月',
              onPressed: controller.canShift(-1)
                  ? () => controller.shift(-1)
                  : null,
              icon: const Icon(Icons.chevron_left),
            ),
            Expanded(
              child: Center(
                child: Text(
                  '${month.year}年${month.month}月',
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
            ),
            IconButton(
              tooltip: '下个月',
              onPressed: controller.canShift(1)
                  ? () => controller.shift(1)
                  : null,
              icon: const Icon(Icons.chevron_right),
            ),
          ],
        ),
        if (controller.loading) const Text('正在读取设备日历…'),
        if (controller.error != null)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(controller.error!),
                  TextButton(
                    onPressed: controller.reload,
                    child: const Text('重新读取节日'),
                  ),
                ],
              ),
            ),
          ),
        const SizedBox(height: 15),
        Row(
          children: [
            for (final day in ['周一', '周二', '周三', '周四', '周五', '周六', '周日'])
              Expanded(
                child: Center(
                  child: Text(
                    day,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 8),
        for (var week = 0; week < grid.length ~/ 7; week++)
          Row(
            children: [
              for (var weekday = 0; weekday < 7; weekday++)
                Expanded(
                  child: _calendarCell(
                    context,
                    grid[week * 7 + weekday],
                    month,
                  ),
                ),
            ],
          ),
        const SizedBox(height: 26),
        Row(
          children: [
            Expanded(
              child: Text(
                '${selected.month}月${selected.day}日 · ${daily.length}条记录',
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            IconButton(
              tooltip: '当天新建',
              onPressed: () => onCreate(selected),
              icon: const Icon(Icons.add),
            ),
          ],
        ),
        const SizedBox(height: 20),
        if (selectedHolidays.isNotEmpty) ...[
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final holiday in selectedHolidays)
                Chip(
                  label: Text(holiday.title),
                  avatar: const Icon(Icons.celebration_outlined, size: 18),
                ),
            ],
          ),
          const SizedBox(height: 14),
        ],
        if (daily.isEmpty)
          DiaryEmptyState(
            title: '这天没有记录',
            message: '可以从今天开始写下新的片段。',
            action: OutlinedButton(
              onPressed: () => onCreate(selected),
              child: const Text('新建记录'),
            ),
          ),
        for (final entry in daily)
          DiaryEntryTile(entry: entry, onTap: () => onOpen(entry)),
      ],
    );
  }

  Widget _calendarCell(BuildContext context, DateTime date, DateTime month) {
    final hasEntry = records.on(date).isNotEmpty;
    final hasHoliday = controller.holidays.on(date).isNotEmpty;
    final chosenDate = controller.selected;
    final chosen =
        chosenDate.year == date.year &&
        chosenDate.month == date.month &&
        chosenDate.day == date.day;
    return Semantics(
      label:
          '${date.year}年${date.month}月${date.day}日'
          '${hasEntry ? '，有记录' : ''}${hasHoliday ? '，有节日' : ''}',
      button: true,
      child: InkWell(
        onTap: date.year < 1 || date.year > 9999
            ? null
            : () => controller.select(date),
        borderRadius: BorderRadius.circular(8),
        child: SizedBox(
          height: 62,
          child: Center(
            child: Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: chosen ? Theme.of(context).colorScheme.primary : null,
              ),
              child: Stack(
                alignment: Alignment.center,
                children: [
                  Text(
                    '${date.day}',
                    style: TextStyle(
                      color: chosen
                          ? Theme.of(context).colorScheme.onPrimary
                          : date.month != month.month
                          ? Theme.of(context).colorScheme.onSurfaceVariant
                                .withValues(alpha: .55)
                          : null,
                    ),
                  ),
                  if (hasEntry || hasHoliday)
                    Positioned(
                      bottom: 2,
                      child: CircleAvatar(
                        radius: 2.5,
                        backgroundColor: chosen
                            ? Theme.of(context).colorScheme.onPrimary
                            : hasHoliday
                            ? Colors.orange
                            : Theme.of(context).colorScheme.primary,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
