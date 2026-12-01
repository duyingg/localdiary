import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/credential_input.dart';
import '../core/recovery_card.dart';
import '../core/recovery_policy.dart';
import '../core/vault_exception.dart';
import 'widgets/credential_field.dart';
import 'widgets/diary_components.dart';
import 'widgets/owned_modal.dart';
import 'widgets/secret_sheet.dart';

typedef CreationInput = ({
  String creationPassword,
  String name,
  String password,
});
typedef PasswordChangeInput = ({String current, String next});

class AccessInput {
  AccessInput(Iterable<String> recipients, this.includeSelf)
    : recipients = List.unmodifiable(recipients);
  final List<String> recipients;
  final bool includeSelf;
}

enum _Creation { creationPassword, name, password, confirmation }

enum _Password { current, next, confirmation }

enum _Recovery {
  own,
  source,
  question1,
  answer1,
  confirm1,
  question2,
  answer2,
  confirm2,
}

enum _Access { codes, self }

enum _Single { value }

/// Prompts capture the caller's original session predicate. They return typed
/// input, never issue vault commands, and never reuse a later session.
class CredentialPrompts {
  CredentialPrompts({
    required this.context,
    required this.isCurrent,
    required this.onActivity,
  });
  final BuildContext context;
  final bool Function() isCurrent;
  final VoidCallback onActivity;
  bool get _current => context.mounted && isCurrent();
  void _activity() {
    if (_current) onActivity();
  }

  Future<T?> _show<T>(Widget Function(void Function(T?)) builder) async {
    if (!_current) return null;
    final sheet = OwnedModal<T>();
    final result = await sheet.show(
      context,
      (_, complete) => builder((value) => complete(_current ? value : null)),
    );
    return _current ? result : null;
  }

  Future<T?> _form<K extends Enum, T>(
    String title,
    List<_Input<K>> inputs,
    T Function(String Function(K)) parse, {
    String action = '确认',
  }) => _show<T>(
    (complete) => _InputSheet<K, T>(
      title: title,
      inputs: inputs,
      parse: parse,
      complete: complete,
      action: action,
      isCurrent: () => _current,
      onActivity: _activity,
    ),
  );

  Future<String?> ask(
    String title, {
    String label = '密码',
    bool secret = true,
  }) => _form(title, [_Input(_Single.value, label, secret: secret)], (read) {
    final value = read(_Single.value);
    if (secret) CredentialInput.password(value);
    return value;
  }, action: '继续');

