import 'package:flutter/material.dart';

import '../core/series_document.dart';
import 'series_edit_controller.dart';

class SeriesChapterEditor extends StatefulWidget {
  const SeriesChapterEditor({
    super.key,
    required this.owner,
    required this.edit,
  });
  final SeriesEditController owner;
  final ChapterEdit edit;

  @override
  State<SeriesChapterEditor> createState() => SeriesChapterEditorState();
}

class SeriesChapterEditorState extends State<SeriesChapterEditor> {
  bool allowPop = false;
  late final TextEditingController title = TextEditingController(
    text: widget.edit.initial?.title ?? '',
  );
  late final TextEditingController body = TextEditingController(
    text: widget.edit.initial?.body ?? '',
  );

  @override
  void initState() {
    super.initState();
    title.addListener(_activity);
    body.addListener(_activity);
  }

  void _activity() {
    if (!widget.owner.acceptsEdits) return;
    widget.owner.updateChapter(
      widget.edit,
      widget.edit.initial == null &&
              title.text.trim().isEmpty &&
              body.text.trim().isEmpty
          ? null
          : SeriesChapter(
              title: title.text.trim().isEmpty ? '未命名内容' : title.text.trim(),
              body: body.text,
              createdAt: widget.edit.createdAt,
            ),
    );
  }

  @override
  void dispose() {
    title.dispose();
    body.dispose();
    super.dispose();
  }

  void _finish() {
    if (!mounted ||
        allowPop ||
        !widget.owner.acceptsEdits ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    if (title.text.trim().isEmpty) {
      if (widget.edit.initial == null && body.text.trim().isEmpty) {
        setState(() => allowPop = true);
        Navigator.pop(context);
        return;
      }
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('请填写内容标题')));
      return;
    }
    setState(() => allowPop = true);
    Navigator.pop(
      context,
      SeriesChapter(
        title: title.text.trim(),
        body: body.text,
        createdAt: widget.edit.createdAt,
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.owner,
    builder: (context, _) => widget.owner.locked
        ? const Scaffold(body: SizedBox.expand())
        : PopScope(
            canPop: allowPop,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop) _finish();
            },
            child: Scaffold(
              appBar: AppBar(
                leading: BackButton(onPressed: _finish),
                title: Text(widget.edit.initial == null ? '新建内容' : '编辑内容'),
                actions: [
                  Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: FilledButton(
                      onPressed: _finish,
                      child: const Text('完成'),
                    ),
                  ),
                ],
              ),
              body: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 760),
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(24, 24, 24, 80),
                    children: [
                      Text('标题', style: Theme.of(context).textTheme.bodyMedium),
                      const SizedBox(height: 8),
                      TextField(
                        controller: title,
                        decoration: const InputDecoration(hintText: '输入标题'),
                      ),
                      const SizedBox(height: 24),
                      Text('内容', style: Theme.of(context).textTheme.bodyMedium),
                      const SizedBox(height: 8),
                      TextField(
                        controller: body,
                        minLines: 10,
                        maxLines: null,
                        decoration: const InputDecoration(hintText: '写下内容…'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
  );
}
