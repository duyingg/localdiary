part of '../home_page.dart';

extension _SourceVerificationActions on _HomePageState {
  VaultAuthorVerification? _verificationFor(DiaryEntry? entry) {
    if (entry == null || vault.canManage(entry.id)) return null;
    try {
      return vault.verificationFor(entry);
    } on RecordConflict {
      return null;
    }
  }

  Future<void> _verifySharedAuthor(
    VaultAuthorVerification verification, {
    bool Function()? isVisible,
  }) async {
    final origin = controller.capture();
    final prompts = _prompts;
    try {
      await sourceChecks.run<void>(
        isCurrent: () =>
            mounted && origin.isCurrent && (isVisible?.call() ?? true),
        action: (lease) async {
          if (!verification.isCurrent) throw RecordConflict();
          final code = await lease.wait(
            () => prompts.ask(
              '核对共享记录来源',
              label: '从原空间取得并独立核对的验证代码',
              secret: false,
            ),
          );
          if (code == null) return;
          await _perform(() => verification.verify(code), token: origin);
        },
      );
    } catch (error) {
      if (origin.isCurrent) {
        _message('$error');
        await _refresh();
      }
    }
  }

  Future<void> _openSharedReader(DiaryEntry entry) async {
    final origin = controller.capture();
    final verification = _verificationFor(entry);
    if (verification == null) {
      _message('记录已变化，正在刷新列表，请重新打开。');
      await _refresh();
      return;
    }
    await Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => SharedRecordReader(
          entry: verification.entry,
          changes: controller,
          access: () => origin.isCurrent && verification.isCurrent
              ? RecordAccess(
                  canManage: false,
                  verified: verification.isVerified,
                  authorCode: verification.authorCode,
                  spaceName: vault.spaceName,
                )
              : null,
          verificationSaved: () => verification.committed,
          verify: (isVisible) =>
              _verifySharedAuthor(verification, isVisible: isVisible),
        ),
      ),
    );
  }
}
