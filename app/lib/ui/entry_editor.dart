import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../core/diary_entry.dart';
import 'image_picker.dart';
import 'entry_edit_controller.dart';
import 'record_dialogs.dart';
import 'widgets/diary_image_view.dart';

class EntryEditor extends StatefulWidget {
  final DiaryEntry? initial;
  final String? initialType;
  final DateTime? initialDate;
  final String spaceName;
  final String id;
  final bool restoredAfterFailedSave;
  final bool recoveryWasPersisted;
  final Future<void> Function(DiaryEntry) onAutosave;
  final VoidCallback? onActivity;
  final Future<void> Function(bool)? onFilePickerChanged;
  final Future<Uint8List?> Function() imagePicker;
  const EntryEditor({
    super.key,
    required this.initial,
    this.initialType,
    this.initialDate,
    this.spaceName = '当前空间',
    required this.id,
    this.restoredAfterFailedSave = false,
    this.recoveryWasPersisted = false,
    required this.onAutosave,
    this.onActivity,
    this.onFilePickerChanged,
    this.imagePicker = pickImageFile,
  });
  @override
  State<EntryEditor> createState() => EntryEditorState();
}

class EntryEditorState extends State<EntryEditor> {
  late final EntryEditController editor;
  bool allowPop = false;
  Future<void>? _closingRoute;
  late final dialogs = RecordDialogs(
    context: context,
    onActivity: widget.onActivity,
  );
  bool get _canEdit => mounted && !allowPop && editor.canStartAction;
  bool get _currentRoute =>
      _canEdit && ModalRoute.of(context)?.isCurrent == true;

