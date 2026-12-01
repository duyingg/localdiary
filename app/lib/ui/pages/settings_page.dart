import 'package:flutter/material.dart';

import '../settings_controller.dart';
import '../widgets/diary_components.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({
    super.key,
    required this.data,
    required this.session,
    required this.onAction,
    required this.onLock,
  });
  final SettingsData data;
  final Widget session;
  final ValueChanged<SettingsAction>? onAction;
  final VoidCallback onLock;
  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.fromLTRB(24, 4, 24, 110),
    children: [
      ReferencePageHeader(
        title: '设置',
        session: session,
        padding: const EdgeInsets.fromLTRB(0, 0, 0, 20),
      ),
      Text(
        '当前会话 · ${data.name}',
        style: Theme.of(context).textTheme.titleMedium,
      ),
      _row(
        context,
        Icons.shield_outlined,
        '空间名称',
        data.name,
        SettingsAction.rename,
      ),
      if (!data.isFree)
        _row(
          context,
          Icons.password_outlined,
          '修改当前空间密码',
          '',
          SettingsAction.password,
        ),
      const SizedBox(height: 26),
      _row(
        context,
        Icons.palette_outlined,
        '外观与皮肤',
        data.dark ? '深色' : '浅色',
        SettingsAction.appearance,
      ),
      _row(
        context,
        Icons.lock_clock_outlined,
        '自动锁定',
        '${data.idleMinutes}分钟',
        SettingsAction.idle,
      ),
      const SizedBox(height: 26),
      _row(context, Icons.storage_outlined, '本地备份', '', SettingsAction.backup),
      _row(context, Icons.delete_outline, '回收站', '', SettingsAction.trash),
      const SizedBox(height: 26),
      _row(
        context,
        Icons.tune_outlined,
        '高级设置',
        '独立空间、共享与恢复',
        SettingsAction.advanced,
      ),
      _row(context, Icons.help_outline, '使用帮助', '', SettingsAction.help),
      _row(context, Icons.info_outline, '关于', '', SettingsAction.about),
      const SizedBox(height: 30),
      if (!data.isFree)
        OutlinedButton.icon(
          onPressed: onLock,
          icon: const Icon(Icons.lock_outline),
          label: const Text('锁定当前会话'),
        ),
    ],
  );
  Widget _row(
    BuildContext context,
    IconData icon,
    String title,
    String value,
    SettingsAction action,
  ) => LayoutBuilder(
    builder: (context, constraints) {
      final inline =
          constraints.maxWidth >= 340 &&
          MediaQuery.textScalerOf(context).scale(14) <= 17 &&
          value.runes.length <= 8;
      return Column(
        children: [
          ListTile(
            contentPadding: EdgeInsets.zero,
            minVerticalPadding: 18,
            leading: Icon(icon, size: 26),
            title: Text(title, style: Theme.of(context).textTheme.titleMedium),
            subtitle: value.isEmpty || inline ? null : Text(value),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (inline && value.isNotEmpty) Text(value),
                const SizedBox(width: 6),
                const Icon(Icons.chevron_right),
              ],
            ),
            onTap: onAction == null ? null : () => onAction!(action),
          ),
          const Divider(height: 1),
        ],
      );
    },
  );
}
