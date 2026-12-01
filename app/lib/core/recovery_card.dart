import 'dart:convert';
import 'dart:typed_data';

import 'credential_input.dart';
import 'encoded_data.dart';
import 'vault_exception.dart';

/// Visible prompts. Both the clear card and authenticated payload carry the
/// same pair, so altered prompts cannot be accepted after proof verification.
class RecoveryQuestions {
  RecoveryQuestions(String first, String second)
    : first = CredentialInput.question(first).trim(),
      second = CredentialInput.question(second).trim() {
    if (this.first.isEmpty ||
        this.second.isEmpty ||
        this.first == this.second) {
      throw VaultException('请设置两个不同的非空问题');
    }
  }
  static const maxLength = CredentialInput.maxQuestionLength;
  final String first;
  final String second;

  factory RecoveryQuestions.fromJson(Object? value) {
    final list = dataList(value, max: 2);
    if (list.length != 2) throw VaultException('找回问题数量无效');
    final result = RecoveryQuestions(
      dataString(list[0], min: 1, max: maxLength),
      dataString(list[1], min: 1, max: maxLength),
    );
    if (result.first != list[0] || result.second != list[1]) {
      throw VaultException('找回问题编码无效');
    }
    return result;
  }
  bool matches(RecoveryQuestions other) =>
      first == other.first && second == other.second;
  List<String> toJson() => [first, second];
}

/// Bounded proof inputs. Strings cannot be erased in Dart; their lifetime is
/// limited to the calling flow, while KDF and plaintext buffers are owned by
/// ArchiveCrypto and cleared there.
class RecoveryProof {
  RecoveryProof({
    required String sourcePassword,
    required String firstAnswer,
    required String secondAnswer,
  }) : sourcePassword = CredentialInput.password(
         sourcePassword,
         allowEmpty: false,
       ),
       firstAnswer = CredentialInput.answer(firstAnswer),
       secondAnswer = CredentialInput.answer(secondAnswer);
  static const maxLength = CredentialInput.maxPasswordLength;
  final String sourcePassword;
  final String firstAnswer;
  final String secondAnswer;
  String get secret => jsonEncode([sourcePassword, firstAnswer, secondAnswer]);
}

class RecoverySetup {
  RecoverySetup({
    required String ownPassword,
    required this.questions,
    required this.proof,
  }) : ownPassword = CredentialInput.password(ownPassword, creating: true) {
    if (this.ownPassword.runes.length < 12 ||
        proof.sourcePassword.runes.length < 12) {
      throw VaultException('两个独立空间的密码至少需要 12 个字符');
    }
    final answers = [proof.firstAnswer, proof.secondAnswer];
    if (answers.any(
          (value) =>
              value.runes.length < 15 ||
              value.trim().isEmpty ||
              value == this.ownPassword ||
              value == proof.sourcePassword,
        ) ||
        answers[0] == answers[1]) {
      throw VaultException('请设置至少 15 字符的不同答案，答案不能与任一密码相同');
    }
  }
  final String ownPassword;
  final RecoveryQuestions questions;
  final RecoveryProof proof;
}

/// Immutable, encrypted offline artifact. All decoding is bounded before KDF.
class RecoveryCard {
  RecoveryCard._(this.questions, this._box);
  static const format = 'diary-recovery-card-v5';
  static const purpose = 'diary-recovery-v5';
  static const maxBoxBytes = 16 * 1024;
  static const maxFileBytes = 32 * 1024;
  final RecoveryQuestions questions;
  final String _box;

  factory RecoveryCard.encrypted(RecoveryQuestions questions, List<int> bytes) {
    if (bytes.length < 44 || bytes.length > maxBoxBytes) {
      throw VaultException('恢复卡大小无效');
    }
    return RecoveryCard._(questions, encodeBytes(bytes));
  }
  factory RecoveryCard.fromJson(Object? value) {
    try {
      final json = dataMap(value);
      dataKeys(json, {'format', 'questions', 'box'});
      if (json['format'] != format) throw const FormatException();
      final questions = RecoveryQuestions.fromJson(json['questions']);
      final box = dataString(
        json['box'],
        min: 60,
        max: ((maxBoxBytes + 2) ~/ 3) * 4,
      );
      final bytes = base64Url.decode(box);
      if (bytes.length < 44 ||
          bytes.length > maxBoxBytes ||
          encodeBytes(bytes) != box) {
        throw const FormatException();
      }
      return RecoveryCard._(questions, box);
    } catch (_) {
      throw VaultException(VaultException.recoveryFailure);
    }
  }
  factory RecoveryCard.decode(List<int> bytes) {
    try {
      if (bytes.isEmpty || bytes.length > maxFileBytes) {
        throw const FormatException();
      }
      return RecoveryCard.fromJson(jsonDecode(utf8.decode(bytes)));
    } catch (_) {
      throw VaultException(VaultException.recoveryFailure);
    }
  }
  Uint8List ciphertext() => base64Url.decode(_box);
  Uint8List encode() => Uint8List.fromList(
    utf8.encode(
      jsonEncode({
        'format': format,
        'questions': questions.toJson(),
        'box': _box,
      }),
    ),
  );
}

/// A revocable capability, never a login password or login-derived key.
class RecoveryPayload {
  RecoveryPayload({
    required List<int> key,
    required this.slot,
    required this.target,
    required this.source,
    required this.archive,
    required this.activationStamp,
    required this.questions,
  }) : key = SecretBytes(key) {
    try {
      if (key.length != 32 || key.any((v) => v < 0 || v > 255) || slot < 1) {
        throw VaultException('恢复凭据格式无效');
      }
      decodeFixed(target, 32);
      decodeFixed(source, 32);
      decodeFixed(archive, 16);
      decodeFixed(activationStamp, 32);
      if (target == source) throw VaultException('恢复空间必须彼此独立');
    } catch (_) {
      this.key.dispose();
      rethrow;
    }
  }
  final SecretBytes key;
  final int slot;
  final String target, source, archive, activationStamp;
  final RecoveryQuestions questions;
  factory RecoveryPayload.fromJson(Object? value) {
    final json = dataMap(value);
    dataKeys(json, {
      'key',
      'slot',
      'target',
      'source',
      'archive',
      'questions',
      'activationStamp',
    });
    final key = decodeFixed(json['key'], 32);
    try {
      return RecoveryPayload(
        key: key,
        slot: dataInt(json['slot'], min: 1),
        target: dataString(json['target']),
        source: dataString(json['source']),
        archive: dataString(json['archive']),
        activationStamp: dataString(json['activationStamp']),
        questions: RecoveryQuestions.fromJson(json['questions']),
      );
    } finally {
      key.fillRange(0, key.length, 0);
    }
  }
  Map<String, dynamic> toJson() => {
    'key': key.encode(),
    'slot': slot,
    'target': target,
    'source': source,
    'archive': archive,
    'activationStamp': activationStamp,
    'questions': questions.toJson(),
  };
  void dispose() => key.dispose();
}
