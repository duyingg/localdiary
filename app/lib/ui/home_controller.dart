import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../core/deniable_store.dart';
import '../core/diary_entry.dart';
import '../core/independent_vault.dart';
import '../core/record_version.dart';
import '../core/space_metadata.dart';
import '../core/vault_exception.dart';

enum HomePhase { opening, ready, locking, covered, failed }

enum HomeFailureStage { opening, reading, afterCommit, afterRestore, locking }

enum HomeActionResult {
  applied,
  refreshFailed,
  rejected,
  detached;

  bool get appliedInView => this == applied || this == refreshFailed;
}

/// One published view. A transition never carries the previous space's rows.
class HomeView {
  HomeView(
    this.phase, {
    List<DiaryEntry> entries = const [],
    List<DiaryEntry> trash = const [],
    this.error,
    this.failureStage,
  }) : entries = List.unmodifiable(entries),
       trash = List.unmodifiable(trash);
  final HomePhase phase;
  final List<DiaryEntry> entries;
  final List<DiaryEntry> trash;
  final String? error;
  final HomeFailureStage? failureStage;
}

class EditorDraft {
  const EditorDraft(this.entry, this.persisted);
  final DiaryEntry entry;
  final bool persisted;
}

class RecoveredEdit {
  const RecoveredEdit(
    this.draft,
    this.checkpointId, {
    required this.target,
    this.durable = false,
    this.conflict = false,
  });
  final EditorDraft draft;
  final String? checkpointId;
  final bool durable;
  final bool conflict;
  final EditTarget target;
}

/// A UI intent belongs to the session in which it started, including dialogs.
class HomeSessionToken {
  HomeSessionToken._(this._owner, this._epoch, this._session, this._editor);
  final HomeController _owner;
  final int _epoch;
  final SpaceSession? _session;
  final bool _editor;
  bool get isCurrent =>
      !_owner._closed &&
      _epoch == _owner._epoch &&
      identical(_session, _owner.vault.session) &&
      _owner.view.phase != HomePhase.opening &&
      (_editor || _owner.view.phase != HomePhase.locking);
  void ensureCurrent() {
    if (!isCurrent) throw VaultException('会话已切换，请重新操作');
  }

  Future<T> run<T>(Future<T> Function(IndependentVault) action) async {
    ensureCurrent();
    final result = await action(_owner.vault);
    ensureCurrent();
    return result;
  }

  /// Only for commands whose completion acknowledges their write. The caller
  /// checks isCurrent before updating UI, never converts a late commit to error.
  Future<T> commit<T>(Future<T> Function(IndependentVault) action) {
    ensureCurrent();
    return action(_owner.vault);
  }
}

/// The controller owns the registration, while the widget owns its text fields.
class HomeEditorBinding {
  HomeEditorBinding._(
    this._owner,
    this._token,
    this._flush,
    this._snapshot,
    this.checkpointId,
    this._edit,
  );
  final HomeController _owner;
  final HomeSessionToken _token;
  final Future<void> Function() _flush;
  final EditorDraft? Function() _snapshot;
  final String? checkpointId;
  final VaultEdit _edit;
  RecoveryDraft? captureDraft() {
    final snapshot = _snapshot();
    return snapshot == null ? null : _edit.capture(snapshot.entry);
  }

  bool _released = false;
  bool _committed = false;
  bool _deleted = false;
  Future<void>? _deletion;
  bool get isCurrent =>
      !_released && !_deleted && _deletion == null && _token.isCurrent;
  Future<bool> refreshView() => _token.isCurrent
      ? _owner.refresh(
          afterCommit:
              _committed ||
              _owner.view.failureStage == HomeFailureStage.afterCommit,
        )
      : Future.value(false);
  Future<void> save(DiaryEntry entry) async {
    if (_released || _deleted || _deletion != null) {
      throw VaultException('编辑会话已经关闭');
    }
    await _token.commit((_) => _edit.save(entry));
    _committed = true;
    if (!_token.isCurrent) return;
    _clearDraft(entry.id);
  }