  Future<bool> confirm(
    String title,
    String body,
    String action, {
    String cancelLabel = '取消',
  }) async =>
      await _show<bool>(
        (complete) => SheetPanel(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
              onPressed: () => complete(false),
              child: Text(cancelLabel),
            ),
            FilledButton(onPressed: () => complete(true), child: Text(action)),
          ],
        ),
      ) ??
      false;

  Future<void> reveal(String title, String secret) => _show<bool>(
    (complete) => SecretSheet(
      title: title,
      secret: secret,
      complete: complete,
      onActivity: _activity,
    ),
  );

  Future<CreationInput?> createSpace() => _form(
    '新增独立空间',
    const [
      _Input(_Creation.creationPassword, '创建口令', secret: true),
      _Input(_Creation.name, '空间名称'),
      _Input(_Creation.password, '新密码', secret: true, generate: true),
      _Input(_Creation.confirmation, '再次输入新密码', secret: true),
    ],
    (read) {
      _match(read(_Creation.password), read(_Creation.confirmation), '两次密码不一致');
      CredentialInput.password(read(_Creation.password), creating: true);
      return (
        creationPassword: read(_Creation.creationPassword),
        name: read(_Creation.name),
        password: read(_Creation.password),
      );
    },
  );

  Future<PasswordChangeInput?> changePassword() => _form(
    '修改当前空间密码',
    const [
      _Input(_Password.current, '当前密码', secret: true),
      _Input(_Password.next, '新密码', secret: true, generate: true),
      _Input(_Password.confirmation, '再次输入新密码', secret: true),
    ],
    (read) {
      _match(read(_Password.next), read(_Password.confirmation), '两次密码不一致');
      CredentialInput.password(read(_Password.current));
      CredentialInput.password(read(_Password.next), creating: true);
      return (current: read(_Password.current), next: read(_Password.next));
    },
  );

  Future<PasswordChangeInput?> changeCreationPassword() => _form(
    '更换创建口令',
    const [
      _Input(_Password.current, '原创建口令', secret: true),
      _Input(_Password.next, '新创建口令', secret: true, generate: true),
      _Input(_Password.confirmation, '再次输入新创建口令', secret: true),
    ],
    (read) {
      _match(read(_Password.next), read(_Password.confirmation), '两次口令不一致');
      CredentialInput.password(read(_Password.current), creating: true);
      CredentialInput.password(read(_Password.next), creating: true);
      return (current: read(_Password.current), next: read(_Password.next));
    },
  );

  Future<String?> enableSpaces() => _form(
    '启用独立空间',
    const [
      _Input(_Password.next, '创建口令（只用于新增空间）', secret: true, generate: true),
      _Input(_Password.confirmation, '再次输入创建口令', secret: true),
    ],
    (read) {
      _match(read(_Password.next), read(_Password.confirmation), '两次创建口令不一致');
      return CredentialInput.password(read(_Password.next), creating: true);
    },
    action: '保存并启用',
  );

  Future<RecoveryPolicy?> chooseRecoveryPolicy() => _show(
    (complete) => SheetPanel(
      title: const Text('设置密码恢复方式'),
      content: const Text('此选择适用于整个程序，确定后不可更改。允许配置并不会自动开启恢复，每个私人空间仍需单独配置恢复卡。'),
      actions: [
        TextButton(onPressed: () => complete(null), child: const Text('暂不设置')),
        TextButton(
          onPressed: () => complete(RecoveryPolicy.unavailable),
          child: const Text('不提供找回'),
        ),
        FilledButton(
          onPressed: () => complete(RecoveryPolicy.available),
          child: const Text('允许配置恢复卡'),
        ),
      ],
    ),
  );

  Future<String?> recoveryPassword() => _form(
    '重置目标空间密码与密钥',
    const [
      _Input(_Password.next, '新密码', secret: true, generate: true),
      _Input(_Password.confirmation, '再次输入新密码', secret: true),
    ],
    (read) {
      _match(read(_Password.next), read(_Password.confirmation), '两次密码不一致');
      return CredentialInput.password(read(_Password.next), creating: true);
    },
  );

  Future<RecoverySetup?> configureRecovery() => _form(
    '配置恢复授权（替换旧卡会轮换共享码）',
    const [
      _Input(
        _Recovery.own,
        '当前空间密码',
        secret: true,
        maxLength: RecoveryProof.maxLength,
      ),
      _Input(
        _Recovery.source,
        '用于找回的另一个非空空间密码',
        secret: true,
        maxLength: RecoveryProof.maxLength,
      ),
      _Input(
        _Recovery.question1,
        '密保问题 1',
        maxLength: RecoveryQuestions.maxLength,
      ),
      _Input(
        _Recovery.answer1,
        '答案 1（至少 15 字符的独立短语）',
        secret: true,
        generate: true,
        maxLength: RecoveryProof.maxLength,
      ),
      _Input(
        _Recovery.confirm1,
        '再次输入答案 1',
        secret: true,
        maxLength: RecoveryProof.maxLength,
      ),
      _Input(
        _Recovery.question2,
        '密保问题 2',
        maxLength: RecoveryQuestions.maxLength,
      ),
      _Input(
        _Recovery.answer2,
        '答案 2（至少 15 字符的独立短语）',
        secret: true,
        generate: true,
        maxLength: RecoveryProof.maxLength,
      ),
      _Input(
        _Recovery.confirm2,
        '再次输入答案 2',
        secret: true,
        maxLength: RecoveryProof.maxLength,
      ),
    ],
    (read) {
      _match(read(_Recovery.answer1), read(_Recovery.confirm1), '答案确认不一致');
      _match(read(_Recovery.answer2), read(_Recovery.confirm2), '答案确认不一致');
      return RecoverySetup(
        ownPassword: read(_Recovery.own),
        questions: RecoveryQuestions(
          read(_Recovery.question1),
          read(_Recovery.question2),
        ),
        proof: RecoveryProof(
          sourcePassword: read(_Recovery.source),
          firstAnswer: read(_Recovery.answer1),
          secondAnswer: read(_Recovery.answer2),
        ),
      );
    },
  );

  Future<AccessInput?> shareAccess() => _form(
    '逐篇授权',
    const [
      _Input(_Access.codes, '其他空间共享码（多个用空格分隔，留空撤销其他授权）'),
      _Input(_Access.self, '保留本空间访问：是／否'),
    ],
    (read) {
      final self = read(_Access.self).trim();
      if (self != '是' && self != '否') throw VaultException('请填写是或否');
      return AccessInput(
        read(_Access.codes).split(RegExp(r'\s+')).where((v) => v.isNotEmpty),
        self == '是',
      );
    },
  );
}

