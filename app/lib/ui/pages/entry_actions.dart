part of '../home_page.dart';

extension _EntryActions on _HomePageState {
  Future<void> _deleteRecord(DiaryEntry entry, HomeSessionToken origin) async {
    if (!origin.isCurrent) return;
    try {
      final command = vault.commandFor(entry);
      if (await _prompts.confirm('删除记录？', '记录会移入加密回收站。', '删除')) {
        await _perform(command.delete, token: origin);
      }
    } catch (error) {
      if (!origin.isCurrent) return;
      _message('$error');
      await _refresh();
    }
  }

  Future<void> _setTask(
    TodoItem item,
    bool done,
    HomeSessionToken origin,
  ) async {
    await _perform(() => vault.setTodo(item, done), token: origin);
  }

  Widget _recordDetail(DiaryEntry? entry, {required HomeSessionToken origin}) {
    if (!origin.isCurrent) return const SizedBox.shrink();
    final verification = _verificationFor(entry);
    return RecordDetail(
      entry: entry,
      access: RecordAccess(
        canManage: entry != null && vault.canManage(entry.id),
        verified:
            entry != null &&
            (vault.canManage(entry.id) || verification?.isVerified == true),
        authorCode: verification?.authorCode,
        spaceName: vault.spaceName,
      ),
      onEdit: entry == null
          ? null
          : () {
              if (origin.isCurrent) _edit(entry: entry);
            },
      onShare: entry == null
          ? null
          : () {
              if (origin.isCurrent) _moveEntry(entry);
            },
      onVerify: verification == null
          ? null
          : () async {
              if (!origin.isCurrent) return;
              await _verifySharedAuthor(verification);
            },
      onSetTask: entry == null
          ? null
          : (index, done) {
              final task = TodoItem.fromEntry(entry)
                  .where((t) => t.lineIndex == index)
                  .firstOrNull;
              if (task != null) _setTask(task, done, origin);
            },
    );
  }
}
