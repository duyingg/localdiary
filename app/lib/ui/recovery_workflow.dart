import 'dart:io';

import 'package:file_picker/file_picker.dart';

import '../core/recovery_card.dart';
import 'file_inputs.dart';
import 'interaction_scope.dart';

typedef RecoveryAnswers = ({String first, String second});
typedef RecoveryCardSaver = Future<String?> Function(
  RecoveryCard card,
  Directory archiveDirectory,
  InteractionLease interaction,
);

/// Recovery card interaction only. Cryptographic verification and temporary
/// sessions remain owned by RecoveryCards and the original vault lease.
class RecoveryWorkflow {
  final _interactions = InteractionScope();
  bool get busy => _interactions.busy;
  void invalidate() => _interactions.invalidate();
  void dispose() => _interactions.dispose();

  Future<String?> configure({
    required bool Function() isCurrent,
    required Future<RecoverySetup?> Function() setup,
    required Future<RecoveryCard> Function(RecoverySetup) create,
    required Future<String?> Function(RecoveryCard, InteractionLease) save,
    required Future<void> Function(RecoveryCard, RecoveryProof) activate,
  }) => _interactions.run(
    isCurrent: isCurrent,
    action: (lease) async {
      final input = await lease.wait(setup);
      if (input == null) return null;
      final card = await lease.wait(() => create(input));
      final saved = await save(card, lease);
      if (saved == null) return null;
      lease.ensureCurrent();
      // Only activation changes the archive. Preserve its commit acknowledgement.
      await activate(card, input.proof);
      return saved;
    },
  );

  Future<void> recover({
    required bool Function() isCurrent,
    required Future<PlatformFile?> Function() select,
    required Future<String?> Function() sourcePassword,
    required Future<RecoveryAnswers?> Function(RecoveryQuestions) answers,
    required Future<String?> Function() newPassword,
    required Future<void> Function(RecoveryCard, RecoveryProof, String) reset,
  }) async {
    await _interactions.run<void>(
      isCurrent: isCurrent,
      action: (lease) async {
        final selected = await lease.wait(select);
        if (selected == null) return;
        final bytes = await readPrivateFile(
          selected,
          maxBytes: RecoveryCard.maxFileBytes,
          ensureCurrent: lease.ensureCurrent,
          cancelled: lease.cancelled,
        );
        lease.ensureCurrent();
        final card = RecoveryCard.decode(bytes);
        final source = await lease.wait(sourcePassword);
        if (source == null) return;
        final response = await lease.wait(() => answers(card.questions));
        if (response == null) return;
        final proof = RecoveryProof(
          sourcePassword: source,
          firstAnswer: response.first,
          secondAnswer: response.second,
        );
        final password = await lease.wait(newPassword);
        if (password == null) return;
        lease.ensureCurrent();
        await reset(card, proof, password);
      },
    );
  }
}
