import 'package:flutter/material.dart';

import '../core/entry_catalog.dart';
import '../platform/device_calendar.dart';
import 'modal_prompts.dart';
import 'widgets/diary_components.dart';
import 'widgets/selection_sheets.dart';

enum SessionChoice { public, anotherPassword }

/// One non-credential selection at a time. A sheet returns input only; the
/// caller retains the original session and owns any command that follows.
class SelectionPrompts {
  SelectionPrompts({required this.context, required this.onActivity});
  final BuildContext context;
  final VoidCallback onActivity;
  late final _modals = ModalPrompts(context: context, onActivity: onActivity);
  void invalidate() => _modals.invalidate();
  void dispose() => _modals.dispose();
  Future<T?> _show<T>(
    bool Function() isCurrent,
    Widget Function(ValueChanged<T?> complete, bool Function() canUse) builder,
  ) => _modals.show<T>(isCurrent, builder, asSheet: true);

  Future<T?> _choose<T>(
    String title,
    List<(T, String, IconData?)> options, {
    required bool Function() isCurrent,
    T? selected,
    String? subtitle,
  }) => _show<T>(
    isCurrent,
    (complete, _) => SheetPanel(
      title: Text(title),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (subtitle != null) Text(subtitle),
          for (final option in options)
            ListTile(
              leading: option.$3 == null ? null : Icon(option.$3),
              title: Text(option.$2),
              trailing: selected == option.$1 ? const Icon(Icons.check) : null,
              onTap: () => complete(option.$1),
            ),
        ],
      ),
      actions: const [],
    ),
  );

  Future<SessionChoice?> session({required bool Function() isCurrent}) =>
      _choose('当前会话', const [
        (SessionChoice.public, '返回日常会话', Icons.lock_outline),
        (SessionChoice.anotherPassword, '使用其他密码', Icons.key_outlined),
      ], isCurrent: isCurrent);

  Future<RecordKind?> recordKind({required bool Function() isCurrent}) =>
      _choose('新建记录', const [
        (RecordKind.diary, '日记', Icons.auto_stories_outlined),
        (RecordKind.note, '便签', Icons.sticky_note_2_outlined),
        (RecordKind.memo, '待办清单', Icons.check_circle_outline),
      ], isCurrent: isCurrent);

  Future<String?> name(String name, {required bool Function() isCurrent}) =>
      _show<String>(
        isCurrent,
        (complete, canUse) => NameEditorSheet(
          name: name,
          complete: complete,
          canUse: canUse,
          onActivity: onActivity,
        ),
      );

  Future<bool?> appearance(bool dark, {required bool Function() isCurrent}) =>
      _choose(
        '外观与皮肤',
        const [(false, '浅色', null), (true, '深色', null)],
        isCurrent: isCurrent,
        selected: dark,
      );

  Future<int?> idle(
    String name,
    int minutes, {
    required bool Function() isCurrent,
  }) => _choose(
    '自动锁定',
    const [
      (1, '1 分钟', null),
      (5, '5 分钟', null),
      (15, '15 分钟', null),
      (30, '30 分钟', null),
    ],
    isCurrent: isCurrent,
    selected: minutes,
    subtitle: '仅设置 $name 的闲置时间',
  );

  Future<void> code(
    String value, {
    required bool author,
    required bool Function() isCurrent,
  }) async {
    await _show<void>(
      isCurrent,
      (_, _) => SheetPanel(
        title: Text(author ? '我的来源验证代码' : '我的共享码'),
        content: SelectableText(value),
        actions: const [],
      ),
    );
  }

  Future<bool> clearHolidays({required bool Function() isCurrent}) async =>
      await _show<bool>(
        isCurrent,
        (complete, _) => SheetPanel(
          title: const Text('清除当前空间导入的节日？'),
          actions: [
            TextButton(
              onPressed: () => complete(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => complete(true),
              child: const Text('清除'),
            ),
          ],
        ),
      ) ??
      false;

  Future<Set<int>?> calendars(
    List<DeviceCalendarSource> sources,
    Iterable<int> selected, {
    required bool Function() isCurrent,
  }) {
    final frozenSources = List<DeviceCalendarSource>.unmodifiable(sources);
    final frozenSelection = Set<int>.unmodifiable(selected);
    return _show<Set<int>>(
      isCurrent,
      (complete, canUse) => CalendarSelectionSheet(
        sources: frozenSources,
        selected: frozenSelection,
        complete: complete,
        canUse: canUse,
        onActivity: onActivity,
      ),
    );
  }
}