  /// Called only after the editor has drained its accepted write and stopped
  /// producing further saves. Refresh remains a separate acknowledgement.
  Future<void> delete(String id) {
    if (_deletion != null) return _deletion!;
    if (_released || _deleted) throw VaultException('编辑会话已经关闭');
    final done = Completer<void>();
    _deletion = done.future;
    _delete(id).then(
      (_) => done.complete(),
      onError: (Object error, StackTrace stack) {
        _deletion = null;
        done.completeError(error, stack);
      },
    );
    return done.future;
  }

  Future<void> _delete(String id) async {
    if (id != _edit.id) throw VaultException('删除目标不属于当前编辑');
    await _token.commit((_) => _edit.delete());
    _committed = true;
    _deleted = true;
    if (_token.isCurrent) _clearDraft(id);
  }

  void _clearDraft(String id) {
    final space = _token._session!.shareCode;
    final draft = _owner._memoryDrafts[space];
    if (draft?.entry.id == id || draft?.entry.id == checkpointId) {
      _owner._memoryDrafts.remove(space);
    }
  }

  void release() {
    _released = true;
    _edit.release();
    if (identical(_owner._editor, this)) _owner._editor = null;
  }
}

class HomePickerLease {
  HomePickerLease._(this._owner, this._token);
  final HomeController _owner;
  final HomeSessionToken _token;
  bool _finished = false;
  Future<void> finish() async {
    if (_finished) return;
    _finished = true;
    _owner._pickers.remove(this);
    _token.ensureCurrent();
    if (_owner._pickers.isEmpty && _owner._privateIdle) {
      await _owner.lock();
      throw VaultException('文件选择期间超过自动锁定时间，请重新登录后重试');
    }
    if (_owner._pickers.isEmpty) _owner.activity();
  }
}

/// Session, visibility, editor checkpoints and inactivity have one owner.
/// Navigation is an injected port; this class has no BuildContext or widgets.
class HomeController extends ChangeNotifier {
  HomeController(
    this.vault, {
    DateTime Function()? now,
    this.closeOverlays,
    this.notice,
    bool startTimer = true,
  }) : _now = now ?? DateTime.now {
    _lastActive = _now();
    if (startTimer) {
      _timer = Timer.periodic(const Duration(seconds: 15), (_) => checkIdle());
    }
  }
  final IndependentVault vault;
  final DateTime Function() _now;
  final VoidCallback? closeOverlays;
  final ValueChanged<String>? notice;
  HomeView _view = HomeView(HomePhase.opening);
  HomeView get view => _view;
  bool _closed = false;
  int _epoch = 0;
  int _transition = 0;
  int _read = 0;
  int get viewVersion => _transition;
  late DateTime _lastActive;
  Timer? _timer;
  Future<void>? _locking;
  Future<void>? _covering;
  HomeEditorBinding? _editor;
  final _pickers = <HomePickerLease>{};
  final _memoryDrafts = <String, RecoveryDraft>{};
  bool get hasEditor => _editor != null;
  bool get privacyMasked => view.phase == HomePhase.locking;
  bool get _privateIdle => vault.unlocked && !vault.isFree && _idle;
  bool get _idle =>
      _now().difference(_lastActive) >= Duration(minutes: vault.idleMinutes);
  void activity() {
    if (!_closed) _lastActive = _now();
  }

  void _publish(HomeView next) {
    if (_closed) return;
    _view = next;
    notifyListeners();
  }

  bool _current(int version) => !_closed && version == _transition;
  HomeSessionToken capture({bool allowLocked = false}) {
    if (!allowLocked && !vault.unlocked) throw VaultException('请先登录空间');
    final token = HomeSessionToken._(this, _epoch, vault.session, false);
    token.ensureCurrent();
    return token;
  }

