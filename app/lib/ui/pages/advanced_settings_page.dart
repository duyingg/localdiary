import 'package:flutter/material.dart';

import '../../core/recovery_policy.dart';
import '../settings_controller.dart';
import '../widgets/diary_components.dart';

class AdvancedSettingsPage extends StatelessWidget {
  const AdvancedSettingsPage({
    super.key,
    required this.data,
    required this.session,
    required this.onBack,
    required this.onAction,
  });
  final SettingsData data;
  final Widget session;
  final VoidCallback onBack;
  final ValueChanged<SpaceAction>? onAction;
  Widget _row(String title, String description, SpaceAction action) => ListTile(
    title: Text(title),
    subtitle: description.isEmpty ? null : Text(description),
    onTap: onAction == null ? null : () => onAction!(action),
  );
  Widget _section(BuildContext context, String title, String description) =>
      Padding(
        padding: const EdgeInsets.only(top: 28, bottom: 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(
              header: true,
              child: Text(
                title,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            const SizedBox(height: 6),
            Text(description, style: Theme.of(context).textTheme.bodySmall),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.fromLTRB(24, 4, 24, 110),
    children: [
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: onBack,
          icon: const Icon(Icons.arrow_back),
          label: const Text('设置'),
        ),
      ),
      PageHeading(title: '高级设置', subtitle: '按需启用，不影响日常记录', action: session),
      _section(context, '独立空间', '需要分开保存私人内容时再设置。'),
      if (data.creationPending)
        _row('启用独立空间', '首次使用时设置创建口令，与私人空间密码分开保管', SpaceAction.enableSpaces)
      else ...[
        _row('新增独立空间', '使用单独保管的创建口令', SpaceAction.create),
        _row('更换创建口令', '只改变新增空间的凭据，不改变已有空间', SpaceAction.creationPassword),
      ],
      _section(context, '共享与来源', '需要与其他空间分享记录时使用。'),
      _row('我的共享码', '交给需要向你共享记录的人', SpaceAction.shareCode),
      if (!data.isFree) ...[
        _row('共享接收记录', '查看已核对的来源与版本变化', SpaceAction.receipts),
        _row('我的来源验证代码', '通过可信渠道交给收件人，供其核对来源', SpaceAction.authorCode),
      ],
      _section(context, '密码恢复', '恢复卡需另外保管；没有配置时不会自动获得找回能力。'),
      if (data.recoveryPolicy == RecoveryPolicy.available) ...[
        if (!data.isFree)
          _row('配置恢复授权', '保存并启用恢复卡，替换已有授权', SpaceAction.configureRecovery),
        _row('重置遗忘密码', '使用恢复卡、辅助空间口令和两道答案', SpaceAction.recover),
      ],
      if (!data.recoveryConfigured)
        _row('设置密码恢复方式', '尚未选择，需要时再决定', SpaceAction.recoveryPolicy)
      else
        ListTile(
          title: const Text('全程序找回策略'),
          subtitle: Text(
            data.recoveryPolicy == RecoveryPolicy.available
                ? '允许按需配置恢复卡'
                : '不提供密码找回；设置后不可更改',
          ),
        ),
      if (!data.isFree) ...[
        _section(context, '密钥与授权管理', '仅在需要撤销授权或更换身份时使用，操作前会说明影响。'),
        _row('撤销恢复授权', '让已有恢复卡不能恢复当前档案', SpaceAction.revokeRecovery),
        _row('轮换共享与签名密钥', '重加密自有记录，并更换对外共享码和验证代码', SpaceAction.rotateKeys),
        _row('清除历史接收密钥', '将无法读取仅发给旧共享码的记录', SpaceAction.forgetHistoricalKeys),
      ],
    ],
  );
}
