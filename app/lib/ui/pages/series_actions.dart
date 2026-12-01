part of '../home_page.dart';

extension _SeriesActions on _HomePageState {
  Future<void> _createSeries() async {
    final entry = DiaryEntry(
      id: vault.newId(),

      type: '连载',
      title: '',
      body: SeriesDocument(
        synopsis: '',
        chapters: const [],
        startedAt: DateTime.now().toIso8601String(),
      ).encode(),
      tags: '',
      date: DateTime.now().toIso8601String(),
      pinned: false,
    );
    await _openSeries(entry, isNew: true);
  }

  Future<void> _openSeries(
    DiaryEntry entry, {
    bool isNew = false,
    RecoveredEdit? recovery,
  }) async {
    final recovering = recovery != null;
    isNew = recovery == null ? isNew : !recovery.draft.persisted;
    if (!isNew && !recovering && !vault.canManage(entry.id)) {
      await _openSharedReader(entry);
      return;
    }
    var current = entry;
    final key = GlobalKey<SeriesEditorState>();
    if (controller.hasEditor) return;
    final EditTarget target;
    try {
      target =
          recovery?.target ??
          (isNew ? EditTarget.fresh(entry.id) : vault.targetFor(entry));
    } on EditConflict {
      _message('记录已变化，正在刷新列表，请稍后重新打开。');
      await controller.refresh();
      return;
    }
    if (!mounted) return;
    final binding = controller.attachEditor(
      target: target,
      flush: () async {
        await key.currentState?.flushForLock();
      },
      snapshot: () {
        final editor = key.currentState;
        return editor == null
            ? null
            : EditorDraft(editor.recoverySnapshot, editor.recoveryWasPersisted);
      },
      checkpointId: recovery?.checkpointId,
    );
    try {
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => SeriesEditor(
            key: key,
            entry: entry,
            isNew: isNew,
            restoring: recovering,
            spaceName: vault.spaceName,
            onActivity: _activity,
            onSave: (updated) async {
              await binding.save(updated);
              current = updated;
            },
            onMove: () async {
              if (!binding.isCurrent) return false;
              return _moveEntry(current);
            },
            onDelete: () => binding.delete(current.id),
          ),
        ),
      );
    } finally {
      binding.release();
    }
    await binding.refreshView();
  }
}
