import 'package:app/core/independent_vault.dart';
import 'package:app/core/recovery_policy.dart';

import 'commit_fixture.dart';

class ReceiptFixture {
  ReceiptFixture._(this.source, this.reader);
  static const password = 'receipt-reader-password-123456789';
  final CommitFixture source;
  final IndependentVault reader;
  static Future<ReceiptFixture> create({bool verify = true}) async {
    final source = await CommitFixture.create();
    await source.store.createSpace(
      'synthetic-creation-credential-v5',
      password,
      '接收空间',
    );
    final reader = IndependentVault(
      source.store,
      recoveryPolicy: RecoveryPolicy.available,
    );
    await reader.load();
    await reader.unlock(password);
    await source.vault.setAccess('record', [reader.shareCode], true);
    final displayed = (await reader.listEntries()).single;
    if (verify) {
      await reader
          .verificationFor(displayed)
          .verify(await source.vault.myAuthorCode);
    }
    return ReceiptFixture._(source, reader);
  }

  Future<void> dispose() async {
    reader.lock();
    await source.dispose();
  }
}
