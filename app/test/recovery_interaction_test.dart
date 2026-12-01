import 'dart:async';
import 'dart:typed_data';

import 'package:app/core/recovery_card.dart';
import 'package:app/core/vault_exception.dart';
import 'package:app/ui/recovery_workflow.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/transfer_fixture.dart';

final questions = RecoveryQuestions('第一题', '第二题');
final card = RecoveryCard.encrypted(questions, Uint8List(44));
final proof = RecoveryProof(
  sourcePassword: 'source-password-123',
  firstAnswer: 'first-answer-123456',
  secondAnswer: 'second-answer-654321',
);
final setup = RecoverySetup(
  ownPassword: 'owner-password-123',
  questions: questions,
  proof: proof,
);
PlatformFile selection() => StreamSelection(() => Stream.value(card.encode()));

Future<void> recover(
  RecoveryWorkflow workflow, {
  bool Function()? current,
  Future<PlatformFile?> Function()? select,
  Future<String?> Function()? source,
  Future<RecoveryAnswers?> Function(RecoveryQuestions)? answers,
  Future<String?> Function()? newPassword,
  Future<void> Function(RecoveryCard, RecoveryProof, String)? reset,
}) => workflow.recover(
  isCurrent: current ?? () => true,
  select: select ?? () async => selection(),
  sourcePassword: source ?? () async => proof.sourcePassword,
  answers:
      answers ??
      (_) async => (first: proof.firstAnswer, second: proof.secondAnswer),
  newPassword: newPassword ?? () async => 'new-target-password-123',
  reset: reset ?? (_, _, _) async {},
);

void main() {
  late RecoveryWorkflow workflow;
  setUp(() => workflow = RecoveryWorkflow());
  tearDown(() => workflow.dispose());

  test(
    'recovery collects a new password and acknowledges a single reset',
    () async {
      final entered = Completer<void>(), committed = Completer<void>();
      var writes = 0;
      final pending = recover(
        workflow,
        reset: (value, input, password) async {
          expect(value.encode(), card.encode());
          expect(input.secret, proof.secret);
          expect(password, 'new-target-password-123');
          writes++;
          entered.complete();
          await committed.future;
        },
      );
      await entered.future;
      await recover(
        workflow,
        reset: (_, _, _) async {
          writes++;
        },
      );
      expect(writes, 1);
      workflow.invalidate();
      committed.complete();
      await pending;
      expect(workflow.busy, isFalse);
    },
  );

  for (final stage in ['select', 'source', 'answers', 'password']) {
    test('invalidation detaches pending $stage before reset', () async {
      final entered = Completer<void>(), pending = Completer<Never>();
      Future<Never> hold() {
        entered.complete();
        return pending.future;
      }

      var writes = 0;
      final old = recover(
        workflow,
        select: stage == 'select' ? hold : null,
        source: stage == 'source' ? hold : null,
        answers: stage == 'answers' ? (_) => hold() : null,
        newPassword: stage == 'password' ? hold : null,
        reset: (_, _, _) async {
          writes++;
        },
      );
      await entered.future;
      workflow.invalidate();
      await old.timeout(const Duration(seconds: 2));
      pending.completeError(StateError('late input'));
      await Future<void>.delayed(Duration.zero);
      expect(writes, 0);
    });
  }

  test('invalid card never asks for credentials', () async {
    var asks = 0;
    await expectLater(
      recover(
        workflow,
        select: () async =>
            StreamSelection(() => Stream.value(Uint8List.fromList([1, 2, 3]))),
        source: () async {
          asks++;
          return 'source';
        },
      ),
      throwsA(isA<VaultException>()),
    );
    expect(asks, 0);
  });

  test('changed owner during password prompt prevents a reset', () async {
    var current = true, writes = 0;
    await recover(
      workflow,
      current: () => current,
      newPassword: () async {
        current = false;
        return 'new-target-password-123';
      },
      reset: (_, _, _) async {
        writes++;
      },
    );
    expect(writes, 0);
  });

  test('cancelled password never resets', () async {
    var writes = 0;
    await recover(
      workflow,
      newPassword: () async => null,
      reset: (_, _, _) async {
        writes++;
      },
    );
    expect(writes, 0);
  });

  test('cancelled save never activates a card', () async {
    var activations = 0;
    expect(
      await workflow.configure(
        isCurrent: () => true,
        setup: () async => setup,
        create: (_) async => card,
        save: (_, _) async => null,
        activate: (_, _) async {
          activations++;
        },
      ),
      isNull,
    );
    expect(activations, 0);
  });

  test('owner cancellation after saving prevents activation', () async {
    var activations = 0;
    expect(
      await workflow.configure(
        isCurrent: () => true,
        setup: () async => setup,
        create: (_) async => card,
        save: (_, _) async {
          workflow.invalidate();
          return 'saved';
        },
        activate: (_, _) async {
          activations++;
        },
      ),
      isNull,
    );
    expect(activations, 0);
  });

  test(
    'activation acknowledgement survives subsequent owner cancellation',
    () async {
      expect(
        await workflow.configure(
          isCurrent: () => true,
          setup: () async => setup,
          create: (_) async => card,
          save: (_, _) async => 'saved',
          activate: (_, _) async {
            workflow.invalidate();
          },
        ),
        'saved',
      );
    },
  );
}
