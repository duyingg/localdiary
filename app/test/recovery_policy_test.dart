import 'dart:io';

import 'package:app/core/recovery_policy.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('concurrent conflicting policy choices have only one winner', () async {
    final dir = await Directory.systemTemp.createTemp('policy_race_');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/recovery-policy.json');
    final results = await Future.wait([
      RecoveryPolicyStore(file)
          .choose(RecoveryPolicy.unavailable)
          .then((_) => true, onError: (_) => false),
      RecoveryPolicyStore(file)
          .choose(RecoveryPolicy.available)
          .then((_) => true, onError: (_) => false),
    ]);
    expect(results.where((result) => result), hasLength(1));
    expect(await RecoveryPolicyStore(file).read(), RecoveryPolicy.unavailable);
    await file.writeAsString('x' * 5000);
    await expectLater(
      RecoveryPolicyStore(file).read(),
      throwsA(isA<Exception>()),
    );
  });

  test(
    'one installation-wide choice cannot be changed through the app',
    () async {
      final dir = await Directory.systemTemp.createTemp('recovery_policy_');
      addTearDown(() => dir.delete(recursive: true));
      final policy = RecoveryPolicyStore(
        File('${dir.path}/recovery-policy.json'),
      );
      expect(await policy.read(), isNull);
      expect(
        await policy.choose(RecoveryPolicy.unavailable),
        RecoveryPolicy.unavailable,
      );
      expect(await policy.read(), RecoveryPolicy.unavailable);
      await expectLater(
        policy.choose(RecoveryPolicy.available),
        throwsA(isA<Exception>()),
      );
      expect(await policy.read(), RecoveryPolicy.unavailable);
    },
  );

  test('invalid policy is not silently reset', () async {
    final dir = await Directory.systemTemp.createTemp('recovery_policy_');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/recovery-policy.json');
    await file.writeAsString('damaged');
    final policy = RecoveryPolicyStore(file);
    await expectLater(policy.read(), throwsA(isA<Exception>()));
  });
}
