import 'package:flutter/material.dart';

const appVersion = '1.1.45';

class AboutPage extends StatelessWidget {
  const AboutPage({super.key, this.onActivity});
  final VoidCallback? onActivity;

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (_) => onActivity?.call(),
    child: Scaffold(
      appBar: AppBar(title: const Text('关于')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: ListView(
            padding: const EdgeInsets.all(24),
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(22),
                child: Image.asset(
                  'assets/images/sengmao_archive_cover.png',
                  height: 260,
                  fit: BoxFit.cover,
                  semanticLabel: '僧帽档案应用封面：象牙白档案本与琥珀色搭扣',
                ),
              ),
              const SizedBox(height: 28),
              Text('僧帽档案', style: Theme.of(context).textTheme.headlineMedium),
              const SizedBox(height: 8),
              Text(
                '版本 $appVersion',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 20),
              const Text('一个在本机保存日记、便签、待办与连载的离线档案。各独立空间使用自己的密钥保存内容。'),
              const SizedBox(height: 18),
              const Text('请定期在“设置 → 本地备份”创建加密备份，并妥善保管备份密码。'),
            ],
          ),
        ),
      ),
    ),
  );
}

class HelpPage extends StatelessWidget {
  const HelpPage({super.key, this.onActivity});
  final VoidCallback? onActivity;

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: (_) => onActivity?.call(),
    child: Scaffold(
      appBar: AppBar(title: const Text('使用帮助')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(24, 20, 24, 48),
            children: const [
              _HelpSection(
                '开始使用',
                '首次打开点击“开始记录”即可进入免密码日常空间。需要私人内容时，到“设置 → 高级设置 → 启用独立空间”设置创建口令，再新增私人空间。创建口令不能读取已有空间。点击右上角会话名称输入私人空间密码即可切换。日常记录对档案文件持有者可读。',
              ),
              _HelpSection(
                '记录、待办与连载',
                '沿用记录、待办、连载、日历、设置五个页面。记录支持图片、标签、日期与自动保存；连载保留章节管理和目标设置。',
              ),
              _HelpSection(
                '节日日历',
                '导入 ICS 文件只支持单日全天节日，以及每年同日重复的节日；不支持带时间、跨日、次数限制或例外日期。整份文件检查通过后才保存，重复导入相同节日不会新增。设备日历读取失败不影响已导入的节日，可以单独重试读取。各空间的选择和导入内容独立保存。',
              ),
              _HelpSection(
                '逐篇授权',
                '在记录的访问权限或连载的授权入口填写接收方共享码。没有自动高读低；排除自身会放弃本篇读取和管理能力。撤销不能收回旧副本。',
              ),
              _HelpSection(
                '双问题找回',
                '到高级设置按需选择密码恢复方式，选择一经确定不可更改；未选择时不提供恢复入口。选择允许后，配置另一个非空空间密码和两道独立答案，导出离线恢复卡。重置时同时提供卡、指定密码和答案，再设置新密码。卡中加密保存独立恢复授权，不保存原密码。保存并启用新卡会替换旧授权。改密、恢复重置、撤销授权或轮换密钥会撤销当前授权并重加密自有记录，同时更换共享码和来源验证代码。请把新代码交给相关人员。历史档案、旧备份和已复制的内容不受影响。',
              ),
              _HelpSection(
                '共享来源与接收记录',
                '来源指最初提供这篇内容的空间，不是新账号或权限等级。共享码用于接收授权；来源验证代码用于确认内容来自原空间。核对后会在当前空间加密保存已读版本，来源变化、版本倒退或内容不可读时提示异常。整库连同校验历史一起回滚，或当前空间密码泄露时，这份历史不能充当独立信任依据。',
              ),
              _HelpSection(
                '保存失败后的草稿',
                '锁定保存失败时，程序尝试在当前空间加密暂存草稿，重新输入该空间密码后恢复。原文已有新版本时另存为新记录。大草稿、剩余元数据容量不足或磁盘写入失败时只能保留内存副本，退出会丢失；请留意提示。',
              ),
              _HelpSection(
                '图片与容量',
                '每条记录最多添加 4 张 JPEG 或 PNG 图片，原图不超过 12 MiB；导入时缩小到最长边 2048 像素并清除附带信息。图片和长文本自动跨块保存。每空间拥有固定容量，容量不足会拒绝保存并保留原记录。',
              ),
              _HelpSection(
                '备份与隐私',
                '完整备份和可见资料包使用独立密码。Windows 数据及本程序临时文件使用 D 盘。旧档案、多次快照、卡片泄露、设备与屏幕不在单文件隐匿范围内。',
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _HelpSection extends StatelessWidget {
  const _HelpSection(this.title, this.body);
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 24),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        Text(body, style: Theme.of(context).textTheme.bodyLarge),
      ],
    ),
  );
}
