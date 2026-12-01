import 'dart:io';

import 'package:app/core/recovery_policy.dart';
import 'package:app/core/staging_files.dart';
import 'package:app/ui/independent_home.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/commit_fixture.dart';

void main() {
  testWidgets(
    'startup recovers owned remnants without changing archive or unknown files',
    (tester) async {
      final f = (await tester.runAsync(CommitFixture.create))!;
      addTearDown(() async => tester.runAsync(f.dispose));
      late Directory abandoned;
      late Directory unknown;
      late File stage;
      late List<int> original;
      await tester.runAsync(() async {
        await RecoveryPolicyStore(
          File('${f.directory.path}/recovery-policy.json'),
        ).choose(RecoveryPolicy.available);
        original = await f.store.file.readAsBytes();
        final root = await Directory('${f.directory.path}/.runtime-temp')
            .create();
        abandoned = await Directory(
          '${root.path}/sengmao-transfer-v1-${pid + 1}-${StagingFiles.token()}',
        ).create();
        await File('${abandoned.path}/payload')
            .writeAsString('abandoned backup');
        unknown = await Directory(
          '${root.path}/sengmao-transfer-v1-${pid + 1}-${StagingFiles.token()}',
        ).create();
        await File('${unknown.path}/user-note.txt').writeAsString('keep');
        stage = File(
          '${f.store.file.path}.sengmao-stage-v1-${pid + 1}-${StagingFiles.token()}.tmp',
        );
        await stage.writeAsString('interrupted stage');
      });
      await tester.pumpWidget(
        MaterialApp(home: IndependentHome(initialStore: f.store)),
      );
      final watch = Stopwatch()..start();
      while (find.text('日常会话').evaluate().isEmpty &&
          watch.elapsed < const Duration(seconds: 15)) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
        expect(tester.takeException(), isNull);
      }
      expect(find.text('日常会话'), findsWidgets);
      await tester.runAsync(() async {
        expect(await abandoned.exists(), isFalse);
        expect(await stage.exists(), isFalse);
        expect(
          await File('${unknown.path}/user-note.txt').readAsString(),
          'keep',
        );
        expect(await f.store.file.readAsBytes(), original);
      });
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
