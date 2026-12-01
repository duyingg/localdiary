import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:app/core/deniable_store.dart';
import 'package:app/core/independent_vault.dart';
import 'package:app/core/recovery_card.dart';
import 'package:app/core/recovery_policy.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

class RecoveryProbeStore extends DeniableStore {
  RecoveryProbeStore(super.file)
    : super(
        memoryPower: 12,
        spaceSlots: 4,
        recordSlots: 16,
        spaceBytes: 8192,
        recordBytes: 8192,
      );
  final opened = <SpaceSession>[];
  final steps = <String>[];
  Future<void> Function(String)? afterStep;
  int openCount = 0;
  int verifyCount = 0;
  int? failOpen;
  Future<void> step(String name) async {
    steps.add(name);
    await afterStep?.call(name);
  }

  void reset() {
    opened.clear();
    steps.clear();
    openCount = 0;
    verifyCount = 0;
    afterStep = null;
    failOpen = null;
  }

  @override
  Future<SpaceSession?> open(
    String password, {
    void Function()? ensureCurrent,
  }) async {
    final number = ++openCount;
    if (number == failOpen) {
      throw const FileSystemException('injected open failure');
    }
    final session = await super.open(password, ensureCurrent: ensureCurrent);
    if (session != null) opened.add(session);
    try {
      await step('open:$number');
    } catch (_) {
      session?.dispose();
      rethrow;
    }
    return session;
  }

  @override
  Future<Uint8List> sealPackage(
    Map<String, dynamic> payload,
    String password,
    String purpose, {
    void Function()? ensureCurrent,
  }) async {
    final result = await super.sealPackage(
      payload,
      password,
      purpose,
      ensureCurrent: ensureCurrent,
    );
    await step('seal');
    return result;
  }

  @override
  Future<Map<String, dynamic>> openPackage(
    List<int> bytes,
    String password,
    String purpose, {
    void Function()? ensureCurrent,
  }) async {
    final result = await super.openPackage(
      bytes,
      password,
      purpose,
      ensureCurrent: ensureCurrent,
    );
    await step('unseal');
    return result;
  }

  @override
  Future<String> verifiedArchiveId(
    List<SpaceSession> sessions, {
    required void Function() ensureCurrent,
  }) async {
    final result = await super.verifiedArchiveId(
      sessions,
      ensureCurrent: ensureCurrent,
    );
    await step('verify:${++verifyCount}');
    return result;
  }
}

