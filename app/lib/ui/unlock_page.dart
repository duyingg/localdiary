import 'package:flutter/material.dart';

import '../core/credential_input.dart';
import '../core/vault_exception.dart';

class UnlockPage extends StatefulWidget {
  const UnlockPage({super.key, this.onActivity, this.allowRecovery = true});
  final VoidCallback? onActivity;
  final bool allowRecovery;

  @override
  State<UnlockPage> createState() => _UnlockPageState();
}

class _UnlockPageState extends State<UnlockPage> {
  final controller = TextEditingController();
  bool visible = false;
  bool _finished = false;
  String? _error;

  @override
  void dispose() {
    controller.clear();
    controller.dispose();
    super.dispose();
  }

  void _submit() {
    if (!mounted || _finished || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    if (controller.text.isNotEmpty) {
      try {
        CredentialInput.password(controller.text, allowEmpty: false);
        _finish((controller.text, false));
      } on VaultException catch (error) {
        setState(() => _error = '$error');
      }
    }
  }

  void _finish((String?, bool)? result) {
    if (!mounted || _finished || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    _finished = true;
    controller.clear();
    Navigator.pop(context, result);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(leading: BackButton(onPressed: () => _finish(null))),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: ListView(
            padding: const EdgeInsets.all(28),
            shrinkWrap: true,
            children: [
              const SizedBox(height: 56),
              Text('输入密码', style: Theme.of(context).textTheme.headlineMedium),
              const SizedBox(height: 10),
              const Text('输入密码，打开你的记录。'),
              const SizedBox(height: 50),
              Text('密码', style: Theme.of(context).textTheme.titleMedium),
              const SizedBox(height: 8),
              TextField(
                controller: controller,
                autofocus: true,
                obscureText: !visible,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                onChanged: (_) {
                  if (!mounted || _finished) return;
                  widget.onActivity?.call();
                  setState(() => _error = null);
                },
                onSubmitted: (_) => _submit(),
                decoration: InputDecoration(
                  hintText: '请输入空间密码',
                  errorText: _error,
                  suffixIcon: IconButton(
                    tooltip: visible ? '隐藏密码' : '显示密码',
                    onPressed: () {
                      if (!mounted || _finished) return;
                      widget.onActivity?.call();
                      setState(() => visible = !visible);
                    },
                    icon: Icon(
                      visible
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 30),
              FilledButton(
                onPressed: controller.text.isEmpty ? null : _submit,
                child: const Text('进入'),
              ),
              const SizedBox(height: 10),
              if (widget.allowRecovery)
                TextButton(
                  onPressed: () => _finish((null, true)),
                  child: const Text('忘记密码？'),
                ),
              const SizedBox(height: 100),
              Text(
                '所有内容仅保存在本机',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
