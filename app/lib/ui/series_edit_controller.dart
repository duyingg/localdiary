import 'dart:async';

import 'package:flutter/widgets.dart';

import '../core/diary_entry.dart';
import '../core/draft_saver.dart';
import '../core/series_document.dart';
import '../core/vault_exception.dart';

/// A child edit belongs to one parent draft, not to a Navigator result/index.
/// Its creation time is fixed even when an unfinished chapter autosaves.
class ChapterEdit {
  ChapterEdit._(this.index, this.initial, this.createdAt);
  final int? index;
  final SeriesChapter? initial;
  final String createdAt;
  SeriesChapter? _value;
  bool _changed = false;
}

/// Owns the entire series draft, child edit and terminal actions. Widgets own
/// navigation/confirmation; no dialog is awaited by the privacy-lock flush.
class SeriesEditController extends ChangeNotifier {
  SeriesEditController({
    required DiaryEntry entry,
    required bool isNew,
    bool restoring = false,
    required Future<void> Function(DiaryEntry) onSave,
    this.onActivity,
    DateTime Function()? now,
  }) : _entry = entry,
       _document = SeriesDocument.parse(entry.body),
       _now = now ?? DateTime.now {
    title = TextEditingController(text: entry.title);
    synopsis = TextEditingController(text: _document.synopsis);
    goal = TextEditingController(text: _document.goalInput);
    _text = (title.text, synopsis.text, goal.text);
    saver = DraftSaver<DiaryEntry>(
      previouslySaved: !isNew,
      dirty: restoring,
      snapshot: _saveSnapshot,
      write: onSave,
      onSaved: (entry) => _entry = entry,
      onChanged: _notify,
    );
    title.addListener(_textChanged);
    synopsis.addListener(_textChanged);
    goal.addListener(_textChanged);
  }
  final VoidCallback? onActivity;
  final DateTime Function() _now;
  DiaryEntry _entry;
  SeriesDocument _document;
  late final TextEditingController title, synopsis, goal;
  late final DraftSaver<DiaryEntry> saver;
  late (String, String, String) _text;
  ChapterEdit? _chapter;
  bool _disposed = false, _locked = false, _finished = false;
  bool _deleting = false, _sharing = false;
  Future<void>? _finishing, _deletion;
  bool get saved => saver.hasPersisted;
  bool get locked => _locked;
  bool get finished => _finished;
  bool get acceptsEdits =>
      !_disposed && !_locked && !_finished && !_deleting && !_sharing;
  bool get canStartAction =>
      acceptsEdits && _chapter == null && _finishing == null;
  SeriesDocument get document => _document;
  String get saveStatus => switch (saver.phase) {
    DraftSavePhase.saved => saved ? '已保存' : '尚未填写',
    DraftSavePhase.waiting => '等待保存…',
    DraftSavePhase.saving => '保存中…',
    DraftSavePhase.failed => '保存失败：${saver.error}',
  };
  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _changed() {
    if (!acceptsEdits) return;
    onActivity?.call();
    saver.changed();
  }

  void _textChanged() {
    if (!acceptsEdits) return;
    final next = (title.text, synopsis.text, goal.text);
    if (next == _text) {
      onActivity?.call();
      return;
    }
    _text = next;
    _changed();
  }

  void setFinished(bool value) {
    if (!canStartAction) return;
    _document = _document.copyWith(finished: value);
    _changed();
  }

  void setGoalKind(String value) {
    if (!canStartAction) return;
    _document = _document.copyWith(
      goalKind: value,
      goalInput: value == 'none' ? '' : goal.text,
    );
    if (value == 'none') goal.clear();
    _changed();
  }

  ChapterEdit beginChapter([int? index]) {
    if (!canStartAction) throw VaultException('当前编辑正在结束');
    if (title.text.trim().isEmpty) throw VaultException('请先填写连载标题');
    final initial = index == null ? null : _document.chapters[index];
    return _chapter = ChapterEdit._(
      index,
      initial,
      initial?.createdAt ?? _now().toIso8601String(),
    );
  }

  void updateChapter(ChapterEdit edit, SeriesChapter? value) {
    if (!acceptsEdits || !identical(_chapter, edit)) return;
    if (_sameChapter(value, edit._value ?? edit.initial)) {
      onActivity?.call();
      return;
    }
    edit._value = value;
    edit._changed = true;
    _changed();
  }

  bool _sameChapter(SeriesChapter? a, SeriesChapter? b) =>
      identical(a, b) ||
      (a != null &&
          b != null &&
          a.title == b.title &&
          a.body == b.body &&
          a.createdAt == b.createdAt);

