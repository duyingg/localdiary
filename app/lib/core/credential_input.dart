import 'package:unorm_dart/unorm_dart.dart' as unorm;

import 'vault_exception.dart';

/// Reject before normalization, UTF-8 replacement or KDF work. Limits count
/// UTF-16 code units (String.length), both before and after NFC. Secrets are
/// never trimmed, case-folded or silently truncated.
abstract final class CredentialInput {
  static const maxPasswordLength = 1024;
  static const maxQuestionLength = 256;
  // RecoveryProof encodes three bounded strings as JSON. Each code unit can
  // expand to six ASCII characters, plus six quotes, two commas and brackets.
  static const maxMaterialLength = 3 * maxPasswordLength * 6 + 10;

  static String password(
    String value, {
    bool creating = false,
    bool allowEmpty = true,
  }) {
    final result = _normalize(value, maxPasswordLength);
    if (creating && result.runes.length < 12) {
      throw VaultException('新密码至少需要 12 个字符');
    }
    if (!allowEmpty && result.isEmpty) throw VaultException('请输入非空密码');
    return result;
  }

  static String answer(String value) => _nonempty(value, maxPasswordLength);
  static String question(String value) => _nonempty(value, maxQuestionLength);

  /// For internal composite proofs, not a substitute for the password bound.
  static String material(String value) => _normalize(value, maxMaterialLength);

  static String _nonempty(String value, int max) {
    final result = _normalize(value, max);
    if (result.isEmpty) throw VaultException('凭据或问题不能为空');
    return result;
  }

  static String _normalize(String value, int max) {
    if (value.length > max) throw VaultException('输入过长，请缩短后重试');
    for (var i = 0; i < value.length; i++) {
      final unit = value.codeUnitAt(i);
      if (unit >= 0xd800 && unit <= 0xdbff) {
        if (++i >= value.length) throw VaultException('输入包含无效字符，请重新输入');
        final low = value.codeUnitAt(i);
        if (low < 0xdc00 || low > 0xdfff) {
          throw VaultException('输入包含无效字符，请重新输入');
        }
      } else if (unit >= 0xdc00 && unit <= 0xdfff) {
        throw VaultException('输入包含无效字符，请重新输入');
      }
    }
    final result = unorm.nfc(value);
    if (result.length > max) throw VaultException('输入过长，请缩短后重试');
    return result;
  }
}