  Future<bool> start({bool restored = false}) async {
    if (view.failureStage == HomeFailureStage.afterRestore) {
      return await retryRestored() == HomeActionResult.applied;
    }
    return await _open(() async {
          if (vault.exists && !vault.unlocked) await vault.enterFree();
        }, restored: restored) ==
        HomeActionResult.applied;
  }

  Future<bool> login(String password) async =>
      await _open(() => vault.unlock(password)) == HomeActionResult.applied;
  Future<HomeActionResult> restore(
    File file,
    String backupPassword,
    String password,
  ) => _open(
    vault.enterFree,
    beforeOpen: () => vault.restoreBackup(file, backupPassword, password),
  );

  Future<HomeActionResult> retryRestored() {
    if (view.failureStage != HomeFailureStage.afterRestore) {
      return Future.value(HomeActionResult.rejected);
    }
    return _open(vault.enterFree, restored: true);
  }

  static String _restoreError(Object error) =>
      '备份已恢复到本机，但重新打开或读取失败。可以重新打开，无需再次导入备份。\n$error';

  Future<HomeActionResult> _open(
    Future<void> Function() open, {
    Future<void> Function()? beforeOpen,
    bool restored = false,
  }) async {
    if (_editor != null) await lock();
    if (_locking != null) await _locking;
    if (_closed) return HomeActionResult.detached;
    if (view.phase == HomePhase.opening && _transition != 0) vault.lock();
    final version = ++_transition;
    _epoch++;
    _read++;
    _pickers.clear();
    _editor?.release();
    _publish(HomeView(HomePhase.opening));
    var committed = restored;
    try {
      if (beforeOpen != null) {
        await beforeOpen();
        committed = true;
      }
      if (!_current(version)) return HomeActionResult.detached;
      await open();
      if (!_current(version)) return HomeActionResult.detached;
      activity();
      final loaded = await _load(
        version,
        failureStage: committed
            ? HomeFailureStage.afterRestore
            : HomeFailureStage.reading,
      );
      if (!_current(version)) return HomeActionResult.detached;
      return loaded
          ? HomeActionResult.applied
          : committed
          ? HomeActionResult.refreshFailed
          : HomeActionResult.rejected;
    } catch (e) {
      if (!_current(version)) return HomeActionResult.detached;
      _publish(
        HomeView(
          HomePhase.failed,
          error: committed ? _restoreError(e) : '$e',
          failureStage: committed
              ? HomeFailureStage.afterRestore
              : HomeFailureStage.opening,
        ),
      );
      return committed
          ? HomeActionResult.refreshFailed
          : HomeActionResult.rejected;
    }
  }

  Future<bool> _load(
    int version, {
    HomeFailureStage failureStage = HomeFailureStage.reading,
  }) async {
    final read = ++_read;
    final session = vault.session;
    try {
      final data = vault.exists
          ? await vault.listEntrySnapshot()
          : (visible: <DiaryEntry>[], trash: <DiaryEntry>[]);
      if (!_current(version) ||
          read != _read ||
          !identical(session, vault.session)) {
        return false;
      }
      _publish(
        HomeView(HomePhase.ready, entries: data.visible, trash: data.trash),
      );
      return true;
    } catch (e) {
      if (_current(version) &&
          read == _read &&
          identical(session, vault.session)) {
        _publish(
          HomeView(
            HomePhase.failed,
            failureStage: failureStage,
            error: switch (failureStage) {
              HomeFailureStage.afterCommit =>
                '更改已写入档案，但列表读取失败。重新读取即可，无需重复执行操作。\n$e',
              HomeFailureStage.afterRestore => _restoreError(e),
              _ => '$e',
            },
          ),
        );
      }
      return false;
    }
  }

  Future<bool> refresh({bool afterCommit = false}) async {
    if (_closed ||
        view.phase == HomePhase.opening ||
        view.phase == HomePhase.locking ||
        view.phase == HomePhase.covered) {
      return false;
    }
    return _load(
      _transition,
      failureStage: afterCommit
          ? HomeFailureStage.afterCommit
          : HomeFailureStage.reading,
    );
  }