  Future<void> finishChapter(ChapterEdit edit, SeriesChapter? result) async {
    if (!acceptsEdits || !identical(_chapter, edit)) return;
    if (!edit._changed &&
        (result == null || _sameChapter(result, edit.initial))) {
      _chapter = null;
      _notify();
      return;
    }
    // A route closed without a result must not erase an autosaved child draft.
    final value = result ?? edit._value;
    final chapters = List<SeriesChapter>.of(_document.chapters);
    if (value != null) {
      if (edit.index == null) {
        chapters.add(value);
      } else {
        chapters[edit.index!] = value;
      }
    }
    _document = _document.copyWith(chapters: chapters);
    _chapter = null;
    _changed();
    await saver.flush();
  }

  Future<void> removeChapter(SeriesChapter target) async {
    if (!canStartAction) return;
    final index = _document.chapters.indexWhere(
      (chapter) => identical(chapter, target),
    );
    if (index < 0) return;
    final chapters = List<SeriesChapter>.of(_document.chapters)
      ..removeAt(index);
    _document = _document.copyWith(chapters: chapters);
    _changed();
    await saver.flush();
  }

  bool get _hasContent =>
      title.text.trim().isNotEmpty ||
      synopsis.text.trim().isNotEmpty ||
      _document.chapters.isNotEmpty ||
      _chapter?._value != null ||
      _document.finished ||
      _document.goalKind != 'none';
  DiaryEntry? _saveSnapshot() {
    if (!saved && !_hasContent) return null;
    if (title.text.trim().isEmpty) throw VaultException('请填写连载标题');
    _document.copyWith(goalInput: goal.text).validateGoalForSave();
    return recoverySnapshot;
  }

  DiaryEntry get recoverySnapshot {
    final chapters = List<SeriesChapter>.of(_document.chapters);
    final pending = _chapter?._value;
    if (pending != null) {
      final index = _chapter!.index;
      if (index == null) {
        chapters.add(pending);
      } else {
        chapters[index] = pending;
      }
    }
    return DiaryEntry(
      id: _entry.id,
      type: '连载',
      title: title.text.trim(),
      body: _document
          .copyWith(
            chapters: chapters,
            synopsis: synopsis.text,
            goalInput: goal.text,
          )
          .encode(),
      tags: _entry.tags,
      date: _now().toIso8601String(),
      pinned: _entry.pinned,
      mood: _entry.mood,
      completed: _entry.completed,
      images: _entry.images,
    );
  }

  Future<void> flushForLock() async {
    if (_disposed) return;
    _locked = true;
    _notify();
    if (_finished) return;
    if (!_deleting &&
        saver.dirty &&
        title.text.trim().isEmpty &&
        (saved || _hasContent)) {
      title.text = '未命名连载';
      saver.changed();
    }
    await saver.flush();
  }

  Future<void> finish() {
    if (_finished) return Future.value();
    if (_finishing != null) return _finishing!;
    if (!canStartAction) return Future.error(VaultException('当前编辑正在结束'));
    final done = Completer<void>();
    _finishing = done.future;
    saver.flush().then(
      (_) {
        _finished = true;
        _notify();
        done.complete();
      },
      onError: (Object error, StackTrace stack) {
        _finishing = null;
        _notify();
        done.completeError(error, stack);
      },
    );
    return done.future;
  }

  /// Confirmation happens in the widget before this method. Discard pending
  /// unsaved changes only after deletion acknowledges its file commit.
  Future<void> delete(Future<void> Function() commit) {
    if (_deletion != null) return _deletion!;
    if (!canStartAction) return Future.error(VaultException('当前编辑正在结束'));
    _deleting = true;
    _notify();
    final done = Completer<void>();
    _deletion = done.future;
    saver
        .discardAfter(commit)
        .then(
          (_) {
            _finished = true;
            _deleting = false;
            _notify();
            done.complete();
          },
          onError: (Object error, StackTrace stack) {
            _deleting = false;
            _deletion = null;
            _notify();
            done.completeError(error, stack);
          },
        );
    return done.future;
  }

  Future<bool> share(Future<bool> Function() action) async {
    if (!canStartAction) return false;
    _sharing = true;
    _notify();
    try {
      await saver.flush();
      if (_locked || _disposed) return false;
      final applied = await action();
      if (applied) {
        _finished = true;
        saver.dispose();
      }
      return applied;
    } finally {
      _sharing = false;
      _notify();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    saver.dispose();
    title.dispose();
    synopsis.dispose();
    goal.dispose();
    super.dispose();
  }
}
