import 'deniable_store.dart';
import 'recovery_card.dart';
import 'recovery_policy.dart';
import 'vault_exception.dart';

/// Offline recovery workflow. Each successful temporary open is owned until
/// the finally block; cancellation stops before the next expensive operation.
class RecoveryCards {
  RecoveryCards(this.store, this.recoveryPolicy);
  final DeniableStore store;
  final RecoveryPolicy recoveryPolicy;

  void _requireAvailable() {
    if (recoveryPolicy == RecoveryPolicy.unavailable) {
      throw VaultException('本程序首次使用时选择了不可找回模式');
    }
  }

  Future<RecoveryCard> create(
    SpaceSession active,
    RecoverySetup setup, {
    required void Function() ensureCurrent,
  }) async {
    _requireAvailable();
    ensureCurrent();
    if (active.slot == 0) throw VaultException('免密码空间不需要密码找回');
    final owner = active.recoveryIdentity;
    SpaceSession? target;
    SpaceSession? source;
    RecoveryPayload? payload;
    try {
      target = await store.open(
        setup.ownPassword,
        ensureCurrent: ensureCurrent,
      );
      ensureCurrent();
      if (target == null ||
          target.slot == 0 ||
          target.recoveryIdentity != owner) {
        throw VaultException('请核对当前空间口令');
      }
      source = await store.open(
        setup.proof.sourcePassword,
        ensureCurrent: ensureCurrent,
      );
      ensureCurrent();
      if (source == null ||
          source.slot == 0 ||
          source.recoveryIdentity == owner) {
        throw VaultException('请使用另一个独立密码空间的口令');
      }
      final sessions = [active, target, source];
      final archive = await store.verifiedArchiveId(
        sessions,
        ensureCurrent: ensureCurrent,
      );
      ensureCurrent();
      final key = store.newRecoveryKey();
      try {
        payload = RecoveryPayload(
          key: key,
          slot: active.slot,
          target: owner,
          source: source.recoveryIdentity,
          archive: archive,
          activationStamp: await store.recoveryActivationStamp(active),
          questions: setup.questions,
        );
      } finally {
        key.fillRange(0, key.length, 0);
      }
      final box = await store.sealPackage(
        payload.toJson(),
        setup.proof.secret,
        RecoveryCard.purpose,
        ensureCurrent: ensureCurrent,
      );
      ensureCurrent();
      // A password change or archive replacement during encryption invalidates
      // delivery. All session images must still be current in the same file.
      if (archive !=
          await store.verifiedArchiveId(
            sessions,
            ensureCurrent: ensureCurrent,
          )) {
        throw VaultException('档案在生成恢复卡期间发生变化，请重新登录后重试');
      }
      ensureCurrent();
      return RecoveryCard.encrypted(setup.questions, box);
    } finally {
      payload?.dispose();
      target?.dispose();
      source?.dispose();
    }
  }

  // A saved card has no authority until this commit succeeds. Preparing or
  // cancelling export leaves the previous grant untouched.
  Future<void> activate(
    SpaceSession active,
    RecoveryCard card,
    RecoveryProof proof, {
    required void Function() ensureCurrent,
  }) async {
    _requireAvailable();
    RecoveryPayload? payload;
    SpaceSession? source;
    try {
      ensureCurrent();
      payload = RecoveryPayload.fromJson(
        await store.openPackage(
          card.ciphertext(),
          proof.secret,
          RecoveryCard.purpose,
          ensureCurrent: ensureCurrent,
        ),
      );
      ensureCurrent();
      if (!payload.questions.matches(card.questions) ||
          payload.target != active.recoveryIdentity ||
          payload.slot != active.slot) {
        throw VaultException('恢复目标不匹配');
      }
      source = await store.open(
        proof.sourcePassword,
        ensureCurrent: ensureCurrent,
      );
      ensureCurrent();
      if (source == null || source.recoveryIdentity != payload.source) {
        throw VaultException('辅助空间不匹配');
      }
      final key = payload.key.copyBytes();
      try {
        await store.activateRecovery(
          active,
          source,
          payload.archive,
          key,
          activationStamp: payload.activationStamp,
          ensureCurrent: ensureCurrent,
        );
      } finally {
        key.fillRange(0, key.length, 0);
      }
    } finally {
      payload?.dispose();
      source?.dispose();
    }
  }

  Future<void> recover(
    RecoveryCard card,
    RecoveryProof proof,
    String newPassword, {
    required void Function() ensureCurrent,
  }) async {
    _requireAvailable();
    ensureCurrent();
    SpaceSession? source;
    RecoveryPayload? payload;
    try {
      payload = RecoveryPayload.fromJson(
        await store.openPackage(
          card.ciphertext(),
          proof.secret,
          RecoveryCard.purpose,
          ensureCurrent: ensureCurrent,
        ),
      );
      ensureCurrent();
      if (!payload.questions.matches(card.questions)) {
        throw const FormatException();
      }
      source = await store.open(
        proof.sourcePassword,
        ensureCurrent: ensureCurrent,
      );
      ensureCurrent();
      if (source == null ||
          source.slot == 0 ||
          source.recoveryIdentity != payload.source) {
        throw const FormatException();
      }
      final key = payload.key.copyBytes();
      try {
        await store.resetWithRecovery(
          source: source,
          archiveId: payload.archive,
          slot: payload.slot,
          target: payload.target,
          recoveryKey: key,
          newPassword: newPassword,
          ensureCurrent: ensureCurrent,
        );
      } finally {
        key.fillRange(0, key.length, 0);
      }
      // Commit acknowledgement is final; no post-commit cancellation check.
    } catch (_) {
      ensureCurrent();
      throw VaultException(VaultException.recoveryFailure);
    } finally {
      source?.dispose();
      payload?.dispose();
    }
  }
}