  Future<HomeActionResult> perform(
    Future<void> Function() action, {
    HomeSessionToken? token,
  }) async {
    HomeSessionToken? intent = token;
    try {
      intent ??= capture();
      await intent.commit((_) => action());
      if (!intent.isCurrent) return HomeActionResult.detached;
      await refresh(afterCommit: true);
      if (!intent.isCurrent) return HomeActionResult.detached;
      return view.phase == HomePhase.failed
          ? HomeActionResult.refreshFailed
          : HomeActionResult.applied;
    } catch (e) {
      if (!_closed && (intent == null || intent.isCurrent)) {
        if (!vault.unlocked || e is RecordConflict) {
          await refresh(
            afterCommit: view.failureStage == HomeFailureStage.afterCommit,
          );
        }
        if (!_closed && (intent == null || intent.isCurrent)) {
          notice?.call('$e');
        }
      }
      return HomeActionResult.rejected;
    }
  }

  Future<HomeActionResult> renameSpace(String name, HomeSessionToken token) =>
      _commitSetting(token, (v) => v.renameSpace(name));
  Future<HomeActionResult> setAppearance(bool dark, HomeSessionToken token) =>
      _commitSetting(token, (v) => v.setDarkAppearance(dark));
  Future<HomeActionResult> setIdleMinutes(
    int minutes,
    HomeSessionToken token,
  ) => _commitSetting(token, (v) => v.setIdleMinutes(minutes));

  /// These commands do not change records, permissions or receipts. Publish
  /// the committed session metadata without re-reading/decrypting the archive
  /// or turning an unrelated record-read failure into a settings failure.
  Future<HomeActionResult> _commitSetting(
    HomeSessionToken token,
    Future<void> Function(IndependentVault) action,
  ) async {
    try {
      await token.commit(action);
      if (!token.isCurrent) return HomeActionResult.detached;
      _publish(view);
      return HomeActionResult.applied;
    } catch (error) {
      if (token.isCurrent) notice?.call('$error');
      return HomeActionResult.rejected;
    }
  }

  HomeEditorBinding attachEditor({
    required EditTarget target,
    required Future<void> Function() flush,
    required EditorDraft? Function() snapshot,
    String? checkpointId,
  }) {
    capture();
    if (_editor != null) throw VaultException('请先关闭当前编辑页');
    return _editor = HomeEditorBinding._(
      this,
      HomeSessionToken._(this, _epoch, vault.session, true),
      flush,
      snapshot,
      checkpointId,
      vault.edit(target, checkpointId: checkpointId),
    );
  }

  Future<RecoveredEdit?> recoveryDraft() async {
    final token = capture();
    final memory = _memoryDrafts[vault.shareCode];
    try {
      final saved = await token.run(
        (v) => memory == null
            ? v.pendingRecoveryDraft()
            : v.resolveRecoveryDraft(memory),
      );
      if (saved == null) return null;
      return RecoveredEdit(
        EditorDraft(saved.entry, saved.persisted),
        saved.checkpointId,
        target: saved.target,
        durable: memory == null,
        conflict: saved.conflict,
      );
    } catch (e) {
      if (token.isCurrent) notice?.call('读取加密暂存草稿失败：$e');
      return null;
    }
  }

  Future<void> lock() {
    if (_closed) return Future.value();
    if (_locking != null) return _locking!;
    final done = Completer<void>();
    _locking = done.future;
    _lock()
        .then((_) => done.complete(), onError: done.completeError)
        .whenComplete(() {
          if (identical(_locking, done.future)) _locking = null;
        });
    return done.future;
  }

