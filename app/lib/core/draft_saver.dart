import 'dart:async';

import 'vault_exception.dart';

enum DraftSavePhase { saved, waiting, saving, failed }

/// Serializes writes of immutable snapshots and coalesces intermediate edits.
/// A flush completes only when the latest revision has been acknowledged.
class DraftSaver<T extends Object> {
  DraftSaver({
    required T? Function() snapshot,
    required Future<void> Function(T) write,
    required bool previouslySaved,
    bool dirty = false,
    this.delay = const Duration(milliseconds: 700),
    this.onChanged,
    this.onSaved,
  }) : _readDraft = snapshot,
       _commitDraft = write,
       _persisted = previouslySaved,
       _revision = dirty ? 1 : 0;

  final T? Function() _readDraft;
  final Future<void> Function(T) _commitDraft;
  final Duration delay;
  final void Function()? onChanged;
  final void Function(T)? onSaved;
  int _revision;
  int _savedRevision = 0;
  bool _persisted;
  bool _closed = false;
  Timer? _timer;
  Future<void>? _writing;
  Future<void>? _flushing;
  Future<void>? _terminal;
  bool _discarded = false;
  Object? _error;

  bool get dirty => !_discarded && _revision != _savedRevision;
  bool get hasPersisted => _persisted;
  Object? get error => _error;
  DraftSavePhase get phase => _error != null
      ? DraftSavePhase.failed
      : _writing != null
      ? DraftSavePhase.saving
      : dirty
      ? DraftSavePhase.waiting
      : DraftSavePhase.saved;

  void _ensureOpen() {
    if (_closed) throw VaultException('编辑保存会话已经关闭');
  }

  void _notify() {
    if (!_closed) onChanged?.call();
  }

  void changed() {
    _ensureOpen();
    if (_terminal != null) throw VaultException('正在结束编辑，请稍候');
    _revision++;
    _error = null;
    _timer?.cancel();
    _timer = Timer(delay, () {
      _timer = null;
      unawaited(_save().catchError((Object _) {}));
    });
    _notify();
  }

  Future<void> _save() {
    _ensureOpen();
    if (_terminal != null) return Future.value();
    if (_writing != null) return _writing!;
    if (!dirty) return Future.value();
    final done = Completer<void>();
    _writing = done.future;
    _error = null;
    _notify();
    _drain().then(
      (_) {
        _writing = null;
        _notify();
        done.complete();
      },
      onError: (Object error, StackTrace trace) {
        _writing = null;
        _error = error;
        _notify();
        done.completeError(error, trace);
      },
    );
    return done.future;
  }

  Future<void> _drain() async {
    while (dirty && _terminal == null) {
      _ensureOpen();
      final revision = _revision;
      final value = _readDraft();
      // A null snapshot means an untouched/empty new draft, not an empty
      // previously saved record. The caller decides that domain distinction.
      if (value != null) {
        await _commitDraft(value);
        _ensureOpen();
        _persisted = true;
        onSaved?.call(value);
      }
      _savedRevision = revision;
    }
    _timer?.cancel();
    _timer = null;
  }

  Future<void> flush() {
    if (_discarded) return Future.value();
    _ensureOpen();
    if (_terminal != null) return _terminal!;
    _timer?.cancel();
    _timer = null;
    if (_flushing != null) return _flushing!;
    final done = Completer<void>();
    _flushing = done.future;
    _flush().then(
      (_) {
        _flushing = null;
        done.complete();
      },
      onError: (Object error, StackTrace trace) {
        _flushing = null;
        done.completeError(error, trace);
      },
    );
    return done.future;
  }

  Future<void> _flush() async {
    final previous = _writing;
    if (previous != null) {
      try {
        await previous;
      } catch (_) {
        // An explicit close/lock retries a failed in-flight autosave once.
        // A new failure from _save below is returned, never retried forever.
      }
    }
    if (_discarded) return;
    if (_terminal != null) {
      await _terminal;
      return;
    }
    _ensureOpen();
    try {
      await _save();
    } catch (_) {
      if (_discarded) return;
      final terminal = _terminal;
      if (terminal == null) rethrow;
      // Deletion may start while this flush's first write is in flight.
      // Its outcome takes precedence over that abandoned draft's failure.
      await terminal;
      return;
    }
    if (_terminal != null) await _terminal;
  }

  /// The caller must obtain confirmation before entering this barrier.
  /// Finish only the already accepted write, then run a terminal commit (such
  /// as deletion). Do not autosave queued drafts over its result. A failure
  /// keeps the draft available for an explicit save/retry or lock checkpoint.
  /// A concurrent flush joins this operation, never waits on a UI dialog.
  Future<void> discardAfter(Future<void> Function() commit) {
    if (_terminal != null) return _terminal!;
    _ensureOpen();
    _timer?.cancel();
    _timer = null;
    final done = Completer<void>();
    _terminal = done.future;
    _finishDiscard(commit).then(
      (_) {
        _discarded = true;
        _closed = true;
        _terminal = null;
        done.complete();
      },
      onError: (Object error, StackTrace stack) {
        _terminal = null;
        _notify();
        done.completeError(error, stack);
      },
    );
    return done.future;
  }

  Future<void> _finishDiscard(Future<void> Function() commit) async {
    try {
      await _writing;
    } catch (_) {
      // A failed autosave does not prevent confirmed deletion of the last
      // stored version. No failed write is implicitly retried here.
    }
    _ensureOpen();
    await commit();
    // Once committed, disposal cannot turn deletion back into a failed save.
  }

  void dispose() {
    _closed = true;
    _timer?.cancel();
    _timer = null;
  }
}
