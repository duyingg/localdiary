import 'dart:convert';

import 'package:app/core/recovery_card.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final invalid = throwsA(isA<VaultException>());
  final questions = RecoveryQuestions('问题一', '问题二');
  RecoveryProof proof({String? source, String? first, String? second}) =>
      RecoveryProof(
        sourcePassword: source ?? 'recovery-source-password-123456',
        firstAnswer: first ?? 'a-separate-long-answer-one',
        secondAnswer: second ?? 'another-independent-answer-two',
      );
  Map<String, dynamic> cardJson() => jsonDecode(
    utf8.decode(RecoveryCard.encrypted(questions, List.filled(44, 0)).encode()),
  ) as Map<String, dynamic>;

  test(
    'visible card rejects old format, extra or missing fields before crypto',
    () {
      final raw = cardJson();
      for (final key in raw.keys) {
        expect(() => RecoveryCard.fromJson({...raw}..remove(key)), invalid);
      }
      for (final bad in [
        {...raw, 'format': 'diary-recovery-card-v3'},
        {...raw, 'extra': true},
        {...raw, 'questions': []},
        {
          ...raw,
          'questions': ['a'],
        },
        {
          ...raw,
          'questions': ['a', 'b', 'c'],
        },
        {
          ...raw,
          'questions': ['a', 3],
        },
        {
          ...raw,
          'questions': ['same', 'same'],
        },
        {
          ...raw,
          'questions': ['x' * 257, 'b'],
        },
        {
          ...raw,
          'questions': [' a', 'b'],
        },
        {
          ...raw,
          'questions': ['e\u0301', 'b'],
        },
      ]) {
        expect(() => RecoveryCard.fromJson(bad), invalid);
      }
    },
  );

  test(
    'card rejects noncanonical ciphertext, truncated data and oversized files',
    () {
      final raw = cardJson();
      for (final box in [
        '',
        'A' * 59,
        '${'A' * 58}B=',
        '${'A' * 59}%',
        'A' * (((RecoveryCard.maxBoxBytes + 2) ~/ 3) * 4 + 4),
        base64UrlEncode(List.filled(43, 0)),
      ]) {
        expect(() => RecoveryCard.fromJson({...raw, 'box': box}), invalid);
      }
      for (final bytes in [
        <int>[],
        [255],
        utf8.encode('[]'),
        utf8.encode('{'),
        List.filled(RecoveryCard.maxFileBytes + 1, 32),
      ]) {
        expect(() => RecoveryCard.decode(bytes), invalid);
      }
    },
  );

  test(
    'card is immutable when caller mutates input or returned ciphertext',
    () {
      final cipher = List.filled(44, 1);
      final card = RecoveryCard.encrypted(questions, cipher);
      cipher[0] = 2;
      final before = card.encode();
      card.ciphertext().fillRange(0, 44, 0);
      final raw = cardJson();
      final decoded = RecoveryCard.fromJson(raw);
      (raw['questions'] as List)[0] = 'changed';
      expect(decoded.questions.first, '问题一');
      expect(card.encode(), before);
      expect(RecoveryCard.decode(before).encode(), before);
    },
  );

  test(
    'questions normalize user input and reject equivalent or empty prompts',
    () {
      expect(RecoveryQuestions('  e\u0301  ', '问题二').first, 'é');
      for (final values in [
        ('é', 'e\u0301'),
        ('a ', ' a'),
        (' ', 'b'),
        ('a', ''),
      ]) {
        expect(() => RecoveryQuestions(values.$1, values.$2), invalid);
      }
    },
  );

  test('creation requires bounded independent answers compared after normalization', () {
    const owner = 'own-password-12345678';
    RecoverySetup create(RecoveryProof value) =>
        RecoverySetup(ownPassword: owner, questions: questions, proof: value);
    create(proof());
    for (final value in [
      proof(first: 'short'),
      proof(first: ' ' * 15),
      proof(first: owner),
      proof(first: proof().sourcePassword),
      proof(first: 'é' * 15, second: 'e\u0301' * 15),
    ]) {
      expect(() => create(value), invalid);
    }
    expect(() => proof(first: 'x' * 1025), invalid);
    expect(() => proof(source: ''), invalid);
    expect(
      () => RecoverySetup(
        ownPassword: 'x' * 1025,
        questions: questions,
        proof: proof(),
      ),
      invalid,
    );
    expect(() => create(proof(source: 'short')), invalid);
    expect(proof(first: 'e\u0301' * 15).firstAnswer, 'é' * 15);
  });

  test('authenticated payload requires exact fields, independent codes and matching key sizes', () {
    final raw = RecoveryPayload(
      key: List.filled(32, 9),
      slot: 1,
      activationStamp: base64UrlEncode(List.filled(32, 4)),
      target: base64UrlEncode(List.filled(32, 1)),
      source: base64UrlEncode(List.filled(32, 2)),
      archive: base64UrlEncode(List.filled(16, 3)),
      questions: questions,
    ).toJson();
    expect(RecoveryPayload.fromJson(raw).toJson(), raw);
    for (final key in raw.keys) {
      expect(() => RecoveryPayload.fromJson({...raw}..remove(key)), invalid);
    }
    for (final bad in [
      {...raw, 'extra': true},
      {...raw, 'key': 3},
      {...raw, 'key': 'x' * 1025},
      {...raw, 'target': raw['source']},
      {...raw, 'target': base64UrlEncode(List.filled(31, 1))},
      {...raw, 'source': 'bad'},
      {...raw, 'archive': base64UrlEncode(List.filled(15, 3))},
    ]) {
      expect(() => RecoveryPayload.fromJson(bad), invalid);
    }
  });
}
