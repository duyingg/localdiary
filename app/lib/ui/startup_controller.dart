import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';

import '../core/credential_input.dart';
import '../core/deniable_store.dart';
import '../core/independent_vault.dart';
import '../core/recovery_policy.dart';
import '../core/transfer_file.dart';
import '../core/vault_exception.dart';
import 'transfer_workflow.dart';

enum StartupPhase { loading, setup, ready, failure }

enum StartupActivity { idle, loading, creating, verifying, restoring, opening }

enum StartupCommit { none, created, restored }

class StartupView {
  const StartupView({
    required this.phase,
    this.activity = StartupActivity.idle,
    this.policy,
    this.archiveExists = false,
    this.commit = StartupCommit.none,
    this.error,
    this.progress,
  });
  final StartupPhase phase;
  final StartupActivity activity;
  final RecoveryPolicy? policy;
  final bool archiveExists;
  final StartupCommit commit;
  final String? error, progress;
  bool get busy => activity != StartupActivity.idle;
}

/// Frozen before the first await. Form controllers and confirmation exercises
/// never participate in an in-flight archive write.
class ArchiveCreation {
  const ArchiveCreation.daily()
    : creationPassword = null,
      password = null,
      name = '日常记录';
  ArchiveCreation.public({required String creationPassword})
    : creationPassword = CredentialInput.password(
        creationPassword,
        creating: true,
      ),
      password = null,
      name = '私人记录';
  ArchiveCreation.private({
    required String creationPassword,
    required String password,
    required String name,
    required String confirmation,
    required String exercise,
  }) : creationPassword = CredentialInput.password(
         creationPassword,
         creating: true,
       ),
       password = password,
       name = name.trim() {
    if (password != confirmation || password != exercise) {
      throw VaultException('请核对密码、确认密码和解锁演练输入');
    }
    if (this.creationPassword ==
        CredentialInput.password(password, creating: true)) {
      throw VaultException('创建口令必须与私人空间密码不同');
    }
    if (this.name.isEmpty || this.name.runes.length > 24) {
      throw VaultException('空间名称需要 1 至 24 个字符');
    }
  }
  final String? creationPassword;
  final String? password;
  final String name;
}

class _StartupCancelled implements Exception {}

/// Owns one startup command and the current archive handle. Commit acknowledgement
/// is retained independently of opening/verification and never triggers a replay.
class StartupController extends ChangeNotifier {
  StartupController({required this.resolveStore, this.policyFactory});
  final Future<DeniableStore> Function() resolveStore;
  final RecoveryPolicyStore Function(DeniableStore)? policyFactory;
  DeniableStore? _store;
  RecoveryPolicyStore? _policies;
  RecoveryPolicy? _policy;
  IndependentVault? _vault;
  IndependentVault? get vault => _vault;
  bool _exists = false, _running = false, _closed = false;
  bool get isActive => !_closed;
  int _epoch = 0;
  StartupCommit _commit = StartupCommit.none;
  final _transfers = TransferWorkflow();
  StartupView _view = const StartupView(
    phase: StartupPhase.loading,
    activity: StartupActivity.loading,
  );
  StartupView get view => _view;

  bool _current(int epoch) => !_closed && epoch == _epoch;
  void _ensure(int epoch) {
    if (!_current(epoch)) throw _StartupCancelled();
  }

  int? _begin() {
    if (_closed || _running) return null;
    _running = true;
    return ++_epoch;
  }

  void _publish(
    StartupPhase phase, {
    StartupActivity activity = StartupActivity.idle,
    String? error,
    String? progress,
  }) {
    if (_closed) return;
    _view = StartupView(
      phase: phase,
      activity: activity,
      policy: _policy,
      archiveExists: _exists,
      commit: _commit,
      error: error,
      progress: progress,
    );
    notifyListeners();
  }

  void _settle(int epoch) {
    if (!_current(epoch)) return;
    _running = false;
    _publish(view.phase, error: view.error);
  }

  Future<void> start() async {
    // Once HomePage owns the live session, a retained setup retry callback
    // cannot tear it down or restart onboarding behind the user's editor.
    if (view.phase == StartupPhase.ready) return;
    final epoch = _begin();
    if (epoch == null) return;
    _vault?.lock();
    _vault = null;
    _publish(StartupPhase.loading, activity: StartupActivity.loading);
    try {
      await _load(epoch);
    } on _StartupCancelled {
      /* owner gone */
    } catch (error) {
      if (_current(epoch)) _publish(StartupPhase.failure, error: '$error');
    } finally {
      _settle(epoch);
    }
  }

  Future<void> _load(int epoch) async {
    final target = _store ?? await resolveStore();
    _ensure(epoch);
    _store = target;
    _policies ??=
        policyFactory?.call(target) ??
        RecoveryPolicyStore(
          File('${target.file.parent.path}/recovery-policy.json'),
        );
    await recoverTransferFiles(target.file.parent);
    _ensure(epoch);
    _policy = await _policies!.read();
    _ensure(epoch);
    _exists = await target.file.exists();
    _ensure(epoch);
    if (!_exists) {
      _publish(
        StartupPhase.setup,
        error: _commit == StartupCommit.none
            ? null
            : _openError(VaultException('已提交的档案文件当前不存在，请核对保存位置')),
      );
      return;
    }
    _publish(
      StartupPhase.setup,
      activity: StartupActivity.opening,
      progress: '正在打开档案',
    );
    final candidate = IndependentVault(
      target,
      recoveryPolicy: _policy,
      policyStore: _policies,
    );
    try {
      await candidate.load();
      _ensure(epoch);
      await candidate.enterFree();
      _ensure(epoch);
      _vault = candidate;
      _publish(StartupPhase.ready);
    } catch (error) {
      candidate.lock();
      _ensure(epoch);
      _publish(StartupPhase.setup, error: _openError(error));
    }
  }

