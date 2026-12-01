import 'dart:async';
import 'dart:typed_data';

import 'package:app/core/archive_crypto.dart';
import 'package:app/core/credential_input.dart';
import 'package:app/core/key_derivation.dart';
import 'package:app/core/recovery_card.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final invalid = throwsA(isA<VaultException>());
  final salt = Uint8List.fromList(List.generate(16, (i) => i));
  final malformed = <String>[
    String.fromCharCode(0xd800),
    String.fromCharCode(0xdbff),
    String.fromCharCode(0xdc00),
    String.fromCharCode(0xdfff),
    String.fromCharCodes([0xd800, 0x61]),
    String.fromCharCodes([0xdc00, 0xd800]),
  ];
  for (var i = 0; i < malformed.length; i++) {
    test(
      'malformed UTF16 pattern $i is rejected at every credential boundary',
      () {
        final value = 'long-enough-password-${malformed[i]}';
        expect(() => CredentialInput.password(value), invalid);
        expect(() => CredentialInput.material(value), invalid);
        expect(() => RecoveryQuestions(value, 'other question'), invalid);
        for (var field = 0; field < 3; field++) {
          expect(
            () => RecoveryProof(
              sourcePassword: field == 0 ? value : 'source-password',
              firstAnswer: field == 1 ? value : 'first answer',
              secondAnswer: field == 2 ? value : 'second answer',
            ),
            invalid,
          );
        }
      },
    );
  }

  test(
    'normalization preserves valid Unicode, whitespace, case and public input',
    () {
      expect(CredentialInput.password(''), '');
      expect(() => CredentialInput.password('', allowEmpty: false), invalid);
      expect(
        CredentialInput.password(' cafe\u0301密码😀\ufffd '),
        ' café密码😀\ufffd ',
      );
      expect(
        CredentialInput.password('Case'),
        isNot(CredentialInput.password('case')),
      );
      expect(
        CredentialInput.password(' a '),
        isNot(CredentialInput.password('a')),
      );
      expect(CredentialInput.password('😀' * 12, creating: true), '😀' * 12);
      expect(
        () => CredentialInput.password('😀' * 11, creating: true),
        invalid,
      );
    },
  );

  test(
    'raw and normalized lengths are independently bounded without truncation',
    () {
      expect(CredentialInput.password('x' * 1024), 'x' * 1024);
      expect(CredentialInput.password('😀' * 512), '😀' * 512);
      expect(() => CredentialInput.password('😀' * 513), invalid);
      expect(() => CredentialInput.password('x' * 1025), invalid);
      // This would shrink under NFC; reject the raw input before that work.
      expect(() => CredentialInput.password('e\u0301' * 513), invalid);
      // U+0344 expands to two combining marks even under NFC.
      expect(() => CredentialInput.password('\u0344' * 513), invalid);
      expect(() => CredentialInput.question('\u0344' * 129), invalid);
      expect(() => CredentialInput.answer('x' * 1025), invalid);
    },
  );

  test(
    'invalid input is rejected immediately while a valid KDF is in flight',
    () async {
      final gate = Completer<Uint8List>();
      var calls = 0;
      final queue = KeyDerivationQueue(
        worker: (_) {
          calls++;
          return gate.future;
        },
      );
      final first = queue.derive('first', salt, memoryPower: 12);
      try {
        await expectLater(
          queue.derive(malformed.first, salt, memoryPower: 12),
          invalid,
        );
        await expectLater(
          queue.derive(
            'x' * (CredentialInput.maxMaterialLength + 1),
            salt,
            memoryPower: 12,
          ),
          invalid,
        );
        expect(calls, 1);
      } finally {
        gate.complete(Uint8List(32));
        await first;
      }
    },
  );

  test(
    'direct worker entry also rejects malformed material and KDF parameters',
    () async {
      await expectLater(
        deriveKeyInBackground((
          password: malformed.first,
          salt: salt,
          memoryPower: 12,
        )),
        invalid,
      );
      await expectLater(
        deriveKeyInBackground((
          password: 'x' * (CredentialInput.maxMaterialLength + 1),
          salt: salt,
          memoryPower: 12,
        )),
        invalid,
      );
      for (final power in [11, 21]) {
        await expectLater(
          deriveKeyInBackground((
            password: 'valid',
            salt: salt,
            memoryPower: power,
          )),
          throwsArgumentError,
        );
      }
      await expectLater(
        deriveKeyInBackground((
          password: 'valid',
          salt: Uint8List(15),
          memoryPower: 12,
        )),
        throwsArgumentError,
      );
      await expectLater(
        KeyDerivationQueue().derive(
          'valid',
          List.filled(16, 256),
          memoryPower: 12,
        ),
        throwsArgumentError,
      );
      expect(salt, List.generate(16, (i) => i));
    },
  );

  test(
    'maximum escaped recovery proof round trips through real KDF and AEAD',
    () async {
      final proof = RecoveryProof(
        sourcePassword: '\u0000' * 1024,
        firstAnswer: '\u0001' * 1024,
        secondAnswer: '\u0002' * 1024,
      );
      final crypto = ArchiveCrypto(memoryPower: 12);
      expect(proof.secret.length, CredentialInput.maxMaterialLength);
      // A composite proof may exceed the human password bound without opening
      // that larger bound to archive/backup/visible-package passwords.
      await expectLater(crypto.derive(proof.secret, salt), invalid);
      final box = await crypto.sealPackage(
        {'check': 'recovery'},
        proof.secret,
        RecoveryCard.purpose,
      );
      expect(
        await crypto.openPackage(box, proof.secret, RecoveryCard.purpose),
        {'check': 'recovery'},
      );
      await expectLater(
        crypto.sealPackage({}, '${proof.secret}x', RecoveryCard.purpose),
        invalid,
      );
      await expectLater(
        crypto.openPackage(box, '${proof.secret}x', RecoveryCard.purpose),
        invalid,
      );
    },
  );
}