void _match(String first, String second, String message) {
  if (first != second) throw VaultException(message);
}

class _Input<K extends Enum> {
  const _Input(
    this.key,
    this.label, {
    this.secret = false,
    this.generate = false,
    this.maxLength,
  });
  final K key;
  final String label;
  final bool secret, generate;
  final int? maxLength;
}

class _InputSheet<K extends Enum, T> extends StatefulWidget {
  const _InputSheet({
    required this.title,
    required this.inputs,
    required this.parse,
    required this.complete,
    required this.action,
    required this.isCurrent,
    required this.onActivity,
  });
  final String title, action;
  final List<_Input<K>> inputs;
  final T Function(String Function(K)) parse;
  final void Function(T?) complete;
  final bool Function() isCurrent;
  final VoidCallback onActivity;
  @override
  State<_InputSheet<K, T>> createState() => _InputSheetState<K, T>();
}

class _InputSheetState<K extends Enum, T> extends State<_InputSheet<K, T>> {
  late final _controllers = {
    for (final input in widget.inputs) input.key: TextEditingController(),
  };
  String? _error;
  bool _finished = false;
  bool get _current =>
      mounted &&
      !_finished &&
      widget.isCurrent() &&
      (ModalRoute.of(context)?.isActive ?? false);

  void _submit() {
    if (!_current) return;
    try {
      final value = widget.parse((key) => _controllers[key]!.text);
      _finish(value);
    } on VaultException catch (error) {
      setState(() => _error = '$error');
    }
  }

  void _finish(T? result) {
    if (!mounted || _finished) return;
    _finished = true;
    for (final controller in _controllers.values) {
      controller.clear();
    }
    widget.complete(result);
  }

  void _changed(String _) {
    if (!_current) return;
    widget.onActivity();
    if (_error != null) setState(() => _error = null);
  }

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.clear();
      controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SheetPanel(
    title: Text(widget.title),
    content: SizedBox(
      width: 480,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final input in widget.inputs)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: input.generate
                  ? CredentialField(
                      key: ValueKey(input.key),
                      controller: _controllers[input.key],
                      label: input.label,
                      maxLength: input.maxLength,
                      isCurrent: () => _current,
                      onActivity: widget.onActivity,
                      onChanged: _changed,
                    )
                  : TextField(
                      key: ValueKey(input.key),
                      controller: _controllers[input.key],
                      obscureText: input.secret,
                      autofocus: widget.inputs.length == 1,
                      autocorrect: false,
                      enableSuggestions: false,
                      enableIMEPersonalizedLearning: false,
                      maxLength: input.maxLength,
                      onChanged: _changed,
                      maxLengthEnforcement: MaxLengthEnforcement.none,
                      onSubmitted: input == widget.inputs.last
                          ? (_) => _submit()
                          : null,
                      decoration: InputDecoration(labelText: input.label),
                    ),
            ),
          if (_error != null)
            Text(
              _error!,
              key: const ValueKey('credential-error'),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(onPressed: () => _finish(null), child: const Text('取消')),
      FilledButton(onPressed: _submit, child: Text(widget.action)),
    ],
  );
}
