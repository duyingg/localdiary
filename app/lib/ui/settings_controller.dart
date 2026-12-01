import 'package:flutter/foundation.dart';

import '../core/recovery_policy.dart';

enum SettingsSection { root, advanced, backup, trash }

enum SettingsAction {
  rename,
  advanced,
  password,
  appearance,
  idle,
  backup,
  trash,
  help,
  about,
}

enum SpaceAction {
  rename,
  shareCode,
  receipts,
  authorCode,
  create,
  creationPassword,
  password,
  rotateKeys,
  forgetHistoricalKeys,
  configureRecovery,
  revokeRecovery,
  recover,
  enableSpaces,
  recoveryPolicy,
}

enum BackupAction { exportVisible, importVisible, exportFull, restore }

/// Immutable display data. Pages cannot consult whichever vault happens to be
/// current when an old callback or dialog builder runs.
class SettingsData {
  const SettingsData({
    required this.name,
    required this.isFree,
    required this.dark,
    required this.idleMinutes,
    required this.recoveryPolicy,
    this.creationPending = false,
    this.recoveryConfigured = true,
  });
  final String name;
  final bool isFree, dark;
  final int idleMinutes;
  final RecoveryPolicy recoveryPolicy;
  final bool creationPending, recoveryConfigured;
}

/// One destination and one in-flight settings interaction. A new session
/// invalidates the old interaction's completion without delaying locking.
class SettingsController extends ChangeNotifier {
  SettingsSection _section = SettingsSection.root;
  bool _busy = false, _disposed = false;
  int _generation = 0;
  SettingsSection get section => _section;
  bool get busy => _busy;
  void show(SettingsSection next) {
    if (_disposed || next == _section) return;
    _section = next;
    notifyListeners();
  }

  Future<void> run(Future<void> Function() action) async {
    if (_disposed || _busy) return;
    final generation = ++_generation;
    _busy = true;
    notifyListeners();
    try {
      await action();
    } finally {
      if (!_disposed && generation == _generation) {
        _busy = false;
        notifyListeners();
      }
    }
  }

  void reset() {
    if (_disposed) return;
    _generation++;
    _busy = false;
    _section = SettingsSection.root;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    super.dispose();
  }
}
