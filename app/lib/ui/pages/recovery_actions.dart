part of '../home_page.dart';

extension _RecoveryActions on _HomePageState {
  Future<void> _configureIndependentRecovery() async {
    final origin = controller.capture();
    final prompts = _prompts;
    final directory = vault.file.parent;
    try {
      final saved = await recoveries.configure(
        isCurrent: () =>
            mounted &&
            origin.isCurrent &&
            controller.view.phase == HomePhase.ready,
        setup: prompts.configureRecovery,
        create: (setup) => origin.run((v) => v.createRecoveryCard(setup)),
        activate: (card, proof) =>
            origin.commit((v) => v.activateRecoveryCard(card, proof)),
        save: (card, interaction) => widget.saveRecoveryCard != null
            ? widget.saveRecoveryCard!(card, directory, interaction)
            : PrivateFileExporter(dialogs: widget.saveDialogs).saveBytes(
                dialogTitle: '单独保存恢复卡',
                fileName: 'private-recovery-card.json',
                bytes: card.encode(),
                separateFrom: directory,
                interaction: interaction,
                duringPicker: _duringPicker,
              ),
      );
      if (saved != null && origin.isCurrent) {
        await _refresh();
        if (!origin.isCurrent) return;
        _message('恢复卡已保存并启用。若替换了旧授权，自有记录及密钥也已轮换，请更新对外共享码和来源验证代码。历史副本不受影响。');
      }
    } catch (error) {
      if (origin.isCurrent) _message('$error');
    }
  }

  Future<void> _recoverIndependent() async {
    if (effectiveRecoveryPolicy != RecoveryPolicy.available) return;
    final origin = controller.capture();
    final prompts = _prompts;
    try {
      await recoveries.recover(
        isCurrent: () =>
            mounted &&
            origin.isCurrent &&
            controller.view.phase == HomePhase.ready,
        select: () => _duringPicker(
          () => widget.pickRecoveryCard != null
              ? widget.pickRecoveryCard!()
              : FilePicker.pickFile(dialogTitle: '选择单独保管的恢复卡'),
        ),
        sourcePassword: () =>
            prompts.ask('验证找回凭据', label: '配置恢复卡时指定的另一个非空空间密码'),
        answers: (questions) async {
          final result = await Navigator.push<(String, String)>(
            context,
            MaterialPageRoute(
              builder: (_) =>
                  RecoveryPage(questions: questions, onActivity: _activity),
            ),
          );
          return result == null ? null : (first: result.$1, second: result.$2);
        },
        newPassword: prompts.recoveryPassword,
        reset: (card, proof, password) async {
          await origin.commit((v) => v.recoverWithCard(card, proof, password));
          if (origin.isCurrent) {
            await controller.lock();
            if (mounted) {
              _message('目标空间密码及密钥已重置，恢复授权已撤销。请用新密码进入，并更新对外共享码和来源验证代码。');
            }
          }
        },
      );
    } catch (_) {
      if (origin.isCurrent) _message(VaultException.recoveryFailure);
    }
  }

  Future<void> _revokeIndependentRecovery() async {
    final origin = controller.capture();
    if (!await _prompts.confirm(
          '撤销当前空间恢复授权',
          '将撤销恢复授权、重加密自有记录，并更换共享码和来源验证代码。请把新代码交给相关人员。历史档案或备份中的授权不受影响。',
          '撤销',
        ) ||
        !origin.isCurrent) {
      return;
    }
    if (await _perform(() => vault.revokeRecovery(), token: origin)) {
      _message('当前空间的恢复授权已撤销');
    }
  }
}