  String _openError(Object error) => switch (_commit) {
    StartupCommit.created =>
      '档案已创建，但验证或重新打开未完成。请重新打开，无需再次创建；进入日常空间后可用保存的密码核对私人空间。\n$error',
    StartupCommit.restored => '备份已恢复到本机，但重新打开失败。请重新打开，无需再次导入备份。\n$error',
    StartupCommit.none => '档案无法打开：$error。可从加密备份恢复；原档案不会在选择备份前被改写。',
  };

  Future<bool> create(ArchiveCreation input) async {
    if (_store == null ||
        _exists ||
        _commit != StartupCommit.none ||
        view.phase != StartupPhase.setup) {
      return false;
    }
    final epoch = _begin();
    if (epoch == null) return false;
    final target = _store!;
    var committed = false;
    _publish(
      StartupPhase.setup,
      activity: StartupActivity.creating,
      progress: '正在创建加密档案',
    );
    try {
      void progress(int completed, int total) {
        if (_current(epoch)) {
          _publish(
            StartupPhase.setup,
            activity: StartupActivity.creating,
            progress: '正在创建加密档案（$completed/$total）',
          );
        }
      }

      final creation = input.creationPassword;
      if (creation == null) {
        await target.initializeDaily(
          ensureCurrent: () => _ensure(epoch),
          onProgress: progress,
        );
      } else {
        await target.initialize(
          creationPassword: creation,
          initialPassword: input.password,
          initialName: input.name,
          ensureCurrent: () => _ensure(epoch),
          onProgress: progress,
        );
      }
      // No post-write validity check may turn this acknowledgement into failure.
      committed = true;
      _commit = StartupCommit.created;
      _exists = true;
      if (!_current(epoch)) return true;
      _publish(
        StartupPhase.setup,
        activity: StartupActivity.verifying,
        progress: '正在验证新档案',
      );
      final check = await target.open(input.password ?? '');
      try {
        _ensure(epoch);
        if (check == null) throw VaultException('建档后的解锁验证失败');
      } finally {
        check?.dispose();
      }
      await _load(epoch);
    } on _StartupCancelled {
      /* prepare stopped or acknowledged owner departed */
    } catch (error) {
      if (_current(epoch)) {
        // A competing creator may have won; never offer overwrite as new setup.
        if (!committed) {
          try {
            _exists = await target.file.exists();
          } catch (_) {
            _exists = true;
          }
        }
        if (_current(epoch)) {
          _publish(
            StartupPhase.setup,
            error: committed ? _openError(error) : '$error',
          );
        }
      }
    } finally {
      _settle(epoch);
    }
    return committed;
  }

  Future<bool> restore(
    RestoreCredentials credentials, {
    required Future<PlatformFile?> Function() select,
    required Future<bool> Function() confirm,
  }) async {
    if (_store == null || view.phase != StartupPhase.setup) {
      return false;
    }
    final epoch = _begin();
    if (epoch == null) return false;
    final target = _store!;
    var committed = false;
    _publish(
      StartupPhase.setup,
      activity: StartupActivity.restoring,
      progress: '正在恢复档案',
    );
    try {
      await _transfers.run<bool>(
        isCurrent: () => _current(epoch),
        action: (operation) => operation.restore(
          directory: target.file.parent,
          maxBytes: target.backupBytes,
          dialogs: (
            select: select,
            backupPassword: () async => credentials.backupPassword,
            confirm: () async {
              final exists = await target.file.exists();
              operation.ensureCurrent();
              return !exists || await confirm();
            },
            spacePassword: () async => credentials.spacePassword,
          ),
          apply: (source, values) async {
            await target.restoreEncryptedBackup(
              source,
              values.backupPassword,
              values.spacePassword,
              ensureCurrent: operation.ensureCurrent,
            );
            committed = true;
            _commit = StartupCommit.restored;
            _exists = true;
            if (_current(epoch)) {
              _publish(
                StartupPhase.setup,
                activity: StartupActivity.opening,
                progress: '正在打开已恢复档案',
              );
            }
            return true;
          },
        ),
      );
      if (committed && _current(epoch)) await _load(epoch);
    } on _StartupCancelled {
      /* owner gone */
    } catch (error) {
      if (_current(epoch)) {
        if (committed) {
          try {
            await _load(epoch);
          } catch (failure) {
            if (_current(epoch)) {
              _publish(StartupPhase.setup, error: _openError(failure));
            }
          }
        } else {
          _publish(StartupPhase.setup, error: '$error');
        }
      }
    } finally {
      _settle(epoch);
    }
    return committed;
  }

  @override
  void dispose() {
    _closed = true;
    _epoch++;
    _transfers.dispose();
    _vault?.lock();
    _vault = null;
    super.dispose();
  }
}
