import 'dart:io';
import 'dart:typed_data';

import 'package:app/core/deniable_store.dart';
import 'package:app/core/record_reader.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

class AfterReadJob implements RecordReadJob {
  AfterReadJob(RecordReadRequest request, Future<void> Function() after) {
    inner = RecordReadJob.start(request);
    result = inner.result.then((value) async {
      await after();
      return value;
    });
  }
  late final RecordReadJob inner;
  @override
  late final Future<RecordReadResult> result;
  @override
  int get scanned => inner.scanned;
  @override
  void cancel() => inner.cancel();
}

void main() {
  late Directory directory;
  late DeniableStore store;
  const password = 'synthetic-private-password';
  const otherPassword = 'synthetic-recipient-password';
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('space_binding_');
    store = DeniableStore(
      File('${directory.path}/diary.spaces'),
      memoryPower: 12,
      spaceSlots: 4,
      recordSlots: 16,
      spaceBytes: 8192,
      recordBytes: 8192,
    );

    await store.initialize(
      creationPassword: 'synthetic-creation-credential-v5',
      initialPassword: password,
    );
    await store.createSpace(
      'synthetic-creation-credential-v5',
      otherPassword,
      'recipient',
    );
  });
  tearDown(() async {
    await directory.delete(recursive: true);
  });

  Future<({int slot, int other, String identity})> exhaust(
    bool publicSource,
  ) async {
    final source = (await store.open(publicSource ? '' : password))!;
    final recipient = (await store.open(otherPassword))!;
    try {
      // Ordinary supported writes can exhaust the pool without keeping any
      // management keys: every record is granted only to another space.
      await store.replaceRecords(
        source,
        [],
        List.generate(4, (i) => <String, dynamic>{'body': 'shared $i'}),
        recipients: [recipient.shareCode],
      );
      return (
        slot: source.slot,
        other: recipient.slot,
        identity: source.shareCode,
      );
    } finally {
      source.dispose();
      recipient.dispose();
    }
  }

  test(
    'a normally exhausted space still opens at its original location',
    () async {
      final original = await exhaust(false);
      final opened = await store.open(password);
      try {
        expect(opened, isNotNull);
        expect(opened!.slot, original.slot);
        expect(opened.shareCode, original.identity);
      } finally {
        opened?.dispose();
      }
    },
  );

  for (final reading in [false, true]) {
    test(
      'changed archive identity rejects ${reading ? 'background reading' : 'writing'} from an existing session',
      () async {
        final session = (await store.open(password))!;
        try {
          final changed = await store.file.readAsBytes();
          changed[0] ^= 1;
          await store.file.writeAsBytes(changed, flush: true);
          await expectLater(
            reading
                ? store.listRecords(session)
                : store.rename(session, 'new name'),
            throwsA(isA<VaultException>()),
          );
          expect(await store.file.readAsBytes(), changed);
        } finally {
          session.dispose();
        }
      },
    );
  }

  for (final scenario in [(false, false), (false, true), (true, false)]) {
    test(
      'ciphertext relocation is rejected: public source=${scenario.$1}, public destination=${scenario.$2}',
      () async {
        final original = await exhaust(scenario.$1);
        final destination = scenario.$2 ? 0 : original.other;
        final bytes = await store.file.readAsBytes();
        final start = store.layout.spaceOffset(original.slot);
        final target = store.layout.spaceOffset(destination);
        final copied = Uint8List.fromList(
          bytes.sublist(start, start + store.spaceBytes),
        );
        bytes.fillRange(start, start + store.spaceBytes, 0);
        bytes.setRange(target, target + store.spaceBytes, copied);
        // The relocation itself uses only ciphertext and physical offsets.
        await store.file.writeAsBytes(bytes, flush: true);
        final opened = await store.open(scenario.$1 ? '' : password);
        try {
          expect(opened, isNull);
          expect(await store.file.readAsBytes(), bytes);
        } finally {
          opened?.dispose();
        }
      },
    );
  }

  test(
    'archive identity is rechecked before publishing a completed worker read',
    () async {
      final guarded = DeniableStore(
        store.file,
        memoryPower: 12,
        spaceSlots: 4,
        recordSlots: 16,
        spaceBytes: 8192,
        recordBytes: 8192,
        startRead: (request) => AfterReadJob(request, () async {
          final bytes = await store.file.readAsBytes();
          bytes[0] ^= 1;
          await store.file.writeAsBytes(bytes, flush: true);
        }),
      );
      final session = (await guarded.open(password))!;
      try {
        await expectLater(
          guarded.listRecords(session),
          throwsA(isA<VaultException>()),
        );
      } finally {
        session.dispose();
      }
    },
  );

  test('a complete valid historical snapshot remains readable without an external freshness anchor', () async {
    final original = await store.file.readAsBytes();
    final session = (await store.open(password))!;
    final oldName = session.name;
    try {
      await store.rename(session, 'new name');
    } finally {
      session.dispose();
    }
    await store.file.writeAsBytes(original, flush: true);
    final restored = await store.open(password);
    try {
      expect(restored!.name, oldName);
    } finally {
      restored?.dispose();
    }
  });
}
