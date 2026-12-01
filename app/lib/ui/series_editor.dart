import 'package:flutter/material.dart';

import '../core/diary_entry.dart';
import '../core/series_document.dart';
import 'series_edit_controller.dart';
import 'record_dialogs.dart';
import 'series_chapter_editor.dart';
import 'widgets/diary_components.dart';

class SeriesEditor extends StatefulWidget {
  const SeriesEditor({
    super.key,
    required this.entry,
    required this.isNew,
    this.restoring = false,
    required this.spaceName,
    this.onActivity,
    required this.onSave,
    required this.onMove,
    required this.onDelete,
  });

  final DiaryEntry entry;
  final bool isNew;
  final bool restoring;
  final String spaceName;
  final VoidCallback? onActivity;
  final Future<void> Function(DiaryEntry) onSave;
  final Future<bool> Function() onMove;
  final Future<void> Function() onDelete;

  @override
  State<SeriesEditor> createState() => SeriesEditorState();
}

class SeriesEditorState extends State<SeriesEditor> {
  late final SeriesEditController editor;
  TextEditingController get title => editor.title;
  TextEditingController get synopsis => editor.synopsis;
  TextEditingController get goal => editor.goal;
  SeriesDocument get document => editor.document;
  bool get saved => editor.saved;
  bool allowPop = false;
  late final dialogs = RecordDialogs(
    context: context,
    onActivity: widget.onActivity,
  );
  bool get _currentRoute =>
      mounted &&
      !allowPop &&
      ModalRoute.of(context)?.isCurrent == true &&
      editor.canStartAction;
  Future<void>? _closing;
  @override
  void initState() {
    super.initState();
    editor = SeriesEditController(
      entry: widget.entry,
      isNew: widget.isNew,
      restoring: widget.restoring,
      onSave: widget.onSave,
      onActivity: widget.onActivity,
    )..addListener(_updated);
  }

