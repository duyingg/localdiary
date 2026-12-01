import 'package:flutter/material.dart';

/// Widget-owned input; retained callbacks are inert after disposal/coverage.
class ChecklistItemDialog extends StatefulWidget {
  const ChecklistItemDialog({
    super.key,
    required this.initial,
    required this.complete,
    required this.canUse,
    this.onActivity,
  });
  final String? initial;
  final ValueChanged<String?> complete;
  final bool Function() canUse;
  final VoidCallback? onActivity;
  @override
  State<ChecklistItemDialog> createState() => _ChecklistItemDialogState();
}

class _ChecklistItemDialogState extends State<ChecklistItemDialog> {
  late final input = TextEditingController(text: widget.initial ?? '');
  bool get usable => mounted && widget.canUse();
  void finish([String? submitted]) {
    if (!usable) {
      widget.complete(null);
      return;
    }
    final value = (submitted ?? input.text).trim();
    widget.complete(value.isEmpty ? null : value);
  }

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.initial == null ? '添加清单项' : '修改清单项'),
    scrollable: true,
    content: TextFormField(
      controller: input,
      autofocus: true,
      decoration: const InputDecoration(labelText: '清单内容'),
      onFieldSubmitted: finish,
      onChanged: (_) {
        if (usable) widget.onActivity?.call();
      },
    ),
    actions: [
      TextButton(
        onPressed: () => widget.complete(null),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: finish, child: const Text('完成')),
    ],
  );
}

/// Calendar and typed-date entry share one selected value and one validation
/// boundary. Material widgets retain locale parsing, navigation and semantics.
class RecordDateDialog extends StatefulWidget {
  const RecordDateDialog({
    super.key,
    required this.initial,
    required this.complete,
    required this.canUse,
    this.onActivity,
  });
  final DateTime initial;
  final ValueChanged<DateTime?> complete;
  final bool Function() canUse;
  final VoidCallback? onActivity;
  static final first = DateTime(1900), last = DateTime(2100);
  @override
  State<RecordDateDialog> createState() => _RecordDateDialogState();
}

class _RecordDateDialogState extends State<RecordDateDialog> {
  final form = GlobalKey<FormState>();
  late DateTime selected;
  bool typing = false;
  bool get usable => mounted && widget.canUse();
  @override
  void initState() {
    super.initState();
    final date = DateUtils.dateOnly(widget.initial);
    selected = date.isBefore(RecordDateDialog.first)
        ? RecordDateDialog.first
        : date.isAfter(RecordDateDialog.last)
        ? RecordDateDialog.last
        : date;
  }

  void finish() {
    if (!usable) {
      widget.complete(null);
      return;
    }
    if (typing) {
      if (!form.currentState!.validate()) return;
      form.currentState!.save();
    }
    widget.complete(selected);
  }

  @override
  Widget build(BuildContext context) {
    final labels = MaterialLocalizations.of(context);
    // Avoid the SDK month PageView precision assertion at fractional widths
    // across this 200-year range, without reducing text scale or date range.
    final available = MediaQuery.sizeOf(context).width - 48;
    final contentWidth = available.clamp(0.0, 360.0).floorToDouble();
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 24),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
      scrollable: true,
      title: Row(
        children: [
          const Expanded(child: Text('选择日期')),
          IconButton(
            tooltip: typing ? '使用日历选择' : '输入日期',
            onPressed: () {
              if (!usable) return;
              if (typing) {
                if (!form.currentState!.validate()) return;
                form.currentState!.save();
              }
              widget.onActivity?.call();
              setState(() => typing = !typing);
            },
            icon: Icon(typing ? Icons.calendar_today : Icons.edit_outlined),
          ),
        ],
      ),
      content: SizedBox(
        width: contentWidth,
        child: typing
            ? Form(
                key: form,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
                  child: InputDatePickerFormField(
                    initialDate: selected,
                    firstDate: RecordDateDialog.first,
                    lastDate: RecordDateDialog.last,
                    autofocus: true,
                    onDateSaved: (value) {
                      if (usable && typing) selected = value;
                    },
                    onDateSubmitted: (value) {
                      if (usable && typing) {
                        selected = value;
                        finish();
                      }
                    },
                  ),
                ),
              )
            : CalendarDatePicker(
                initialDate: selected,
                firstDate: RecordDateDialog.first,
                lastDate: RecordDateDialog.last,
                onDateChanged: (value) {
                  if (usable && !typing) {
                    widget.onActivity?.call();
                    setState(() => selected = value);
                  }
                },
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => widget.complete(null),
          child: Text(labels.cancelButtonLabel),
        ),
        FilledButton(onPressed: finish, child: Text(labels.okButtonLabel)),
      ],
    );
  }
}
