part of '../home_page.dart';

extension _IndependentActions on _HomePageState {
  Future<void> _enableIndependentSpaces() async {
    final origin = controller.capture();
    final password = await _prompts.enableSpaces();
    if (password == null || !origin.isCurrent) return;
    if (await _perform(
      () => vault.configureCreationPassword(password),
      token: origin,
    )) {
      _message('独立空间已启用。请单独保管创建口令，再通过“新增独立空间”设置私人空间密码。');
    }
  }

  Future<void> _chooseRecoveryPolicy() async {
    final origin = controller.capture();
    final choice = await _prompts.chooseRecoveryPolicy();
    if (choice == null || !origin.isCurrent) return;
    if (!await _prompts.confirm(
          '确认密码恢复方式',
          choice == RecoveryPolicy.available
              ? '允许各私人空间单独配置恢复卡。此选择确定后不可更改。'
              : '不提供密码找回。忘记私人空间密码会失去对应内容；此选择确定后不可更改。',
          '确定',
        ) ||
        !origin.isCurrent) {
      return;
    }
    await _perform(() => vault.chooseRecoveryPolicy(choice), token: origin);
  }

  Future<void> _changeCreationPassword() async {
    final origin = controller.capture();
    final input = await _prompts.changeCreationPassword();
    if (input == null || !origin.isCurrent) return;
    await _perform(
      () => vault.changeCreationPassword(input.current, input.next),
      token: origin,
    );
  }

  Future<void> _createIndependent() async {
    final origin = controller.capture();
    final input = await _prompts.createSpace();
    if (input == null || !origin.isCurrent) return;
    await _perform(
      () =>
          vault.createSpace(input.creationPassword, input.password, input.name),
      token: origin,
    );
  }

  Future<bool> _shareIndependent(DiaryEntry entry) async {
    final origin = controller.capture();
    try {
      final command = vault.commandFor(entry);
      final input = await _prompts.shareAccess();
      if (input == null || !origin.isCurrent) return false;
      if (!await _prompts.confirm(
        '确认新的授权范围？',
        !input.includeSelf
            ? '排除自身后，本空间将失去读取、编辑和授权管理能力。'
            : '这会替换原有授权；移除的收件人仍可能持有旧明文或旧密钥。',
        '确认',
      )) {
        return false;
      }
      return await _perform(
        () => command.setAccess(input.recipients, input.includeSelf),
        token: origin,
      );
    } catch (error) {
      if (origin.isCurrent) {
        _message('$error');
        await _refresh();
      }
      return false;
    }
  }

  Future<void> _changeOwnPassword() async {
    final origin = controller.capture();
    if (!await _prompts.confirm(
      '修改当前空间密码',
      '改密会撤销恢复授权，轮换共享与签名密钥，并重加密自有记录。共享码与来源验证代码会改变，请通过可信渠道更新给相关人员。仍有用途的旧接收密钥保留用于旧共享记录。历史档案和旧备份不受影响。',
      '继续',
    )) {
      return;
    }
    if (!origin.isCurrent) return;
    final input = await _prompts.changePassword();
    if (input == null || !origin.isCurrent) return;
    await _perform(
      () => vault.changeOwnPassword(input.current, input.next),
      token: origin,
    );
  }

  Future<void> _rotateSpaceKeys() async {
    final origin = controller.capture();
    if (!await _prompts.confirm(
          '轮换共享与签名密钥',
          '将重加密本空间拥有的全部记录，撤销恢复授权，并更换共享码与来源验证代码。请把新代码通过可信渠道交给相关人员。旧接收密钥仅为读取旧共享记录保留，可另行清除。已复制的内容、旧密钥和历史档案无法远程销毁。',
          '继续',
        ) ||
        !origin.isCurrent) {
      return;
    }
    final password = await _prompts.ask('验证当前空间密码');
    if (password == null || !origin.isCurrent) return;
    if (await _perform(() => vault.rotateKeys(password), token: origin)) {
      _message('密钥已轮换。请更新对外共享码和来源验证代码，并按需重新配置恢复卡。');
    }
  }

  Future<void> _forgetHistoricalKeys() async {
    final origin = controller.capture();
    if (!await _prompts.confirm(
          '清除历史接收密钥',
          '当前档案将失去读取仅发给旧共享码的记录的能力。请先让发件人重新授权给新共享码，或保存需要的内容。此操作不会销毁其他人持有的旧密钥或历史备份。',
          '清除',
        ) ||
        !origin.isCurrent) {
      return;
    }
    await _perform(() => vault.forgetHistoricalKeys(), token: origin);
  }
}