  Future<void> _lock() async {
    final version = ++_transition;
    _read++;
    _pickers.clear();
    final original = vault.session;
    final space = original?.shareCode;
    final editor = _editor;
    RecoveryDraft? draft;
    Object? snapshotFailure;
    void captureDraft() {
      try {
        draft = editor?.captureDraft() ?? draft;
        snapshotFailure = null;
      } catch (e) {
        snapshotFailure = e;
      }
    }

    Object? failure;
    var checkpointed = false;
    _publish(HomeView(HomePhase.locking));
    // Rendering and validation failures in an editor must never prevent the
    // privacy mask or revocation of the original private session.
    captureDraft();
    try {
      await editor?._flush();
    } catch (e) {
      failure = e;
      captureDraft();
      if (!_current(version)) return;
      if (space != null && draft != null) {
        final captured = draft!;
        _memoryDrafts[space] = captured;
        if (identical(original, vault.session)) {
          try {
            await vault.checkpointDraft(captured);
            checkpointed = true;
            _memoryDrafts.remove(space);
          } catch (_) {
            /* The memory copy remains owned by this controller. */
          }
        }
      }
    }
    if (!_current(version)) return;
    // End the writer's session before closing routes or opening public data.
    vault.lock();
    _epoch++;
    editor?.release();
    closeOverlays?.call();
    try {
      await vault.enterFree();
      if (!_current(version)) return;
      activity();
      if (failure == null) {
        await _load(version);
        return;
      }
    } catch (e) {
      failure ??= e;
    }
    if (!_current(version)) return;
    final message = checkpointed
        ? '保存失败，草稿已加密暂存在原空间。重新登录后可恢复。原因：$failure'
        : draft == null
        ? '锁定时保存失败，未能取得可恢复草稿：$failure'
        : '锁定时保存失败，草稿仅保留在本次运行的内存中。重新登录原空间即可恢复；退出程序会丢失。原因：$failure';
    final warning = snapshotFailure == null ? '' : ' 最新草稿快照失败，恢复副本可能不包含最后改动。';
    _publish(
      HomeView(
        HomePhase.failed,
        error: '$message$warning',
        failureStage: HomeFailureStage.locking,
      ),
    );
  }

  Future<void> coverFree() {
    if (_covering != null) return _covering!;
    final done = Completer<void>();
    _covering = done.future;
    _coverFree()
        .then((_) => done.complete(), onError: done.completeError)
        .whenComplete(() {
          if (identical(_covering, done.future)) _covering = null;
        });
    return done.future;
  }

  Future<void> _coverFree() async {
    if (_closed ||
        !vault.isFree ||
        privacyMasked ||
        view.phase == HomePhase.covered) {
      return;
    }
    final token = capture();
    try {
      await _editor?._flush();
      token.ensureCurrent();
      _editor?.release();
      closeOverlays?.call();
      ++_read;
      _publish(HomeView(HomePhase.covered));
    } catch (e) {
      if (token.isCurrent) notice?.call('保存失败，请检查空间容量并重试：$e');
    }
  }

  Future<void> uncoverFree() async {
    if (_closed || view.phase != HomePhase.covered) return;
    activity();
    await _load(_transition);
  }

  Future<void> checkIdle() async {
    if (_closed ||
        !vault.unlocked ||
        _pickers.isNotEmpty ||
        !_idle ||
        view.phase == HomePhase.opening ||
        privacyMasked ||
        view.phase == HomePhase.covered) {
      return;
    }
    if (vault.isFree) {
      await coverFree();
    } else {
      await lock();
    }
  }

  Future<void> background() async {
    if (!_closed && _pickers.isEmpty && !vault.isFree) await lock();
  }

  HomePickerLease beginPicker() {
    final picker = HomePickerLease._(this, capture(allowLocked: true));
    _pickers.add(picker);
    return picker;
  }

  Future<T?> duringPicker<T>(Future<T?> Function() action) async {
    final picker = beginPicker();
    try {
      return await action();
    } finally {
      await picker.finish();
    }
  }

  @override
  void dispose() {
    if (_closed) return;
    _closed = true;
    _transition++;
    _epoch++;
    _timer?.cancel();
    _editor?.release();
    _memoryDrafts.clear();
    _pickers.clear();
    vault.lock();
    super.dispose();
  }
}
