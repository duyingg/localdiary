import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/diary_entry.dart';

enum TrashOperation { restore, purge }

class TrashResult {
  TrashResult({
    Iterable<String> completed = const [],
    this.error,
    this.cancelled = false,
  }) : completed = List.unmodifiable(completed);
  final List<String> completed;
  final Object? error;
  final bool cancelled;
}

class TrashReport {
  const TrashReport(this.operation, this.total, this.result);
  final TrashOperation operation;
  final int total;
  final TrashResult result;
  String get message => result.error == null
      ? '${operation == TrashOperation.purge ? '已彻底删除' : '已恢复'} ${result.completed.length} 条记录'
      : '已完成 ${result.completed.length}/$total 条，剩余操作未完成：${result.error}';
}

/// Frozen visible records, plus the lifetime of the page that requested them.
/// The adapter captures storage capabilities before asking for confirmation.
class TrashRequest {
  TrashRequest._(this.operation, List<DiaryEntry> entries, this._isCurrent)
    : entries = List.unmodifiable(entries);
  final TrashOperation operation;
  final List<DiaryEntry> entries;
  final bool Function() _isCurrent;
  bool get isCurrent => _isCurrent();
}

/// Selection and one pending operation belong to the trash page, not HomePage.
/// No vault, navigation, dialogs, or mutable record IDs cross this boundary.
class TrashController extends ChangeNotifier {
  final _selected = <String>{};
  Map<String, DiaryEntry> _manageable = {};
  bool _selecting = false, _disposed = false;
  int _generation = 0;
  Future<TrashResult>? _running;
  TrashReport? _report;
  TrashReport? get report => _report;
  bool get selecting => _selecting;
  bool get busy => _running != null;
  bool get canSelect => _manageable.isNotEmpty;
  bool get allSelected => canSelect && _selected.length == _manageable.length;
  int get selectedCount => _selected.length;
  bool isSelected(String id) => _selected.contains(id);
  Set<String> get selected => Set.unmodifiable(_selected);
  bool canManage(String id) => _manageable.containsKey(id);

  void update(List<DiaryEntry> entries, Set<String> manageable) {
    if (_disposed) return;
    _manageable = {
      for (final entry in entries)
        if (entry.deleted && manageable.contains(entry.id)) entry.id: entry,
    };
    _selected.removeWhere((id) => !_manageable.containsKey(id));
    if (!canSelect) _selecting = false;
    notifyListeners();
  }

  void toggleSelection() {
    if (_disposed || busy || !canSelect) return;
    _selecting = !_selecting;
    _selected.clear();
    notifyListeners();
  }

  void toggle(String id) {
    if (_disposed || busy || !_selecting || !canManage(id)) return;
    if (!_selected.add(id)) _selected.remove(id);
    notifyListeners();
  }

  void toggleAll() {
    if (_disposed || busy || !_selecting) return;
    if (allSelected) {
      _selected.clear();
    } else {
      _selected.addAll(_manageable.keys);
    }
    notifyListeners();
  }

  Future<TrashResult> execute(
    TrashOperation operation,
    Future<TrashResult> Function(TrashRequest) action, {
    DiaryEntry? single,
  }) {
    if (_running != null) return _running!;
    final chosen = single == null
        ? _manageable.values.where((e) => _selected.contains(e.id)).toList()
        : canManage(single.id) && _manageable[single.id]!.sameContent(single)
        ? [single]
        : <DiaryEntry>[];
    if (_disposed || chosen.isEmpty) {
      return Future.value(TrashResult(cancelled: true));
    }
    final generation = ++_generation;
    final request = TrashRequest._(
      operation,
      chosen,
      () => !_disposed && generation == _generation,
    );
    // Assign the future before running the callback: listeners and callbacks
    // can synchronously attempt another operation.
    final done = Completer<TrashResult>();
    _running = done.future;
    notifyListeners();
    _execute(request, action).then(done.complete, onError: done.completeError);
    return done.future;
  }

  Future<TrashResult> _execute(
    TrashRequest request,
    Future<TrashResult> Function(TrashRequest) action,
  ) async {
    TrashResult result;
    try {
      result = request.isCurrent
          ? await action(request)
          : TrashResult(cancelled: true);
    } catch (error) {
      result = TrashResult(error: error);
    }
    if (request.isCurrent) {
      if (!result.cancelled) {
        _report = TrashReport(
          request.operation,
          request.entries.length,
          result,
        );
      }
      _selected.removeAll(result.completed);
      if (_selected.isEmpty) _selecting = false;
      _running = null;
      notifyListeners();
    }
    return result;
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _selected.clear();
    _manageable.clear();
    super.dispose();
  }
}
