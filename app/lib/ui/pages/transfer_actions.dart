part of '../home_page.dart';

extension _TransferActions on _HomePageState {
  Future<void> _backup() => _exportEncrypted(visibleOnly: false);
  Future<void> _exportVisible() => _exportEncrypted(visibleOnly: true);
  Future<void> _exportEncrypted({required bool visibleOnly}) async {
    final origin = controller.capture();
    final directory = vault.file.parent;
    final limit = visibleOnly
        ? VisiblePackageCodec.maxFileBytes
        : vault.store.backupBytes;
    try {
      final saved = await transfers.run<String>(
        isCurrent: () => _selectionCurrent(origin),
        action: (operation) => operation.export(
          directory: directory,
          password: () => _prompts.ask(
            visibleOnly ? '设置资料包密码' : '设置独立备份密码',
            label: visibleOnly ? '独立资料包密码' : '备份密码',
          ),
          encode: (file, password) => origin.run(
            (v) => visibleOnly
                ? v.exportVisiblePackage(file, password)
                : v.exportBackup(file, password),
          ),
          save: (file, interaction) =>
              PrivateFileExporter(dialogs: widget.saveDialogs).saveFile(
                file,
                dialogTitle: visibleOnly ? '保存加密资料包' : '保存加密备份',
                fileName: visibleOnly
                    ? 'diary-collection.odpkg'
                    : 'diary-backup.odvault',
                maxBytes: limit,
                duringPicker: _duringPicker,
                interaction: interaction,
              ),
        ),
      );
      if (saved != null && _selectionCurrent(origin)) {
        _message(visibleOnly ? '加密资料包已保存。' : '加密备份已保存。');
      }
    } catch (error) {
      if (_selectionCurrent(origin)) _message('$error');
    }
  }

  Future<void> _importVisible() async {
    final origin = controller.capture();
    final directory = vault.file.parent;
    try {
      final count = await transfers.run<int>(
        isCurrent: () => _selectionCurrent(origin),
        action: (operation) => operation.importVisible(
          directory: directory,
          select: () => _duringPicker(
            () =>
                widget.pickVisible?.call() ??
                FilePicker.pickFile(dialogTitle: '选择加密资料包'),
          ),
          password: () => _prompts.ask('输入资料包密码', label: '资料包密码'),
          apply: (file, password) =>
              origin.commit((v) => v.importVisiblePackage(file, password)),
        ),
      );
      if (count == null || !_selectionCurrent(origin)) return;
      await _refresh(afterCommit: true);
      if (_selectionCurrent(origin)) _message('已导入 $count 条记录到当前空间');
    } catch (error) {
      if (_selectionCurrent(origin)) _message('$error');
    }
  }

  // Restore is an archive operation and must remain available when opening or
  // reading that archive failed. Ordinary selections still require ready.
  bool get _restoreAvailable =>
      mounted &&
      (controller.view.phase == HomePhase.ready ||
          controller.view.phase == HomePhase.failed);

  Future<void> _restore() async {
    if (!_restoreAvailable) return;
    final origin = controller.capture(allowLocked: true);
    bool current() => _restoreAvailable && origin.isCurrent;
    final directory = vault.file.parent, limit = vault.store.backupBytes;
    try {
      await transfers.run<HomeActionResult>(
        isCurrent: current,
        action: (operation) => operation.restore(
          directory: directory,
          maxBytes: limit,
          dialogs: (
            select: () => _duringPicker(
              () =>
                  widget.pickBackup?.call() ??
                  FilePicker.pickFile(dialogTitle: '选择加密备份'),
            ),
            backupPassword: () => _prompts.ask('输入备份密码', label: '备份密码'),
            confirm: () => _prompts.confirm(
              '替换本机日记库？',
              '恢复会替换本机所有空间。请先保存当前库的备份。程序只核对日常空间和你提供密码的空间，无法检查其他未知密码空间。',
              '替换',
            ),
            spacePassword: () =>
                _prompts.ask('验证备份', label: '私人空间密码（未启用独立空间可留空）'),
          ),
          apply: (file, credentials) => controller.restore(
            file,
            credentials.backupPassword,
            credentials.spacePassword,
          ),
        ),
      );
    } catch (error) {
      if (current()) _message('$error');
    }
  }
}
