import 'dart:async';

import 'package:flutter/material.dart';

import 'diary_components.dart';

/// A fixed lifetime starts once on mount. Rebuilds and visibility toggles do
/// not extend it. Disposing or finishing the sheet always cancels the timer.
class SecretSheet extends StatefulWidget {
  const SecretSheet({
    super.key,
    required this.title,
    required this.secret,
    required this.complete,
    this.onActivity,
    this.initiallyVisible = false,
    this.acceptLabel,
    this.explanation,
    this.lifetime = const Duration(seconds: 20),
  });
  final String title, secret;
  final void Function(bool?) complete;
  final VoidCallback? onActivity;
  final bool initiallyVisible;
  final String? acceptLabel, explanation;
  final Duration lifetime;

  @override
  State<SecretSheet> createState() => _SecretSheetState();
}

class _SecretSheetState extends State<SecretSheet> {
  late final Timer _timer;
  late bool _visible;
  bool _finished = false;
  @override
  void initState() {
    super.initState();
    _visible = widget.initiallyVisible;
    _timer = Timer(widget.lifetime, () => _finish(null));
  }

  void _finish(bool? result) {
    if (!mounted || _finished) return;
    _timer.cancel();
    setState(() {
      _finished = true;
      _visible = false;
    });
    widget.complete(result);
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SheetPanel(
    title: Text(widget.title),
    content: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_visible && !_finished)
          SelectableText(widget.secret, style: const TextStyle(fontSize: 22))
        else
          const Text('••••••••', style: TextStyle(fontSize: 22)),
        const SizedBox(height: 16),
        if (widget.explanation != null) Text(widget.explanation!),
        Text('此窗口会在 ${widget.lifetime.inSeconds} 秒后自动关闭。'),
      ],
    ),
    actions: [
      TextButton(
        onPressed: _finished
            ? null
            : () {
                if (!mounted || _finished) return;
                widget.onActivity?.call();
                setState(() => _visible = !_visible);
              },
        child: Text(_visible ? '遮盖' : '显示'),
      ),
      if (widget.acceptLabel != null)
        TextButton(onPressed: () => _finish(false), child: const Text('取消')),
      FilledButton(
        onPressed: () => _finish(widget.acceptLabel == null ? null : true),
        child: Text(widget.acceptLabel ?? '关闭'),
      ),
    ],
  );
}
