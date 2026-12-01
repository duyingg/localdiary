import 'dart:async';

import '../core/vault_exception.dart';

/// One interaction per owner. Invalidation releases the gate immediately;
/// an older operation's completion cannot release a newer operation's gate.
class InteractionScope {
  InteractionLease? _active;
  bool _disposed = false;
  bool get busy => _active != null;

  void invalidate() {
    _active?.cancel();
    _active = null;
  }

  void dispose() {
    _disposed = true;
    invalidate();
  }

  Future<T?> run<T>({
    required bool Function() isCurrent,
    required Future<T?> Function(InteractionLease) action,
  }) async {
    if (_disposed || busy || !isCurrent()) return null;
    final lease = InteractionLease._(isCurrent);
    _active = lease;
    try {
      return await action(lease);
    } on InteractionCancelled {
      return null;
    } finally {
      lease.cancel();
      if (identical(_active, lease)) _active = null;
    }
  }
}

class InteractionLease {
  InteractionLease._(this._isCurrent);
  final bool Function() _isCurrent;
  final _cancelled = Completer<void>();
  Future<void> get cancelled => _cancelled.future;

  void cancel() {
    if (!_cancelled.isCompleted) _cancelled.complete();
  }

  void ensureCurrent() {
    if (_cancelled.isCompleted || !_isCurrent()) {
      throw InteractionCancelled();
    }
  }

  /// Only for prompts and read-only work. Commands that acknowledge writes
  /// must be awaited directly so a successful commit stays successful.
  Future<T> wait<T>(Future<T> Function() request) async {
    ensureCurrent();
    final value = await Future.any<T>([
      request(),
      cancelled.then<T>((_) => throw InteractionCancelled()),
    ]);
    ensureCurrent();
    return value;
  }
}