  @override
  void initState() {
    super.initState();
    editor = EntryEditController(
      id: widget.id,
      initial: widget.initial,
      initialType: widget.initialType,
      initialDate: widget.initialDate,
      restoring: widget.restoredAfterFailedSave,
      recoveryWasPersisted: widget.recoveryWasPersisted,
      onSave: widget.onAutosave,
      onActivity: widget.onActivity,
      onFilePickerChanged: widget.onFilePickerChanged,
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
  bool get recoveryWasPersisted => editor.hasPersisted;

  Future<void> _pickImage() async {
    if (!_currentRoute) return;
    try {
      await editor.pickImage(widget.imagePicker);
    } catch (error) {
      if (mounted && _currentRoute) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('图片导入失败：$error')));
      }
    }
  }

  Future<void> flushAndClose({bool force = false}) async {
    if (!mounted ||
        allowPop ||
        (!force && ModalRoute.of(context)?.isCurrent != true)) {
      return;
    }
    dialogs.invalidate();
    // Even when route closing already exists, force upgrades the controller's
    // barrier and cancels its pending image input immediately.
    final ready = editor.finish(force: force);
    final operation = _closingRoute ??= _closeAfter(ready);
    try {
      await operation;
    } catch (error) {
      if (force) rethrow;
      if (mounted && !editor.privacyMasked) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('保存失败：$error')));
      }
    } finally {
      if (identical(_closingRoute, operation)) _closingRoute = null;
    }
  }

  Future<void> _closeAfter(Future<void> ready) async {
    final route = ModalRoute.of(context)!;
    final navigator = route.navigator!;
    await ready;
    if (!mounted) return;
    setState(() => allowPop = true);
    final result = editor.hasPersisted ? editor.recoverySnapshot : null;
    if (route.isCurrent) {
      navigator.pop(result);
    } else if (route.isActive) {
      navigator.removeRoute(route, result);
    }
  }

  Future<void> _editTask([int? index, String? expected]) async {
    if (!_currentRoute || (expected != null && editor.body.text != expected)) {
      return;
    }
    final input = editor.beginTask(index);
    if (input == null) return;
    final result = await dialogs.checklistItem(
      input.initial,
      isCurrent: () => _canEdit,
    );
    if (!mounted || !_currentRoute || result == null) return;
    if (!editor.applyTask(input, result)) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('清单已改变，请重新编辑')));
    }
  }

  Future<void> _pickDate() async {
    if (!_currentRoute) return;
    final before = editor.date;
    final day = await dialogs.date(before, isCurrent: () => _canEdit);
    if (_currentRoute && day != null) editor.selectDate(day, expected: before);
  }

  @override
  Widget build(BuildContext context) {
    final isTodo = editor.type == '备忘录';
    final taskSource = editor.body.text;
    final lines = taskSource.isEmpty ? <String>[] : taskSource.split('\n');
    final color = Theme.of(context).colorScheme;
    return PopScope(
      canPop: allowPop,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) flushAndClose();
      },
      child: editor.privacyMasked
          ? ColoredBox(color: Theme.of(context).scaffoldBackgroundColor)
          : Scaffold(
              appBar: AppBar(
                leading: IconButton(
                  icon: const Icon(Icons.arrow_back_ios_new),
                  onPressed: flushAndClose,
                ),
                title: Text(
                  '${widget.initial == null ? '新建' : '编辑'}${isTodo ? '待办' : editor.type}',
                ),
                actions: [
                  Padding(
                    padding: const EdgeInsets.only(right: 16),
                    child: FilledButton(
                      onPressed: flushAndClose,
                      child: const Text('完成'),
                    ),
                  ),
                ],
              ),
              body: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(24, 24, 24, 80),
                    children: [
                      Text('标题', style: Theme.of(context).textTheme.bodyMedium),
                      const SizedBox(height: 8),
                      TextField(
                        controller: editor.title,
                        readOnly: !editor.acceptsText,
                        decoration: const InputDecoration(
                          hintText: '输入标题',
                          suffixIcon: Icon(Icons.edit_outlined),
                        ),
                      ),
                      const SizedBox(height: 24),
                      if (isTodo) ...[
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.calendar_month_outlined),
                          title: const Text('日期'),
                          subtitle: Text(
                            '${editor.date.month}月${editor.date.day}日',
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: _pickDate,
                        ),
                        const Divider(),
                        const SizedBox(height: 14),
                        Text(
                          '清单',
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                        for (final task in lines.asMap().entries)
                          if (task.value.startsWith('- [ ] ') ||
                              task.value.startsWith('- [x] '))
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: Checkbox(
                                value: task.value.startsWith('- [x] '),
                                onChanged: (_) => (_currentRoute
                                    ? editor.toggleTask(task.key, taskSource)
                                    : null),
                              ),
                              title: Text(
                                task.value.substring(6),
                                style: TextStyle(
                                  decoration: task.value.startsWith('- [x] ')
                                      ? TextDecoration.lineThrough
                                      : null,
                                ),
                              ),
                              onTap: () => _editTask(task.key, taskSource),
                              trailing: IconButton(
                                tooltip: '删除清单项',
                                icon: const Icon(Icons.close),
                                onPressed: () => (_currentRoute
                                    ? editor.removeTask(task.key, taskSource)
                                    : null),
                              ),
                            ),
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.add_circle, color: color.primary),
                          title: const Text('添加清单项'),
                          onTap: () => _editTask(),
                        ),
                      ] else ...[
                        Text(
                          '内容',
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          controller: editor.body,
                          readOnly: !editor.acceptsText,
                          minLines: 5,
                          maxLines: null,
                          decoration: const InputDecoration(hintText: '写下内容…'),
                        ),
                      ],
                      const SizedBox(height: 22),
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text('当前空间'),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [Text(widget.spaceName)],
                        ),
                        onTap: null,
                      ),
                      const SizedBox(height: 16),
                      ExpansionTile(
                        tilePadding: EdgeInsets.zero,
                        title: const Text('更多选项'),
                        children: [
                          if (!isTodo)
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              leading: const Icon(
                                Icons.calendar_month_outlined,
                              ),
                              title: const Text('记录日期'),
                              subtitle: Text(
                                '${editor.date.year}年${editor.date.month}月${editor.date.day}日',
                              ),
                              trailing: const Icon(Icons.chevron_right),
                              onTap: _pickDate,
                            ),
                          DropdownButtonFormField<String>(
                            initialValue: editor.type,
                            decoration: const InputDecoration(
                              labelText: '记录类型',
                            ),
                            items: ['日记', '便签', '备忘录']
                                .map(
                                  (value) => DropdownMenuItem(
                                    value: value,
                                    child: Text(value == '备忘录' ? '待办' : value),
                                  ),
                                )
                                .toList(),
                            onChanged: (value) {
                              if (_currentRoute && value != null) {
                                editor.setType(value);
                              }
                            },
                          ),
                          const SizedBox(height: 12),
                          if (isTodo) ...[
                            TextField(
                              controller: editor.body,
                              readOnly: !editor.acceptsText,
                              minLines: 3,
                              maxLines: null,
                              decoration: const InputDecoration(
                                labelText: '清单和说明（原始文本）',
                              ),
                            ),
                            const SizedBox(height: 12),
                          ],
                          TextField(
                            controller: editor.tags,
                            readOnly: !editor.acceptsText,
                            decoration: const InputDecoration(
                              labelText: '标签（逗号分隔）',
                            ),
                          ),
                          SwitchListTile(
                            title: const Text('置顶'),
                            value: editor.pinned,
                            onChanged: (value) {
                              if (!_currentRoute) return;
                              editor.setPinned(value);
                            },
                          ),
                          if (editor.type == '日记')
                            Wrap(
                              spacing: 8,
                              children: [
                                for (final option in [
                                  '平静',
                                  '开心',
                                  '疲惫',
                                  '焦虑',
                                  '难过',
                                ])
                                  ChoiceChip(
                                    label: Text(option),
                                    selected: editor.mood == option,
                                    onSelected: (selected) {
                                      if (!_currentRoute) return;
                                      editor.setMood(selected ? option : '');
                                    },
                                  ),
                              ],
                            ),
                          if (isTodo)
                            SwitchListTile(
                              title: const Text('已完成'),
                              value: editor.completed,
                              onChanged: (value) {
                                if (!_currentRoute) return;
                                editor.setCompleted(value);
                              },
                            ),
                          TextButton.icon(
                            onPressed: editor.imageBusy ? null : _pickImage,
                            icon: const Icon(
                              Icons.add_photo_alternate_outlined,
                            ),
                            label: Text(editor.imageBusy ? '图片处理中…' : '添加图片'),
                          ),
                          for (final photo in editor.images)
                            ListTile(
                              title: DiaryImageView(photo: photo, height: 120),
                              trailing: IconButton(
                                icon: const Icon(Icons.delete_outline),
                                onPressed: () {
                                  if (!_currentRoute) return;
                                  editor.removeImage(photo.id);
                                },
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 20),
                      Text(
                        editor.saveStatus,
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      if (widget.initial != null) ...[
                        const Divider(),
                        Text(
                          '记录日期  ${editor.date.year}年${editor.date.month}月${editor.date.day}日',
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
    );
  }
}
