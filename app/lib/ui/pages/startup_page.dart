import 'package:flutter/material.dart';

import '../../core/credential_input.dart';
import '../startup_controller.dart';
import '../transfer_workflow.dart';

/// First run asks for no credentials. Advanced features are configured later.
class StartupSetupPage extends StatefulWidget {
  const StartupSetupPage({
    super.key,
    required this.view,
    required this.onCreate,
    required this.onRestore,
    required this.onRetry,
  });
  final StartupView view;
  final void Function(ArchiveCreation) onCreate;
  final void Function(RestoreCredentials) onRestore;
  final VoidCallback onRetry;
  @override
  State<StartupSetupPage> createState() => _StartupSetupPageState();
}

class _StartupSetupPageState extends State<StartupSetupPage> {
  final password = TextEditingController();
  final spacePassword = TextEditingController();
  bool restoring = false;
  String? error;
  bool get hasArchive =>
      widget.view.archiveExists || widget.view.commit != StartupCommit.none;

  void clear() {
    password.clear();
    spacePassword.clear();
  }

  @override
  void didUpdateWidget(StartupSetupPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.view.commit != oldWidget.view.commit ||
        (widget.view.archiveExists && !oldWidget.view.archiveExists)) {
      clear();
      restoring = false;
      error = null;
    }
  }

  @override
  void dispose() {
    clear();
    password.dispose();
    spacePassword.dispose();
    super.dispose();
  }

  void submit() {
    if (widget.view.busy) return;
    if (!restoring) {
      widget.onCreate(const ArchiveCreation.daily());
      return;
    }
    try {
      CredentialInput.password(password.text, allowEmpty: false);
      CredentialInput.password(spacePassword.text);
      final input = (
        backupPassword: password.text,
        spacePassword: spacePassword.text,
      );
      setState(() => error = null);
      widget.onRestore(input);
    } catch (e) {
      setState(() => error = '$e');
    }
  }

  void toggleRestore() {
    if (widget.view.busy) return;
    setState(() {
      restoring = !restoring;
      error = null;
      clear();
    });
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('僧帽档案')),
    body: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(28, 36, 28, 32),
          children: [
            Icon(
              restoring ? Icons.restore_outlined : Icons.edit_note_outlined,
              size: 56,
              color: Theme.of(context).colorScheme.primary,
            ),
            const SizedBox(height: 24),
            Text(
              restoring
                  ? '恢复已有记录'
                  : hasArchive
                  ? '重新打开记录'
                  : '从今天开始记录',
              style: Theme.of(context).textTheme.headlineMedium,
            ),
            const SizedBox(height: 16),
            Text(
              restoring
                  ? '填写备份密码。未启用独立空间的日常备份无需私人空间密码；其他备份还需其中一个私人空间的密码。'
                  : hasArchive
                  ? '档案已经保留在本机，重新打开即可继续。'
                  : '日记、待办和灵感都保存在本机。先开始使用，私人空间和密码恢复可稍后到“设置 → 高级设置”配置。',
            ),
            if (!hasArchive && !restoring) ...[
              const SizedBox(height: 16),
              const Text('日常记录不设密码，持有档案文件的人可以读取；敏感内容请在启用私人空间后记录。'),
            ],
            if (restoring) ...[
              const SizedBox(height: 24),
              for (final input in [
                (password, '独立备份密码'),
                (spacePassword, '私人空间密码（未启用独立空间可留空）'),
              ])
                Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: TextField(
                    controller: input.$1,
                    enabled: !widget.view.busy,
                    obscureText: true,
                    autocorrect: false,
                    enableSuggestions: false,
                    enableIMEPersonalizedLearning: false,
                    decoration: InputDecoration(labelText: input.$2),
                  ),
                ),
            ],
            if (error != null || widget.view.error != null)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 16),
                child: SelectableText(error ?? widget.view.error!),
              ),
            const SizedBox(height: 28),
            if (widget.view.busy) ...[
              const LinearProgressIndicator(),
              const SizedBox(height: 12),
              Text(widget.view.progress ?? '正在准备…'),
            ],
            const SizedBox(height: 16),
            FilledButton(
              onPressed: widget.view.busy
                  ? null
                  : hasArchive && !restoring
                  ? widget.onRetry
                  : submit,
              child: Text(
                restoring
                    ? '选择备份并恢复'
                    : hasArchive
                    ? switch (widget.view.commit) {
                        StartupCommit.created => '重新打开已创建的档案',
                        StartupCommit.restored => '重新打开已恢复的档案',
                        StartupCommit.none => '重新打开档案',
                      }
                    : '开始记录',
              ),
            ),
            TextButton(
              onPressed: widget.view.busy ? null : toggleRestore,
              child: Text(
                restoring
                    ? hasArchive
                          ? '返回档案状态'
                          : '返回'
                    : '从加密备份恢复',
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
