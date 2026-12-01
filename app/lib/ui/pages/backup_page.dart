import 'package:flutter/material.dart';

import '../settings_controller.dart';
import '../widgets/diary_components.dart';

class BackupPage extends StatelessWidget {
  const BackupPage({
    super.key,
    required this.session,
    required this.onBack,
    required this.onAction,
  });
  final Widget session;
  final VoidCallback onBack;
  final ValueChanged<BackupAction>? onAction;
  VoidCallback? action(BackupAction value) =>
      onAction == null ? null : () => onAction!(value);
  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(24),
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: onBack,
            icon: const Icon(Icons.arrow_back),
            label: const Text('设置'),
          ),
        ),
        PageHeading(title: '本地备份', subtitle: '用独立密码保护导出的资料', action: session),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Text('完整备份包含全部空间与记录。恢复完整备份会替换本机当前库。'),
          ),
        ),
        const SizedBox(height: 24),
        Text('可见记录', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        ListTile(
          leading: const Icon(Icons.ios_share_outlined),
          title: const Text('导出当前可见记录'),
          subtitle: const Text('独立加密资料包'),
          trailing: const Icon(Icons.chevron_right),
          onTap: action(BackupAction.exportVisible),
        ),
        ListTile(
          leading: const Icon(Icons.file_download_outlined),
          title: const Text('导入加密资料包'),
          subtitle: const Text('作为新记录加入当前空间'),
          trailing: const Icon(Icons.chevron_right),
          onTap: action(BackupAction.importVisible),
        ),
        ...[
          const SizedBox(height: 24),
          Text('完整日记库', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 8),
          ListTile(
            leading: const Icon(Icons.backup_outlined),
            title: const Text('创建完整加密备份'),
            subtitle: Text('保存整个独立空间档案的密文'),
            trailing: const Icon(Icons.chevron_right),
            onTap: action(BackupAction.exportFull),
          ),
          ListTile(
            leading: const Icon(Icons.restore_outlined),
            title: const Text('恢复加密备份'),
            subtitle: const Text('替换当前本地日记库'),
            trailing: const Icon(Icons.chevron_right),
            onTap: action(BackupAction.restore),
          ),
        ],
        const SizedBox(height: 24),
        Text(
          '新备份密码至少 12 字符，建议与空间密码不同并使用至少 16 字符的随机独特口令；备份文件被复制后也可能遭到离线猜测。',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }
}
