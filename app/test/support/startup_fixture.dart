import 'dart:io';

import 'package:app/core/recovery_policy.dart';
import 'package:app/ui/startup_controller.dart';

import 'commit_fixture.dart';

class StartupFixture {
  StartupFixture._(this.directory, this.io, this.store);
  final Directory directory;
  final CommitIO io;
  final CommitStore store;
  File get policyFile => File('${directory.path}/recovery-policy.json');
  static Future<StartupFixture> create({bool policy = true}) async {
    final directory = await Directory.systemTemp.createTemp(
      'startup_refactor_',
    );
    final io = CommitIO();
    final store = CommitStore(File('${directory.path}/diary.spaces'), io);
    final fixture = StartupFixture._(directory, io, store);
    if (policy) {
      await RecoveryPolicyStore(fixture.policyFile)
          .choose(RecoveryPolicy.available);
    }
    return fixture;
  }

  StartupController controller({CommitIO? policyIO}) => StartupController(
    resolveStore: () async => store,
    policyFactory: policyIO == null
        ? null
        : (_) => RecoveryPolicyStore(policyFile, fileIO: policyIO),
  );
  Future<void> dispose() => directory.delete(recursive: true);
}
