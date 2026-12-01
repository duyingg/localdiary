import 'package:flutter/material.dart';

import '../../core/diary_entry.dart';
import 'diary_components.dart';
import 'diary_image_view.dart';

class RecordAccess {
  const RecordAccess({
    required this.canManage,
    required this.verified,
    required this.authorCode,
    required this.spaceName,
  });
  final bool canManage, verified;
  final String? authorCode;
  final String spaceName;
}

class RecordDetail extends StatelessWidget {
  const RecordDetail({
    super.key,
    required this.entry,
    required this.access,
    this.onEdit,
    this.onShare,
    this.onVerify,
    this.onSetTask,
  });
  final DiaryEntry? entry;
  final RecordAccess access;
  final VoidCallback? onEdit, onShare, onVerify;
  final void Function(int, bool)? onSetTask;
  @override
  Widget build(BuildContext context) {
    final entry = this.entry;
    if (entry == null) {
      return const DiaryEmptyState(title: '选择一条记录', message: '记录内容会显示在这里。');
    }
    final date = DateTime.tryParse(entry.date);
    final readOnly = !access.canManage;
    return ListView(
      padding: const EdgeInsets.all(32),
      children: [
        if (!access.canManage)
          Card(
            child: ListTile(
              leading: Icon(
                access.verified
                    ? Icons.verified_user_outlined
                    : Icons.warning_amber_outlined,
              ),
              title: Text(access.verified ? '来源身份已核对' : '共享记录的来源尚未核对'),
              subtitle: Text(
                access.authorCode == null
                    ? '这条记录缺少来源验证信息，暂时无法核对。'
                    : '请从原空间取得验证代码并独立核对；仅凭此档案显示的代码不能确认来源身份。',
              ),
              trailing: access.authorCode == null || access.verified
                  ? null
                  : TextButton(onPressed: onVerify, child: const Text('核对')),
            ),
          ),
        Text(
          entry.type,
          style: TextStyle(color: Theme.of(context).colorScheme.primary),
        ),
        const SizedBox(height: 16),
        InkWell(
          onTap: readOnly ? null : onEdit,
          child: Text(
            entry.title.isEmpty ? '无标题' : entry.title,
            style: Theme.of(context).textTheme.headlineMedium,
          ),
        ),
        const SizedBox(height: 10),
        Text(
          date == null
              ? entry.date
              : '${date.year}年${date.month}月${date.day}日  ${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}',
        ),
        const SizedBox(height: 25),
        Divider(color: Theme.of(context).dividerColor),
        const SizedBox(height: 24),
        if (entry.type == '备忘录')
          for (final line in entry.body.split('\n').asMap().entries)
            if (line.value.startsWith('- [ ] ') ||
                line.value.startsWith('- [x] '))
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(line.value.substring(6)),
                value: line.value.startsWith('- [x] '),
                onChanged: readOnly
                    ? null
                    : (value) => onSetTask?.call(line.key, value!),
              )
            else if (line.value.trim().isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: SelectableText(
                  line.value,
                  style: Theme.of(context).textTheme.bodyLarge
                      ?.copyWith(height: 1.8),
                ),
              ),
        if (entry.type != '备忘录')
          SelectableText(
            entry.body.isEmpty ? '暂无正文' : entry.body,
            style: Theme.of(context).textTheme.bodyLarge?.copyWith(height: 1.8),
          ),
        if (entry.images.isNotEmpty) ...[
          const SizedBox(height: 24),
          for (final photo in entry.images)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: DiaryImageView(photo: photo),
              ),
            ),
        ],
        if (entry.tags.trim().isNotEmpty) ...[
          const SizedBox(height: 20),
          Wrap(
            spacing: 8,
            children: [
              for (final tag in entry.tags.split(','))
                if (tag.trim().isNotEmpty) Chip(label: Text(tag.trim())),
            ],
          ),
        ],
        const SizedBox(height: 28),
        const Divider(),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.lock_outline),
          title: const Text('访问权限'),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [Text(access.spaceName), const Icon(Icons.chevron_right)],
          ),
          onTap: readOnly ? null : onShare,
        ),
      ],
    );
  }
}