  void _updated() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    dialogs.dispose();
    editor.removeListener(_updated);
    editor.dispose();
    super.dispose();
  }

  DiaryEntry get recoverySnapshot => editor.recoverySnapshot;
  bool get recoveryWasPersisted => editor.saved;
  Future<void> flushForLock() {
    dialogs.invalidate();
    FocusManager.instance.primaryFocus?.unfocus();
    return editor.flushForLock();
  }

  void _error(Object error) {
    if (mounted && !editor.locked) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('操作失败：$error')));
    }
  }

  void _pop() {
    if (!mounted ||
        editor.locked ||
        ModalRoute.of(context)?.isCurrent != true ||
        allowPop) {
      return;
    }
    setState(() => allowPop = true);
    Navigator.pop(context);
  }

  Future<void> _finish() async {
    if (_closing != null || !_currentRoute) return;
    dialogs.invalidate();
    final operation = editor.finish();
    _closing = operation;
    try {
      await operation;
      _pop();
    } catch (e) {
      _error(e);
    } finally {
      _closing = null;
    }
  }

  Future<void> _delete() async {
    if (!_currentRoute) return;
    try {
      final confirmed = await dialogs.confirm(
        title: '删除连载？',
        content: '连载和已保存的章节会移入加密回收站。尚未保存的改动会放弃。',
        isCurrent: () => mounted && editor.canStartAction,
      );
      if (!_currentRoute || !confirmed) return;
      FocusManager.instance.primaryFocus?.unfocus();
      await editor.delete(widget.onDelete);
      _pop();
    } catch (e) {
      _error(e);
    }
  }

  Future<void> _share() async {
    if (!_currentRoute) return;
    try {
      if (await editor.share(widget.onMove)) _pop();
    } catch (e) {
      _error(e);
    }
  }

  Future<void> _editChapter([int? index]) async {
    if (!_currentRoute) return;
    try {
      final edit = editor.beginChapter(index);
      final value = await Navigator.push<SeriesChapter>(
        context,
        MaterialPageRoute(
          builder: (_) => SeriesChapterEditor(owner: editor, edit: edit),
        ),
      );
      if (mounted) await editor.finishChapter(edit, value);
    } catch (e) {
      _error(e);
    }
  }

  Future<void> _deleteChapter(SeriesChapter target) async {
    if (!_currentRoute) return;
    final confirmed = await dialogs.confirm(
      title: '删除这篇内容？',
      isCurrent: () => mounted && editor.canStartAction,
    );
    if (!_currentRoute || !confirmed) return;
    try {
      await editor.removeChapter(target);
    } catch (e) {
      _error(e);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (editor.locked) return const Scaffold(body: SizedBox.expand());
    final progress = document.copyWith(goalInput: goal.text).progress;
    return PopScope(
      canPop: allowPop,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _finish();
      },
      child: Scaffold(
        appBar: AppBar(
          leading: IconButton(
            icon: const Icon(Icons.arrow_back_ios_new),
            onPressed: _finish,
          ),
          title: Text(widget.isNew && !saved ? '新建连载' : '编辑连载'),
          actions: [
            if (saved)
              PopupMenuButton<String>(
                tooltip: '连载操作',
                enabled: editor.canStartAction,
                onSelected: (action) {
                  if (action == 'delete') _delete();
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'delete', child: Text('删除连载')),
                ],
              ),
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: FilledButton(onPressed: _finish, child: const Text('完成')),
            ),
          ],
        ),
        floatingActionButton: FloatingActionButton(
          tooltip: '新增内容',
          onPressed: editor.canStartAction ? _editChapter : null,
          child: const Icon(Icons.add),
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(24, 24, 24, 110),
              children: [
                Text('标题', style: Theme.of(context).textTheme.bodyMedium),
                const SizedBox(height: 8),
                TextField(
                  controller: title,
                  readOnly: !editor.acceptsEdits,
                  decoration: const InputDecoration(hintText: '输入连载标题'),
                ),
                const SizedBox(height: 24),
                Text('内容', style: Theme.of(context).textTheme.bodyMedium),
                const SizedBox(height: 8),
                TextField(
                  controller: synopsis,
                  readOnly: !editor.acceptsEdits,
                  minLines: 5,
                  maxLines: null,
                  decoration: const InputDecoration(hintText: '写下简介或创作构想…'),
                ),
                const SizedBox(height: 20),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('手动标记为已完结'),
                  subtitle: const Text('章节数量和目标进度不会自动决定完结状态'),
                  value: document.finished,
                  onChanged: editor.canStartAction ? editor.setFinished : null,
                ),
                const Divider(),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  initialValue: document.goalKind,
                  decoration: const InputDecoration(labelText: '可选目标'),
                  items: const [
                    DropdownMenuItem(value: 'none', child: Text('无目标')),
                    DropdownMenuItem(value: 'chapters', child: Text('内容篇数')),
                    DropdownMenuItem(value: 'words', child: Text('字数')),
                    DropdownMenuItem(value: 'days', child: Text('创作天数')),
                  ],
                  onChanged: !editor.canStartAction
                      ? null
                      : (value) {
                          if (value != null) editor.setGoalKind(value);
                        },
                ),
                if (document.goalKind != 'none') ...[
                  const SizedBox(height: 12),
                  TextField(
                    controller: goal,
                    readOnly: !editor.acceptsEdits,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: switch (document.goalKind) {
                        'words' => '目标字数',
                        'days' => '目标天数',
                        _ => '目标篇数',
                      },
                    ),
                  ),
                ],
                if (progress != null) ...[
                  const SizedBox(height: 16),
                  LinearProgressIndicator(value: progress, minHeight: 6),
                  const SizedBox(height: 6),
                  Text('目标进度 ${(progress * 100).round()}% · 完结由你决定'),
                ],
                const SizedBox(height: 22),
                Text(
                  '更新 ${document.updatedDays} 天 · '
                  '${document.chapters.length} 篇内容 · ${document.wordCount} 字',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                const SizedBox(height: 14),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.lock_outline),
                  title: Text('逐篇授权'),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(widget.spaceName),
                      const Icon(Icons.chevron_right),
                    ],
                  ),
                  onTap: saved && editor.canStartAction ? _share : null,
                ),
                const Divider(),
                const SizedBox(height: 18),
                Text('内容', style: Theme.of(context).textTheme.titleLarge),
                const SizedBox(height: 8),
                if (document.chapters.isEmpty)
                  const DiaryEmptyState(title: '还没有内容', message: '点击加号开始写第一篇。'),
                for (var i = 0; i < document.chapters.length; i++)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(document.chapters[i].title),
                    subtitle: Text(
                      document.chapters[i].body,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    onTap: () => _editChapter(i),
                    trailing: IconButton(
                      tooltip: '删除内容',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () => _deleteChapter(document.chapters[i]),
                    ),
                  ),
                const SizedBox(height: 8),
                Text(
                  editor.saveStatus,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
