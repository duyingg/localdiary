import 'package:flutter/foundation.dart';

import '../core/received_records.dart';

typedef ForgetReceipt = Future<void> Function();
typedef ReadReceipts = Future<ReceivedRecords> Function({
  required bool afterCommit,
});

/// Owns a single confirmation/read interaction for one receipt page. Commands
/// are captured before confirmation; read retry never retains a write closure.
class ReceivedRecordsController extends ChangeNotifier {
  ReceivedRecordsController({
    required this.data,
    required this.isCurrent,
    required this.prepareForget,
    required this.confirmForget,
    required this.read,
  });
  ReceivedRecords data;
  final bool Function() isCurrent;
  final ForgetReceipt Function(ReceivedRecord) prepareForget;
  final Future<bool> Function(ReceivedRecord) confirmForget;
  final ReadReceipts read;
  bool busy = false;
  bool readFailed = false;
  bool _afterCommit = false;
  bool _disposed = false;
  String? message;
  bool get _current => !_disposed && isCurrent();

  Future<void> forget(ReceivedRecord record) async {
    if (!_current || busy || readFailed) return;
    busy = true;
    notifyListeners();
    try {
      final command = prepareForget(record);
      if (!await confirmForget(record) || !_current) return;
      await command();
      if (!_current) return;
      _afterCommit = true;
      message = '已忘记这篇记录的校验历史。';
      await _read();
    } catch (error) {
      if (!_current) return;
      message = '$error';
      // Refresh changed receipts before permitting another confirmation.
      // The original command is never retained for a retry.
      await _read();
    } finally {
      if (_current) {
        busy = false;
        notifyListeners();
      }
    }
  }

  Future<void> refresh() async {
    if (!_current || busy) return;
    busy = true;
    notifyListeners();
    try {
      await _read();
    } finally {
      if (_current) {
        busy = false;
        notifyListeners();
      }
    }
  }

  Future<void> _read() async {
    try {
      final next = await read(afterCommit: _afterCommit);
      if (!_current) return;
      data = next;
      if (readFailed) message = _afterCommit ? '已忘记这篇记录的校验历史。' : null;
      readFailed = false;
      _afterCommit = false;
    } catch (error) {
      if (!_current) return;
      readFailed = true;
      message = _afterCommit
          ? '校验历史已忘记，但列表读取失败。请重新读取，无需再次忘记。\n$error'
          : '列表读取失败，请重新读取。\n$error';
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
