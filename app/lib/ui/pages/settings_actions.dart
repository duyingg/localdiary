part of '../home_page.dart';

extension _SettingsActions on _HomePageState {
  Widget _settings() => ListenableBuilder(
    listenable: settings,
    builder: (_, _) {
      final origin = controller.capture();
      final data = SettingsData(
        name: vault.spaceName,
        isFree: vault.isFree,
        dark: vault.darkAppearance,
        idleMinutes: vault.idleMinutes,
        recoveryPolicy: vault.recoveryPolicy,
        creationPending: vault.creationSetupPending,
        recoveryConfigured: vault.recoveryPolicyConfigured,
      );
      void show(SettingsSection section) {
        if (origin.isCurrent) settings.show(section);
      }

      final page = switch (settings.section) {
        SettingsSection.root => SettingsPage(
          data: data,
          session: _sessionPill(),
          onLock: () {
            if (origin.isCurrent) _lock();
          },
          onAction: settings.busy
              ? null
              : (action) => _runSetting(origin, () async {
                  switch (action) {
                    case SettingsAction.rename:
                      await _editSpaceName();
                    case SettingsAction.appearance:
                      await _editAppearance();
                    case SettingsAction.idle:
                      await _editIdle();
                    case SettingsAction.advanced:
                      show(SettingsSection.advanced);
                    case SettingsAction.password:
                      await _changeOwnPassword();
                    case SettingsAction.backup:
                      show(SettingsSection.backup);
                    case SettingsAction.trash:
                      show(SettingsSection.trash);
                    case SettingsAction.help:
                      await Navigator.push<void>(
                        context,
                        MaterialPageRoute(
                          builder: (_) => HelpPage(onActivity: _activity),
                        ),
                      );
                    case SettingsAction.about:
                      await Navigator.push<void>(
                        context,
                        MaterialPageRoute(
                          builder: (_) => AboutPage(onActivity: _activity),
                        ),
                      );
                  }
                }),
        ),
        SettingsSection.advanced => AdvancedSettingsPage(
          data: data,
          session: _sessionPill(),
          onBack: () => show(SettingsSection.root),
          onAction: settings.busy
              ? null
              : (action) => _runSetting(origin, () async {
                  switch (action) {
                    case SpaceAction.rename:
                      await _editSpaceName();
                    case SpaceAction.shareCode:
                      await _showSpaceCode(origin, author: false);
                    case SpaceAction.authorCode:
                      await _showSpaceCode(origin, author: true);
                    case SpaceAction.receipts:
                      await _showReceivedRecords(origin);
                    case SpaceAction.create:
                      await _createIndependent();
                    case SpaceAction.enableSpaces:
                      await _enableIndependentSpaces();
                    case SpaceAction.recoveryPolicy:
                      await _chooseRecoveryPolicy();
                    case SpaceAction.creationPassword:
                      await _changeCreationPassword();
                    case SpaceAction.password:
                      await _changeOwnPassword();
                    case SpaceAction.rotateKeys:
                      await _rotateSpaceKeys();
                    case SpaceAction.forgetHistoricalKeys:
                      await _forgetHistoricalKeys();
                    case SpaceAction.configureRecovery:
                      await _configureIndependentRecovery();
                    case SpaceAction.revokeRecovery:
                      await _revokeIndependentRecovery();
                    case SpaceAction.recover:
                      await _recoverIndependent();
                  }
                }),
        ),
        SettingsSection.backup => BackupPage(
          session: _sessionPill(),
          onBack: () => show(SettingsSection.root),
          onAction: settings.busy
              ? null
              : (action) => _runSetting(origin, () async {
                  switch (action) {
                    case BackupAction.exportVisible:
                      await _exportVisible();
                    case BackupAction.importVisible:
                      await _importVisible();
                    case BackupAction.exportFull:
                      await _backup();
                    case BackupAction.restore:
                      await _restore();
                  }
                }),
        ),
        SettingsSection.trash => _trash(),
      };
      return PopScope<Object?>(
        canPop: settings.section == SettingsSection.root,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && mounted && origin.isCurrent) {
            show(SettingsSection.root);
          }
        },
        child: page,
      );
    },
  );

  Future<void> _runSetting(
    HomeSessionToken origin,
    Future<void> Function() action,
  ) async {
    if (!origin.isCurrent) return;
    await settings.run(() async {
      if (!origin.isCurrent) return;
      try {
        await action();
      } catch (error) {
        if (origin.isCurrent) _message('$error');
      }
    });
  }

  Future<void> _editSpaceName() async {
    final origin = controller.capture();
    final value = await selections.name(
      vault.spaceName,
      isCurrent: () => _selectionCurrent(origin),
    );
    if (value != null && _selectionCurrent(origin)) {
      await controller.renameSpace(value, origin);
    }
  }

  Future<void> _editAppearance() async {
    final origin = controller.capture();
    final value = await selections.appearance(
      vault.darkAppearance,
      isCurrent: () => _selectionCurrent(origin),
    );
    if (value != null && _selectionCurrent(origin)) {
      await controller.setAppearance(value, origin);
    }
  }

  Future<void> _editIdle() async {
    final origin = controller.capture();
    final value = await selections.idle(
      vault.spaceName,
      vault.idleMinutes,
      isCurrent: () => _selectionCurrent(origin),
    );
    if (value != null && _selectionCurrent(origin)) {
      await controller.setIdleMinutes(value, origin);
    }
  }

  Future<void> _showSpaceCode(
    HomeSessionToken origin, {
    required bool author,
  }) async {
    final code = author
        ? await origin.run((v) => v.myAuthorCode)
        : vault.shareCode;
    if (!_selectionCurrent(origin)) return;
    await selections.code(
      code,
      author: author,
      isCurrent: () => _selectionCurrent(origin),
    );
  }
}
