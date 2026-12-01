import 'package:flutter/material.dart';

import '../../core/diary_entry.dart';
import '../trash_controller.dart';
import '../widgets/diary_components.dart';

class TrashPage extends StatefulWidget {
  const TrashPage({
    super.key,
    required this.entries,
    required this.manageable,
    required this.session,
    required this.onBack,
    required this.onApply,
  });
  final List<DiaryEntry> entries;
  final Set<String> manageable;
  final Widget session;
  final VoidCallback onBack;
  final Future<TrashResult> Function(TrashRequest) onApply;
  @override
  State<TrashPage> createState() => _TrashPageState();
}

class _TrashPageState extends State<TrashPage> {
  final state = TrashController();
  @override
  void initState() {
    super.initState();
    state.update(widget.entries, widget.manageable);
  }

  @override
  void didUpdateWidget(covariant TrashPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    state.update(widget.entries, widget.manageable);
  }

  @override
  void dispose() {
    state.dispose();
    super.dispose();
  }

  void _apply(TrashOperation operation, [DiaryEntry? entry]) {
    state.execute(operation, widget.onApply, single: entry);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: state,
    builder: (context, _) => Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(24, 12, 24, 30),
            children: [
              Row(
                children: [
                  TextButton.icon(
                    onPressed: widget.onBack,
                    icon: const Icon(Icons.arrow_back),
                    label: const Text('设置'),
                  ),
                  const Spacer(),
                  widget.session,
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: state.busy || !state.canSelect
                        ? null
                        : state.toggleSelection,
                    child: Text(state.selecting ? '取消选择' : '选择'),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text('回收站', style: Theme.of(context).textTheme.headlineMedium),
              const SizedBox(height: 8),
              Text(
                '显示当前空间可访问的已删除记录；共享记录不能恢复或删除。',
                style: Theme.of(context).textTheme.bodyMedium,
              ),
              const SizedBox(height: 26),
              if (state.busy) const Text('正在处理回收站操作…'),
              if (state.report != null)
                Semantics(
                  liveRegion: true,
                  child: Card(
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(state.report!.message),
                    ),
                  ),
                ),
              if (state.selecting && state.canSelect)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Checkbox(
                    value: state.allSelected,
                    onChanged: state.busy ? null : (_) => state.toggleAll(),
                  ),
                  title: const Text('全选'),
                  onTap: state.busy ? null : state.toggleAll,
                ),
              if (widget.entries.isEmpty)
                const DiaryEmptyState(
                  title: '回收站为空',
                  message: '删除的记录会暂时保存在这里。',
                ),
              for (final entry in widget.entries) ...[
                const Divider(height: 1),
                Row(
                  children: [
                    if (state.selecting)
                      Checkbox(
                        value: state.isSelected(entry.id),
                        onChanged: state.busy || !state.canManage(entry.id)
                            ? null
                            : (_) => state.toggle(entry.id),
                      ),
                    Expanded(
                      child: DiaryEntryTile(
                        entry: entry,
                        onTap: state.busy || !state.canManage(entry.id)
                            ? null
                            : state.selecting
                            ? () => state.toggle(entry.id)
                            : () => _apply(TrashOperation.restore, entry),
                        trailing: !state.canManage(entry.id)
                            ? const Text('只读')
                            : state.selecting
                            ? const SizedBox.shrink()
                            : PopupMenuButton<TrashOperation>(
                                tooltip: '回收站操作',
                                enabled: !state.busy,
                                icon: const Icon(Icons.more_horiz),
                                onSelected: (operation) =>
                                    _apply(operation, entry),
                                itemBuilder: (_) => const [
                                  PopupMenuItem(
                                    value: TrashOperation.restore,
                                    child: Text('恢复记录'),
                                  ),
                                  PopupMenuItem(
                                    value: TrashOperation.purge,
                                    child: Text('彻底删除'),
                                  ),
                                ],
                              ),
                      ),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
        if (state.selecting)
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
              child: Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: state.busy || state.selectedCount == 0
                          ? null
                          : () => _apply(TrashOperation.restore),
                      icon: const Icon(Icons.restore),
                      label: Text('恢复 (${state.selectedCount})'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: state.busy || state.selectedCount == 0
                          ? null
                          : () => _apply(TrashOperation.purge),
                      icon: const Icon(Icons.delete_forever_outlined),
                      label: Text('永久删除 (${state.selectedCount})'),
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    ),
  );
}
