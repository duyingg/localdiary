import 'package:flutter/material.dart';

import 'modal_prompts.dart';
import 'widgets/record_dialog_forms.dart';

/// Input belongs to one mounted owner and one modal route. No storage command
/// lives here; callers recheck their draft/session after an accepted result.
class RecordDialogs {
  RecordDialogs({required this.context, this.onActivity});
  final BuildContext context;
  final VoidCallback? onActivity;
  late final _modals = ModalPrompts(context: context, onActivity: onActivity);
  void invalidate() => _modals.invalidate();
  void dispose() => _modals.dispose();
  Future<T?> _show<T>(
    bool Function() isCurrent,
    Widget Function(ValueChanged<T?> complete, bool Function() canUse) builder,
  ) => _modals.show<T>(isCurrent, builder, asSheet: false);

  Future<DateTime?> date(
    DateTime initial, {
    required bool Function() isCurrent,
  }) => _show<DateTime>(
    isCurrent,
    (complete, canUse) => RecordDateDialog(
      initial: initial,
      complete: complete,
      canUse: canUse,
      onActivity: onActivity,
    ),
  );

  Future<String?> checklistItem(
    String? initial, {
    required bool Function() isCurrent,
  }) => _show<String>(
    isCurrent,
    (complete, canUse) => ChecklistItemDialog(
      initial: initial,
      complete: complete,
      canUse: canUse,
      onActivity: onActivity,
    ),
  );

  Future<bool> confirm({
    required String title,
    String? content,
    required bool Function() isCurrent,
  }) async =>
      await _show<bool>(
        isCurrent,
        (complete, _) => AlertDialog(
          title: Text(title),
          content: content == null ? null : Text(content),
          actions: [
            TextButton(
              onPressed: () => complete(false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => complete(true),
              child: const Text('删除'),
            ),
          ],
        ),
      ) ==
      true;
}
