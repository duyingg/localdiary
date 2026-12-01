import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/credential_generator.dart';
import 'owned_modal.dart';
import 'secret_sheet.dart';

/// Generated credentials belong to this field and its current form only.
class CredentialField extends StatefulWidget {
  const CredentialField({
    super.key,
    required this.label,
    required this.onChanged,
    required this.onActivity,
    this.controller,
    this.isCurrent,
    this.maxLength,
    this.enabled = true,
  });
  final String label;
  final ValueChanged<String> onChanged;
  final VoidCallback onActivity;
  final TextEditingController? controller;
  final bool Function()? isCurrent;
  final int? maxLength;
  final bool enabled;
  @override
  State<CredentialField> createState() => _CredentialFieldState();
}

class _CredentialFieldState extends State<CredentialField> {
  late final controller = widget.controller ?? TextEditingController();
  OwnedModal<bool>? _preview;
  bool get _current =>
      mounted && widget.enabled && (widget.isCurrent?.call() ?? true);

  @override
  void dispose() {
    _preview?.dismiss();
    if (widget.controller == null) {
      controller.clear();
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> generate() async {
    if (!_current || _preview != null) return;
    widget.onActivity();
    final original = controller.text;
    final secret = CredentialGenerator.strongPassword();
    final sheet = OwnedModal<bool>();
    setState(() => _preview = sheet);
    try {
      final accepted = await sheet.show(
        context,
        (_, complete) => SecretSheet(
          title: '随机生成：${widget.label}',
          secret: secret,
          complete: complete,
          onActivity: widget.onActivity,
          initiallyVisible: true,
          lifetime: const Duration(minutes: 1),
          acceptLabel: '已另行保存，填入',
          explanation: '请先在独立密码管理器或离线介质保存；不要和档案、恢复卡放在一起。填入后仍需手动完成确认输入。',
        ),
      );
      if (accepted != true || !_current || controller.text != original) return;
      controller.text = secret;
      widget.onActivity();
      widget.onChanged(secret);
    } finally {
      if (mounted) setState(() => _preview = null);
    }
  }

  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    enabled: widget.enabled,
    obscureText: true,
    autocorrect: false,
    enableSuggestions: false,
    enableIMEPersonalizedLearning: false,
    maxLength: widget.maxLength,
    // Display the limit without changing the credential the user entered.
    maxLengthEnforcement: MaxLengthEnforcement.none,
    onChanged: widget.onChanged,
    decoration: InputDecoration(
      labelText: widget.label,
      suffixIcon: IconButton(
        tooltip: '生成随机凭据',
        onPressed: widget.enabled && _preview == null ? generate : null,
        icon: const Icon(Icons.auto_awesome_outlined),
      ),
    ),
  );
}
