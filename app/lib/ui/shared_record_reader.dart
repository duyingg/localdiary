import 'package:flutter/material.dart';

import '../core/diary_entry.dart';
import 'series_reader.dart';
import 'widgets/record_detail.dart';

/// Owns a reader route and its verification button. The frozen content and
/// its access status must refer to the same record incarnation.
class SharedRecordReader extends StatefulWidget {
  const SharedRecordReader({
    super.key,
    required this.entry,
    required this.changes,
    required this.access,
    required this.verificationSaved,
    required this.verify,
  });
  final DiaryEntry entry;
  final Listenable changes;
  final RecordAccess? Function() access;
  final bool Function() verificationSaved;
  final Future<void> Function(bool Function()) verify;

  @override
  State<SharedRecordReader> createState() => _SharedRecordReaderState();
}

class _SharedRecordReaderState extends State<SharedRecordReader> {
  bool _verifying = false;
  bool get _visible => mounted && ModalRoute.of(context)?.isCurrent == true;

  Future<void> _verify() async {
    if (_verifying || !_visible) return;
    setState(() => _verifying = true);
    try {
      await widget.verify(() => _visible);
    } finally {
      if (mounted) setState(() => _verifying = false);
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.changes,
    builder: (context, _) {
      final access = widget.access();
      if (access == null) {
        return Scaffold(
          appBar: AppBar(title: Text(widget.entry.title)),
          body: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                widget.verificationSaved()
                    ? '来源核对已保存，当前记录待重新读取。请返回列表重试。'
                    : '记录内容或来源状态已变化，请返回列表重新读取后再核对。',
              ),
            ),
          ),
        );
      }
      final onVerify = _verifying ? null : _verify;
      if (widget.entry.type == '连载') {
        return SeriesReader(
          entry: widget.entry,
          access: access,
          onVerify: onVerify,
        );
      }
      return Scaffold(
        appBar: AppBar(title: Text(widget.entry.title)),
        body: RecordDetail(
          entry: widget.entry,
          access: access,
          onVerify: onVerify,
        ),
      );
    },
  );
}
