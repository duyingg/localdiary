import 'package:app/core/independent_vault.dart';
import 'package:app/core/received_records.dart';
import 'package:app/core/recovery_policy.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/commit_fixture.dart';
import 'support/receipt_fixture.dart';

void main() {
  late ReceiptFixture f;
  setUp(() async => f = await ReceiptFixture.create());
  tearDown(() => f.dispose());
  final conflict = throwsA(isA<ReceiptConflict>());

  test(
    'a new read invalidates both prepared command and displayed receipt',
    () async {
      final shown = f.reader.receivedRecords.records.single;
      final command = f.reader.forgetReceiptFor(shown);
      await f.source.vault.putEntry(commitEntry('new shared version'));
      await f.reader.listEntries();
      final bytes = await f.source.store.file.readAsBytes();
      final writes = f.source.io.replacements;
      await expectLater(command.forget(), conflict);
      expect(
        () => f.reader.forgetReceiptFor(shown),
        throwsA(isA<ReceiptConflict>()),
      );
      expect(await f.source.store.file.readAsBytes(), bytes);
      expect(f.source.io.replacements, writes);
      expect(
        f.reader.receivedRecords.records.single.receipt.version,
        greaterThan(shown.receipt.version),
      );
    },
  );

  test(
    'forget then re-pin the identical version invalidates old confirmations',
    () async {
      final shown = f.reader.receivedRecords.records.single;
      final stale = f.reader.forgetReceiptFor(shown);
      final used = f.reader.forgetReceiptFor(shown);
      await used.forget();
      await f.reader
          .verificationFor((await f.reader.listEntries()).single)
          .verify(await f.source.vault.myAuthorCode);
      expect(
        f.reader.receivedRecords.records.single.receipt.toJson(),
        shown.receipt.toJson(),
      );
      final bytes = await f.source.store.file.readAsBytes();
      await expectLater(stale.forget(), conflict);
      await expectLater(used.forget(), conflict);
      expect(await f.source.store.file.readAsBytes(), bytes);
    },
  );

  test(
    'unrelated metadata writes retain the original receipt confirmation',
    () async {
      final command = f.reader.forgetReceiptFor(
        f.reader.receivedRecords.records.single,
      );
      await f.reader.renameSpace('renamed reader');
      await f.reader.setDarkAppearance(true);
      await command.forget();
      expect(f.reader.receivedRecords.records, isEmpty);
      expect((await f.source.vault.listEntries()).single.body, 'original');
    },
  );

  test('two queued executions acknowledge only one write', () async {
    final command = f.reader.forgetReceiptFor(
      f.reader.receivedRecords.records.single,
    );
    final before = f.source.io.replacements;
    final first = command.forget();
    final second = expectLater(command.forget(), conflict);
    await Future.wait([first, second]);
    expect(f.source.io.replacements, before + 1);
  });

  test(
    'failed replacement preserves receipt and permits explicit retry',
    () async {
      final shown = f.reader.receivedRecords.records.single;
      final command = f.reader.forgetReceiptFor(shown);
      final bytes = await f.source.store.file.readAsBytes();
      f.source.io.fail = 'replace';
      await expectLater(command.forget(), throwsA(isA<Exception>()));
      expect(await f.source.store.file.readAsBytes(), bytes);
      expect(
        identical(
          f.reader.receivedRecords.records.single.receipt,
          shown.receipt,
        ),
        isTrue,
      );
      f.source.io.fail = null;
      await command.forget();
      f.reader.lock();
      await f.reader.unlock(ReceiptFixture.password);
      expect(f.reader.receivedRecords.records, isEmpty);
    },
  );

  test('same password relogin cannot inherit an old receipt command', () async {
    final command = f.reader.forgetReceiptFor(
      f.reader.receivedRecords.records.single,
    );
    f.reader.lock();
    await f.reader.unlock(ReceiptFixture.password);
    final bytes = await f.source.store.file.readAsBytes();
    await expectLater(command.forget(), throwsA(isA<VaultException>()));
    expect(await f.source.store.file.readAsBytes(), bytes);
  });

  test(
    'a second login advancing disk metadata cannot be overwritten',
    () async {
      final command = f.reader.forgetReceiptFor(
        f.reader.receivedRecords.records.single,
      );
      final other = IndependentVault(
        f.source.store,
        recoveryPolicy: RecoveryPolicy.available,
      );
      addTearDown(other.lock);
      await other.unlock(ReceiptFixture.password);
      await f.source.vault.putEntry(commitEntry('advanced elsewhere'));
      await other.listEntries();
      final bytes = await f.source.store.file.readAsBytes();
      await expectLater(command.forget(), throwsA(isA<VaultException>()));
      expect(await f.source.store.file.readAsBytes(), bytes);
      expect(
        other.receivedRecords.records.single.receipt.version,
        greaterThan(f.reader.receivedRecords.records.single.receipt.version),
      );
    },
  );

  test(
    'lock after atomic replacement preserves the successful acknowledgement',
    () async {
      final command = f.reader.forgetReceiptFor(
        f.reader.receivedRecords.records.single,
      );
      f.source.io.afterReplace = () async => f.reader.lock();
      await command.forget();
      expect(f.reader.unlocked, isFalse);
      await f.reader.unlock(ReceiptFixture.password);
      expect(f.reader.receivedRecords.records, isEmpty);
      expect((await f.reader.listEntries()).single.body, 'original');
      expect(f.reader.isAuthorVerified('record'), isFalse);
    },
  );

  test(
    'published history is immutable and independent of later metadata',
    () async {
      final shown = f.reader.receivedRecords;
      expect(() => shown.records.clear(), throwsUnsupportedError);
      expect(() => shown.warnings.add('changed'), throwsUnsupportedError);
      await f.reader.forgetReceiptFor(shown.records.single).forget();
      expect(shown.records, hasLength(1));
      expect(f.reader.receivedRecords.records, isEmpty);
    },
  );
}
