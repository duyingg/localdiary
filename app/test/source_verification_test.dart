import 'dart:convert';
import 'dart:io';

import 'package:app/core/independent_vault.dart';
import 'package:app/core/record_codec.dart';
import 'package:app/core/record_snapshot.dart';
import 'package:app/core/record_version.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/commit_fixture.dart';
import 'support/receipt_fixture.dart';

void main() {
  late ReceiptFixture f;
  late VaultAuthorVerification verification;
  late String code;
  final conflict = throwsA(isA<RecordConflict>());
  setUp(() async {
    f = await ReceiptFixture.create(verify: false);
    verification = f.reader.verificationFor(
      (await f.reader.listEntries()).single,
    );
    code = await f.source.vault.myAuthorCode;
  });
  tearDown(() => f.dispose());

  Future<void> rejectWithoutWrite() async {
    final before = await f.source.store.file.readAsBytes();
    final writes = f.source.io.replacements;
    await expectLater(verification.verify(code), conflict);
    expect(await f.source.store.file.readAsBytes(), before);
    expect(f.source.io.replacements, writes);
    expect(f.source.store.recordReceipts(f.reader.session!), isEmpty);
    expect(verification.committed, isFalse);
  }

  test('verification writes one atomic receipt, checks only captured blocks and cannot run twice', () async {
    final writes = f.source.io.replacements, reads = f.source.store.reads;
    final accepted = verification.verify(code);
    final repeated = expectLater(verification.verify(code), conflict);
    await accepted;
    await repeated;
    expect(f.source.io.replacements, writes + 1);
    expect(f.source.store.reads, reads);
    expect(verification.isVerified, isTrue);
    expect(verification.committed, isTrue);
    await f.reader.unlock(ReceiptFixture.password);
    await f.reader.listEntries();
    expect(f.reader.isAuthorVerified('record'), isTrue);
    expect(verification.isCurrent, isFalse);
  });

  test('wrong independently received code does not write; explicit correction can retry', () async {
    final before = await f.source.store.file.readAsBytes();
    await expectLater(
      verification.verify('incorrect'),
      throwsA(isA<VaultException>()),
    );
    expect(await f.source.store.file.readAsBytes(), before);
    expect(verification.committed, isFalse);
    await verification.verify(' $code ');
    expect(verification.isVerified, isTrue);
  });

  for (final change in [
    'body',
    'access',
    'delete',
    'revoke',
    'purge',
    'recreate',
  ]) {
    test(
      'a $change while confirming rejects the old version without changing trust',
      () async {
        switch (change) {
          case 'body':
            await f.source.vault.putEntry(commitEntry('changed'));
          case 'access':
            await f.source.vault.setAccess('record', [
              f.reader.shareCode,
            ], true);
          case 'delete':
            await f.source.vault.deleteEntry('record');
          case 'revoke':
            await f.source.vault.setAccess('record', [], true);
          case 'purge':
            await f.source.vault.purgeEntry('record');
          case 'recreate':
            await f.source.vault.purgeEntry('record');
            await f.source.vault.putEntry(commitEntry('original'));
            await f.source.vault.setAccess('record', [
              f.reader.shareCode,
            ], true);
        }
        // The reader cache has intentionally NOT been refreshed. Its metadata
        // slot is unchanged, so only the physical-record precondition can reject.
        await rejectWithoutWrite();
      },
    );
  }

  test('a signed forged payload with unchanged version headers is rejected by recomputing its hash', () async {
    final physical = (await f.source.store.listRecords(f.source.vault.session!))
        .single;
    final changed = Map<String, dynamic>.of(physical.content);
    final data = jsonDecode(
      utf8.decode(base64Url.decode(changed['data'] as String)),
    ) as Map<String, dynamic>;
    data['body'] = 'forged content under the old header';
    changed['data'] = base64UrlEncode(utf8.encode(jsonEncode(data)));
    await f.source.store.updateRecord(
      f.source.vault.session!,
      physical.index,
      changed,
    );
    await rejectWithoutWrite();
  });

  test('unchanged reread preserves a prepared version but cannot relabel an old displayed object', () async {
    final oldEntry = verification.entry;
    await f.reader.listEntries();
    expect(() => f.reader.verificationFor(oldEntry), conflict);
    expect(verification.isCurrent, isTrue);
    await verification.verify(code);
    expect(verification.isVerified, isTrue);
  });

  test(
    'unrelated receiver metadata changes preserve a prepared verification',
    () async {
      await f.reader.renameSpace('renamed receiver');
      await f.reader.setDarkAppearance(true);
      await verification.verify(code);
      expect(verification.isVerified, isTrue);
      expect(f.reader.spaceName, 'renamed receiver');
      expect(f.reader.darkAppearance, isTrue);
    },
  );

  test('forgetting a baseline while confirmation is open cannot be undone by that confirmation', () async {
    await verification.verify(code);
    verification = f.reader.verificationFor(
      (await f.reader.listEntries()).single,
    );
    await f.reader
        .forgetReceiptFor(f.reader.receivedRecords.records.single)
        .forget();
    await rejectWithoutWrite();
  });

  test('another login cannot overwrite a later receipt or reuse the original confirmation', () async {
    final other = IndependentVault(
      f.source.store,
      recoveryPolicy: f.reader.recoveryPolicy,
    );
    addTearDown(other.lock);
    await other.unlock(ReceiptFixture.password);
    await other.renameSpace('another login wrote');
    final before = await f.source.store.file.readAsBytes();
    await expectLater(
      verification.verify(code),
      throwsA(isA<VaultException>()),
    );
    expect(await f.source.store.file.readAsBytes(), before);
    await f.reader.unlock(ReceiptFixture.password);
    await f.reader.listEntries();
    await expectLater(
      verification.verify(code),
      throwsA(isA<VaultException>()),
    );
    expect(await f.source.store.file.readAsBytes(), before);
  });

  test('failed replacement retains the original confirmation for an explicit retry', () async {
    final before = await f.source.store.file.readAsBytes();
    f.source.io.fail = 'replace';
    await expectLater(
      verification.verify(code),
      throwsA(isA<FileSystemException>()),
    );
    expect(await f.source.store.file.readAsBytes(), before);
    expect(f.reader.isAuthorVerified('record'), isFalse);
    expect(f.source.store.recordReceipts(f.reader.session!), isEmpty);
    f.source.io.fail = null;
    await verification.verify(code);
    expect(verification.isVerified, isTrue);
  });

  test('locking before replacement prevents the commit; locking after acknowledgement preserves it', () async {
    final before = await f.source.store.file.readAsBytes();
    f.source.io.onFlush = () async => f.reader.lock();
    await expectLater(
      verification.verify(code),
      throwsA(isA<VaultException>()),
    );
    expect(await f.source.store.file.readAsBytes(), before);
    expect(verification.committed, isFalse);
    f.source.io.onFlush = null;
    await f.reader.unlock(ReceiptFixture.password);
    verification = f.reader.verificationFor(
      (await f.reader.listEntries()).single,
    );
    f.source.io.afterReplace = () async => f.reader.lock();
    await verification.verify(code);
    expect(verification.committed, isTrue);
    expect(f.reader.unlocked, isFalse);
    await f.reader.unlock(ReceiptFixture.password);
    await f.reader.listEntries();
    expect(f.reader.isAuthorVerified('record'), isTrue);
  });

  test('multi-block verification rejects partial and duplicate positions; its input list is frozen', () async {
    await f.source.vault.putEntry(commitEntry('long body ' * 1100));
    final physical = await f.source.store.listRecords(f.reader.session!);
    expect(physical.length, greaterThan(1));
    final decoded = await RecordCodec(
      recordBytes: f.source.store.recordBytes,
      maxBlocks: 4,
    ).decode(physical.map((r) => r.content).toList());
    final document = RecordDocument(
      decoded,
      physical.map((r) => r.index).toList(),
      author: code,
      authorVerified: false,
    );
    final before = await f.source.store.file.readAsBytes();
    for (final positions in [
      [physical.first.index],
      [physical.first.index, physical.first.index],
      [-1],
    ]) {
      await expectLater(
        f.source.store.trustRecord(
          f.reader.session!,
          version: document.stamp,
          indices: positions,
          receipt: document.receipt,
          expectedReceipt: null,
        ),
        conflict,
      );
      expect(await f.source.store.file.readAsBytes(), before);
    }
    final positions = [...document.indices];
    final accepted = f.source.store.trustRecord(
      f.reader.session!,
      version: document.stamp,
      indices: positions,
      receipt: document.receipt,
      expectedReceipt: null,
    );
    positions.clear();
    await accepted;
    expect(
      f.source.store.recordReceipts(f.reader.session!)['record']!.hash,
      document.receipt.hash,
    );
  });

  test(
    'trust in an author does not verify other unpinned records automatically',
    () async {
      await f.source.vault.putEntry(commitEntry('second', id: 'second'));
      await f.source.vault.setAccess('second', [f.reader.shareCode], true);
      await f.reader.listEntries();
      await verification.verify(code);
      expect(f.reader.isAuthorVerified('record'), isTrue);
      expect(f.reader.isAuthorVerified('second'), isFalse);
    },
  );
}
