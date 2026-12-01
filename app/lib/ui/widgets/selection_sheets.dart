import 'package:flutter/material.dart';

import '../../platform/device_calendar.dart';
import 'diary_components.dart';

/// The route owns its input until dismissal. Navigation is supplied by the
/// owning prompt rather than inferred from this widget's current Navigator.
class NameEditorSheet extends StatefulWidget {
  const NameEditorSheet({
    super.key,
    required this.name,
    required this.complete,
    required this.canUse,
    required this.onActivity,
  });
  final String name;
  final ValueChanged<String?> complete;
  final bool Function() canUse;
  final VoidCallback onActivity;
  @override
  State<NameEditorSheet> createState() => _NameEditorSheetState();
}

class _NameEditorSheetState extends State<NameEditorSheet> {
  late final controller = TextEditingController(text: widget.name);
  bool _finished = false;
  String? _error;

  void _finish(String? value) {
    if (!mounted || _finished) return;
    _finished = true;
    controller.clear();
    widget.complete(value);
  }

  void _submit() {
    if (!mounted || _finished) return;
    if (!widget.canUse()) {
      _finish(null);
      return;
    }
    final value = controller.text.trim();
    if (value.isEmpty || value.runes.length > 24) {
      setState(() => _error = '名称需为 1～24 个字符');
      return;
    }
    _finish(value);
  }

  @override
  void dispose() {
    controller.clear();
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SheetPanel(
    title: const Text('更改空间名称'),
    content: TextField(
      controller: controller,
      autofocus: true,
      maxLength: 24,
      onChanged: (_) {
        if (!mounted || _finished || !widget.canUse()) return;
        widget.onActivity();
        if (_error != null) setState(() => _error = null);
      },
      onSubmitted: (_) => _submit(),
      decoration: InputDecoration(labelText: '空间名称', errorText: _error),
    ),
    actions: [
      TextButton(onPressed: () => _finish(null), child: const Text('取消')),
      FilledButton(onPressed: _submit, child: const Text('保存')),
    ],
  );
}

class CalendarSelectionSheet extends StatefulWidget {
  CalendarSelectionSheet({
    super.key,
    required List<DeviceCalendarSource> sources,
    required Set<int> selected,
    required this.complete,
    required this.canUse,
    required this.onActivity,
  }) : sources = List.unmodifiable(sources),
       selected = Set.unmodifiable(selected);
  final List<DeviceCalendarSource> sources;
  final Set<int> selected;
  final ValueChanged<Set<int>?> complete;
  final bool Function() canUse;
  final VoidCallback onActivity;
  @override
  State<CalendarSelectionSheet> createState() => _CalendarSelectionSheetState();
}

class _CalendarSelectionSheetState extends State<CalendarSelectionSheet> {
  late final selected = widget.selected.intersection(
    widget.sources.map((e) => e.id).toSet(),
  );
  bool _finished = false;

  void _submit() {
    if (!mounted || _finished) return;
    _finished = true;
    final value = widget.canUse() ? Set<int>.unmodifiable(selected) : null;
    selected.clear();
    widget.complete(value);
  }

  @override
  void dispose() {
    selected.clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SheetPanel(
    title: const Text('选择节日日历'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text('仅为当前空间选择日历，其他空间互不影响。'),
        SizedBox(
          height:
              ((MediaQuery.sizeOf(context).height -
                          MediaQuery.viewInsetsOf(context).bottom) *
                      .45)
                  .clamp(100.0, 360.0),
          child: ListView.builder(
            itemCount: widget.sources.length,
            itemBuilder: (_, index) {
              final source = widget.sources[index];
              return CheckboxListTile(
                title: Text(source.name),
                value: selected.contains(source.id),
                onChanged: (value) {
                  if (!mounted || _finished || !widget.canUse()) return;
                  widget.onActivity();
                  setState(() {
                    if (value == true) {
                      selected.add(source.id);
                    } else {
                      selected.remove(source.id);
                    }
                  });
                },
              );
            },
          ),
        ),
      ],
    ),
    actions: [FilledButton(onPressed: _submit, child: const Text('完成'))],
  );
}
