import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';

import '../core/deniable_store.dart';
import '../platform/application_directories.dart';
import 'credential_prompts.dart';
import 'home_page.dart';
import 'pages/startup_page.dart';
import 'startup_controller.dart';

class IndependentHome extends StatefulWidget {
  const IndependentHome({super.key, this.initialStore, this.pickBackup});
  final DeniableStore? initialStore;
  final Future<PlatformFile?> Function()? pickBackup;
  @override
  State<IndependentHome> createState() => _IndependentHomeState();
}

class _IndependentHomeState extends State<IndependentHome> {
  late final controller = StartupController(
    resolveStore: () async =>
        widget.initialStore ??
        DeniableStore.independent(
          File(
            '${(await ApplicationDirectories().dataDirectory()).path}/diary.spaces',
          ),
        ),
  );
  CredentialPrompts get prompts => CredentialPrompts(
    context: context,
    isCurrent: () => mounted && controller.isActive,
    onActivity: () {},
  );
  @override
  void initState() {
    super.initState();
    controller.start();
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final view = controller.view;
      return switch (view.phase) {
        StartupPhase.loading => const Scaffold(
          body: Center(child: CircularProgressIndicator()),
        ),
        StartupPhase.failure => Scaffold(
          appBar: AppBar(title: const Text('僧帽档案')),
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SelectableText(view.error ?? '启动失败'),
                  TextButton(
                    onPressed: view.busy ? null : controller.start,
                    child: const Text('重新读取启动状态'),
                  ),
                ],
              ),
            ),
          ),
        ),
        StartupPhase.ready => HomePage(
          initialVault: controller.vault!,
          restoredArchive: view.commit == StartupCommit.restored,
        ),
        StartupPhase.setup => StartupSetupPage(
          view: view,
          onRetry: controller.start,
          onCreate: (input) => controller.create(input),
          onRestore: (credentials) => controller.restore(
            credentials,
            select: () =>
                widget.pickBackup?.call() ??
                FilePicker.pickFile(dialogTitle: '选择独立空间加密备份'),
            confirm: () => prompts.confirm(
              '覆盖现有档案？',
              '恢复会替换现有档案。请先另行保留原文件，未知空间也会一起被替换。程序会核对日常空间和你提供密码的空间；无法检查其他未知密码空间。',
              '恢复',
            ),
          ),
        ),
      };
    },
  );
}
