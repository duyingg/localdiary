part of '../home_page.dart';

extension _TrashActions on _HomePageState {
  Widget _trash() {
    final origin = controller.capture();
    return TrashPage(
      key: ValueKey(('trash', sessionVersion)),
      entries: trash,
      manageable: {
        for (final entry in trash)
          if (vault.canManage(entry.id)) entry.id,
      },
      session: _sessionPill(),
      onBack: () {
        if (origin.isCurrent) settings.show(SettingsSection.root);
      },
      onApply: (request) => _changeTrash(request, origin),
    );
  }

  Future<TrashResult> _changeTrash(
    TrashRequest request,
    HomeSessionToken origin,
  ) async {
    final completed = <String>[];
    Object? failure;
    bool current() => mounted && request.isCurrent && origin.isCurrent;
    if (!current()) return TrashResult(cancelled: true);
    final purge = request.operation == TrashOperation.purge;
    try {
      // Bind every selected version before showing the confirmation. A later
      // restore/delete/reuse must not retarget this user's intent.
      final commands = request.entries.map(vault.commandFor).toList();
      final confirmed = await _prompts.confirm(
        purge ? '彻底删除 ${commands.length} 条记录？' : '恢复 ${commands.length} 条记录？',
        purge ? '旧备份和系统快照可能仍保留历史密文。' : '恢复后记录会回到原来的空间。',
        purge ? '彻底删除' : '恢复',
      );
      if (!confirmed || !current()) return TrashResult(cancelled: true);
      for (final command in commands) {
        if (!current()) break;
        await origin.commit((_) => purge ? command.purge() : command.restore());
        completed.add(command.id);
      }
    } catch (error) {
      failure = error;
    }
    final cancelled = !current();
    final result = TrashResult(
      completed: completed,
      error: failure,
      cancelled: cancelled,
    );
    if (!cancelled) {
      // Successful refresh leaves the report in the page, clear of its retry
      // buttons. A failed read can dispose the page; retain the count there too.
      await _refresh(afterCommit: completed.isNotEmpty);
      if (mounted &&
          origin.isCurrent &&
          controller.view.phase == HomePhase.failed) {
        _message(
          TrashReport(
            request.operation,
            request.entries.length,
            result,
          ).message,
        );
      }
    }
    return result;
  }
}
