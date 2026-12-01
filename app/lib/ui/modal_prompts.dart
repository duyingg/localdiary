import 'package:flutter/material.dart';

import '../core/vault_exception.dart';
import 'interaction_scope.dart';
import 'widgets/owned_modal.dart';

/// Shared lifecycle for owner-bound typed inputs: one route, one in-flight
/// interaction, cancellation and rejection of covered or obsolete callbacks.
/// It returns input only; callers own the commands and their commit boundary.
class ModalPrompts {
  ModalPrompts({required this.context, this.onActivity});
  final BuildContext context;
  final VoidCallback? onActivity;
  final _scope = InteractionScope();
  VoidCallback? _dismiss;

  void invalidate() {
    _scope.invalidate();
    _dismiss?.call();
    _dismiss = null;
  }

  void dispose() {
    invalidate();
    _scope.dispose();
  }

  Future<T?> show<T>(
    bool Function() isCurrent,
    Widget Function(ValueChanged<T?> complete, bool Function() canUse)
    builder, {
    bool asSheet = false,
  }) async {
    if (!context.mounted || ModalRoute.of(context)?.isCurrent != true) {
      return null;
    }
    return _scope.run<T>(
      isCurrent: () => context.mounted && isCurrent(),
      action: (lease) async {
        final modal = OwnedModal<T>();
        final present = asSheet ? modal.show : modal.dialog;
        final dismiss = modal.dismiss;
        _dismiss = dismiss;
        var finished = false;
        try {
          return await lease.wait(
            () => present(context, (dialog, close) {
              final route = ModalRoute.of(dialog)!;
              bool canUse() {
                if (finished || !dialog.mounted || !route.isCurrent) {
                  return false;
                }
                try {
                  lease.ensureCurrent();
                  return true;
                } on InteractionCancelled {
                  return false;
                }
              }

              return builder((value) {
                if (finished) return;
                final accepted = canUse();
                finished = true;
                if (accepted) onActivity?.call();
                close(accepted ? value : null);
              }, canUse);
            }),
          );
        } finally {
          finished = true;
          if (identical(_dismiss, dismiss)) _dismiss = null;
          modal.dismiss();
        }
      },
    );
  }
}
