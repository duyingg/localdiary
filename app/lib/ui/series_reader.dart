import 'package:flutter/material.dart';

import '../core/diary_entry.dart';
import '../core/series_document.dart';
import 'widgets/record_detail.dart';

class SeriesReader extends StatelessWidget {
  const SeriesReader({
    super.key,
    required this.entry,
    required this.access,
    this.onVerify,
  });
  final DiaryEntry entry;
  final RecordAccess access;
  final VoidCallback? onVerify;
  @override
  Widget build(BuildContext context) {
    final document = SeriesDocument.parse(entry.body);
    return Scaffold(
      appBar: AppBar(title: Text(entry.title)),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          Card(
            child: ListTile(
              leading: Icon(
                access.verified
                    ? Icons.verified_user_outlined
                    : Icons.warning_amber_outlined,
              ),
              title: Text(access.verified ? '来源身份已核对' : '共享连载的来源尚未核对'),
              subtitle: const Text('请从原空间取得验证代码并独立核对。'),
              trailing: access.authorCode == null || access.verified
                  ? null
                  : TextButton(onPressed: onVerify, child: const Text('核对')),
            ),
          ),
          SelectableText(document.synopsis),
          for (final chapter in document.chapters)
            ExpansionTile(
              title: Text(chapter.title),
              children: [
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: SelectableText(chapter.body),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
