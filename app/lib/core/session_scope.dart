import 'dart:async';

import 'vault_exception.dart';

/// One queue for all operations that can observe or mutate a session snapshot.
/// Locking invalidates leases immediately; it never waits for cryptography/I/O.
class SessionScope<S extends Object> {
  SessionScope(this._dispose);
  final void Function(S) _dispose;
  S? _current;
  int _generation = 0;
  Future<void>? _tail;
  S? get current => _current;

  void clear() {
    _generation++;
    final previous = _current;
    _current = null;
    if (previous != null) _dispose(previous);
  }

  Future<T> _enqueue<T>(Future<T> Function() action) async {
    final previous = _tail;
    final completion = Completer<void>();
    _tail = completion.future;
    if (previous != null) await previous;
    try {
      return await action();
    } finally {
      if (identical(_tail, completion.future)) _tail = null;
      completion.complete();
    }
  }

  SessionLease<S> _lease() {
    final generation = _generation;
    return SessionLease._(_current, () => generation == _generation);
  }

  Future<T> run<T>(Future<T> Function(SessionLease<S>) action) {
    final lease = _lease();
    return _enqueue(() async {
      lease.ensureCurrent();
      lease
          .session; // Reject calls made while locked, even after a later login.
      final result = await action(lease);
      lease.ensureCurrent();
      return result;
    });
  }

  /// A write finishes at its commit acknowledgement. A later lock cannot turn
  /// an acknowledged write into a failure. The action must check its lease
  /// before committing and must not perform fallible readback afterwards.
  Future<T> commit<T>(Future<T> Function(SessionLease<S>) action) {
    final lease = _lease();
    return _enqueue(() {
      lease.session;
      return action(lease);
    });
  }

  Future<S> replace(Future<S> Function(void Function()) open) {
    clear();
    final lease = _lease();
    return _enqueue(() async {
      lease.ensureCurrent();
      final opened = await open(lease.ensureCurrent);
      try {
        lease.ensureCurrent();
        _current = opened;
        return opened;
      } catch (_) {
        _dispose(opened);
        rethrow;
      }
    });
  }

  /// Invalidates every session, then acknowledges a whole-archive command.
  /// Reopening is a separate operation and cannot change this commit result.
  Future<T> replaceByCommit<T>(Future<T> Function(void Function()) action) {
    clear();
    final lease = _lease();
    return _enqueue(() {
      lease.ensureCurrent();
      return action(lease.ensureCurrent);
    });
  }
}

class SessionLease<S extends Object> {
  SessionLease._(this._session, this._isCurrent);
  final S? _session;
  final bool Function() _isCurrent;
  bool get isCurrent => _isCurrent();
  void ensureCurrent() {
    if (!isCurrent) throw VaultException('会话已经关闭');
  }

  S get session {
    ensureCurrent();
    return _session ?? (throw VaultException('请先解锁当前空间'));
  }
}
