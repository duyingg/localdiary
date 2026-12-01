import 'package:app/core/diary_entry.dart';
import 'package:app/core/physical_record.dart';
import 'package:app/core/record_codec.dart';
import 'package:app/core/record_snapshot.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final stopAt in [2, 3]) {
    test(
      stopAt == 2
          ? 'cancellation between shared documents is not hidden as a warning'
          : 'cancellation after the final document prevents snapshot publication',
      () async {
        final codec = RecordCodec(recordBytes: 8192, maxBlocks: 32);
        final physical = <DeniableRecord>[];
        for (var i = 0; i < 2; i++) {
          final entry = DiaryEntry(
            id: 'shared-$i',
            type: '日记',
            title: 'synthetic shared document',
            body: 'body $i',
            tags: '',
            date: '2026-11-15',
            pinned: false,
          );
          final blocks = await codec.encode(
            entry,
            revision: 'revision-$i',
            version: 1,
          );
          physical.add(DeniableRecord(i, blocks.single, authorCode: 'author'));
        }
        final cancellation = VaultException('synthetic cancellation');
        var checkpoints = 0;
        await expectLater(
          RecordSnapshotVerifier(codec).verify(
            physical,
            canManage: (_) => false,
            receipts: const {},
            checkpoint: () async {
              checkpoints++;
              if (checkpoints == stopAt) throw cancellation;
            },
          ),
          throwsA(same(cancellation)),
        );
        expect(checkpoints, stopAt);
      },
    );
  }
}