void main() {
  const owner = 'owner-independent-password-123456';
  const source = 'source-independent-password-654321';
  const changed = 'changed-independent-password-987654';
  final proof = RecoveryProof(
    sourcePassword: source,
    firstAnswer: 'independent-answer-number-one-123456',
    secondAnswer: 'independent-answer-number-two-654321',
  );
  final setup = RecoverySetup(
    ownPassword: owner,
    questions: RecoveryQuestions('问题一', '问题二'),
    proof: proof,
  );
  final invalid = throwsA(isA<VaultException>());
  final failed = throwsA(
    isA<VaultException>().having(
      (e) => e.message,
      'message',
      VaultException.recoveryFailure,
    ),
  );
  late Directory dir;
  late RecoveryProbeStore store;
  late IndependentVault vault;
  late RecoveryCard card;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('recovery_flow_');
    store = RecoveryProbeStore(File('${dir.path}/diary.spaces'));

    await store.initialize(
      creationPassword: 'synthetic-creation-credential-v5',
      initialPassword: owner,
    );
    await store.createSpace(
      'synthetic-creation-credential-v5',
      source,
      'source',
    );
    vault = IndependentVault(store, recoveryPolicy: RecoveryPolicy.available);
    await vault.unlock(owner);
    card = await vault.createRecoveryCard(setup);
    await vault.activateRecoveryCard(card, proof);
    store.reset();
  });
  tearDown(() async {
    vault.lock();
    for (final session in store.opened) {
      session.dispose();
    }
    await dir.delete(recursive: true);
  });
  void expectReleased() {
    for (final session in store.opened) {
      expect(() => store.preferences(session), invalid);
    }
  }

  Future<void> changeSource() async {
    final other = RecoveryProbeStore(store.file);
    final session = (await other.open(source))!;
    try {
      await other.changePassword(session, changed);
    } finally {
      session.dispose();
    }
  }

  test('recovery resets the password, revokes its grant and disposes temporary sessions', () async {
    final before = await store.file.readAsBytes();
    await vault.recoverWithCard(
      RecoveryCard.decode(card.encode()),
      proof,
      'recovered-target-password-456',
    );
    expect(store.opened, hasLength(1));
    expectReleased();
    expect(vault.unlocked, isTrue);
    expect(await store.file.readAsBytes(), isNot(before));
    expect(utf8.decode(card.encode()), isNot(contains(owner)));
    expect(utf8.decode(card.encode()), isNot(contains(proof.firstAnswer)));
  });

  for (final stage in ['open:1', 'open:2', 'verify:1', 'seal', 'verify:2']) {
    test(
      'creation cancellation after $stage stops delivery and further work',
      () async {
        final started = Completer<void>();
        final gate = Completer<void>();
        store.afterStep = (current) async {
          if (current == stage) {
            started.complete();
            await gate.future;
          }
        };
        final operation = vault.createRecoveryCard(setup);
        final rejected = expectLater(
          operation,
          throwsA(
            isA<VaultException>().having(
              (e) => e.message,
              'message',
              contains('会话已经关闭'),
            ),
          ),
        );
        await started.future;
        final count = store.steps.length;
        vault.lock();
        gate.complete();
        await rejected;
        expect(store.steps, hasLength(count));
        expectReleased();
      },
    );
  }
  for (final stage in ['unseal', 'open:1']) {
    test(
      'recovery cancellation after $stage stops before committing a reset',
      () async {
        final started = Completer<void>();
        final gate = Completer<void>();
        store.afterStep = (current) async {
          if (current == stage) {
            started.complete();
            await gate.future;
          }
        };
        final operation = vault.recoverWithCard(
          card,
          proof,
          'recovered-target-password-456',
        );
        final rejected = expectLater(
          operation,
          throwsA(
            isA<VaultException>().having(
              (e) => e.message,
              'message',
              contains('会话已经关闭'),
            ),
          ),
        );
        await started.future;
        final count = store.steps.length;
        vault.lock();
        gate.complete();
        await rejected;
        expect(store.steps, hasLength(count));
        expectReleased();
      },
    );
  }

  test(
    'changed visible questions are rejected before opening either space',
    () async {
      final changedCard = RecoveryCard.encrypted(
        RecoveryQuestions('替换的问题', '问题二'),
        card.ciphertext(),
      );
      await expectLater(
        vault.recoverWithCard(
          changedCard,
          proof,
          'recovered-target-password-456',
        ),
        failed,
      );
      expect(store.openCount, 0);
      expect(vault.unlocked, isTrue);
    },
  );

  test(
    'authenticated malformed payloads are rejected before opening spaces',
    () async {
      final original = await store.openPackage(
        card.ciphertext(),
        proof.secret,
        RecoveryCard.purpose,
      );
      for (final bad in [
        {...original}..remove('questions'),
        {...original, 'extra': true},
        {...original, 'key': 123},
        {...original, 'target': original['source']},
        {...original, 'source': 'bad'},
      ]) {
        final box = await store.sealPackage(
          bad,
          proof.secret,
          RecoveryCard.purpose,
        );
        store.reset();
        await expectLater(
          vault.recoverWithCard(
            RecoveryCard.encrypted(setup.questions, box),
            proof,
            'recovered-target-password-456',
          ),
          failed,
        );
        expect(store.openCount, 0);
      }
    },
  );

  test(
    'wrong archive identity never resets and cleans the helper session',
    () async {
      final payload = await store.openPackage(
        card.ciphertext(),
        proof.secret,
        RecoveryCard.purpose,
      );
      payload['archive'] = base64UrlEncode(List.filled(16, 0));
      final box = await store.sealPackage(
        payload,
        proof.secret,
        RecoveryCard.purpose,
      );
      store.reset();
      await expectLater(
        vault.recoverWithCard(
          RecoveryCard.encrypted(setup.questions, box),
          proof,
          'recovered-target-password-456',
        ),
        failed,
      );
      expect(store.opened, hasLength(1));
      expectReleased();
    },
  );

  test('source open failure cannot reset the target', () async {
    store.failOpen = 1;
    await expectLater(
      vault.recoverWithCard(card, proof, 'recovered-target-password-456'),
      failed,
    );
    expect(store.opened, isEmpty);
    expectReleased();
    expect(vault.unlocked, isTrue);
  });

  test(
    'source password change during encryption invalidates card delivery',
    () async {
      store.afterStep = (current) async {
        if (current == 'seal') await changeSource();
      };
      await expectLater(vault.createRecoveryCard(setup), invalid);
      expectReleased();
      expect(vault.unlocked, isTrue);
    },
  );

  test(
    'source password change after opening it invalidates recovery',
    () async {
      store.afterStep = (current) async {
        if (current == 'open:1') await changeSource();
      };
      await expectLater(
        vault.recoverWithCard(card, proof, 'recovered-target-password-456'),
        failed,
      );
      expectReleased();
      expect(vault.unlocked, isTrue);
    },
  );

  test('a card cannot use the target itself as its recovery source', () async {
    await expectLater(
      vault.createRecoveryCard(
        RecoverySetup(
          ownPassword: owner,
          questions: setup.questions,
          proof: RecoveryProof(
            sourcePassword: owner,
            firstAnswer: proof.firstAnswer,
            secondAnswer: proof.secondAnswer,
          ),
        ),
      ),
      invalid,
    );
    expectReleased();
  });

  test('archive verification rejects foreign and externally modified session images', () async {
    final other = RecoveryProbeStore(store.file);
    final foreign = (await other.open(owner))!;
    try {
      await expectLater(
        store.verifiedArchiveId([foreign], ensureCurrent: () {}),
        invalid,
      );
      await other.changePassword(foreign, changed);
      await expectLater(
        store.verifiedArchiveId([vault.session!], ensureCurrent: () {}),
        invalid,
      );
    } finally {
      foreign.dispose();
    }
  });
}
