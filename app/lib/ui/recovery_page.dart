import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/credential_input.dart';
import '../core/recovery_card.dart';
import '../core/vault_exception.dart';

class RecoveryPage extends StatefulWidget {
  const RecoveryPage({super.key, required this.questions, this.onActivity});
  final VoidCallback? onActivity;
  final RecoveryQuestions questions;

  @override
  State<RecoveryPage> createState() => _RecoveryPageState();
}

class _RecoveryPageState extends State<RecoveryPage> {
  final first = TextEditingController();
  final second = TextEditingController();
  bool _finished = false;
  String? _error;

  void _submit() {
    if (!mounted || _finished || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    try {
      CredentialInput.answer(first.text);
      CredentialInput.answer(second.text);
      _finish((first.text, second.text));
    } on VaultException catch (error) {
      setState(() => _error = '$error');
    }
  }

  void _finish((String, String)? answers) {
    if (!mounted || _finished || ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    _finished = true;
    first.clear();
    second.clear();
    Navigator.pop(context, answers);
  }

  void _changed(String _) {
    if (!mounted || _finished) return;
    widget.onActivity?.call();
    setState(() => _error = null);
  }

  @override
  void dispose() {
    first.clear();
    second.clear();
    first.dispose();
    second.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(leading: BackButton(onPressed: () => _finish(null))),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: ListView(
            padding: const EdgeInsets.all(28),
            shrinkWrap: true,
            children: [
              const SizedBox(height: 32),
              Text('验证恢复凭据', style: Theme.of(context).textTheme.headlineMedium),
              const SizedBox(height: 10),
              const Text('请回答预设的两个问题。'),
              const SizedBox(height: 36),
              Text('问题 1', style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 8),
              Text(
                widget.questions.first,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              TextField(
                controller: first,
                obscureText: true,
                maxLength: RecoveryProof.maxLength,
                maxLengthEnforcement: MaxLengthEnforcement.none,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                onChanged: _changed,
                decoration: const InputDecoration(labelText: '第一个答案'),
              ),
              const SizedBox(height: 24),
              const Divider(),
              const SizedBox(height: 18),
              Text('问题 2', style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 8),
              Text(
                widget.questions.second,
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              TextField(
                controller: second,
                obscureText: true,
                maxLength: RecoveryProof.maxLength,
                maxLengthEnforcement: MaxLengthEnforcement.none,
                autocorrect: false,
                enableSuggestions: false,
                enableIMEPersonalizedLearning: false,
                onChanged: _changed,
                decoration: const InputDecoration(labelText: '第二个答案'),
              ),
              const SizedBox(height: 30),
              if (_error != null)
                Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              FilledButton(
                onPressed: first.text.isEmpty || second.text.isEmpty
                    ? null
                    : _submit,
                child: const Text('继续'),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
