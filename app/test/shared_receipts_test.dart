import 'dart:convert';
import 'dart:io';

import 'package:app/core/deniable_store.dart';
import 'package:app/core/independent_vault.dart';
import 'package:app/core/recovery_policy.dart';
import 'package:app/core/record_codec.dart';
import 'package:app/core/diary_entry.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  late DeniableStore store;
  late IndependentVault author;
  late IndependentVault reader;

  const authorPassword = 'author-long-unique-password-123456';
  const readerPassword = 'reader-long-unique-password-654321';
  DiaryEntry entry(String body) => DiaryEntry(
    id: 'document-a',

    type: '日记',
    title: '共享内容',
    body: body,
    tags: '',
    date: '2026-10-13',
    pinned: false,
  );

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('shared_receipts_');
    store = DeniableStore(
      File('${dir.path}/diary.spaces'),
      memoryPower: 12,

      spaceSlots: 4,
      recordSlots: 16,
      spaceBytes: 8192,
      recordBytes: 8192,
    );
    await store.initialize(
      creationPassword: 'synthetic-creation-credential-v5',
      initialPassword: authorPassword,
    );
    await store.createSpace(
      'synthetic-creation-credential-v5',
      readerPassword,
      '收件',
    );
    author = IndependentVault(store, recoveryPolicy: RecoveryPolicy.available);
    reader = IndependentVault(store, recoveryPolicy: RecoveryPolicy.available);
    await author.unlock(authorPassword);
    await reader.unlock(readerPassword);
    await author.putEntry(entry('第一版'));
    await author.setAccess('document-a', [reader.shareCode], true);
    final displayed = (await reader.listEntries()).single;
    await reader.verificationFor(displayed).verify(await author.myAuthorCode);
  });
  tearDown(() async {
    author.lock();
    reader.lock();
    await dir.delete(recursive: true);
  });

  test('receipts survive login, advance on updates, and detect record-only rollback', () async {
    final original = await store.file.readAsBytes();
    final length = original.length;
    await author.putEntry(entry('第二版'));
    expect((await reader.listEntries()).single.body, '第二版');
    reader.lock();
    await reader.unlock(readerPassword);
    expect((await reader.listEntries()).single.body, '第二版');
    expect(reader.isAuthorVerified('document-a'), isTrue);
    final current = await store.file.readAsBytes();
    final recordsStart = 16 + store.spaceSlots * store.spaceBytes;
    current.setRange(recordsStart, current.length, original, recordsStart);
    await store.file.writeAsBytes(current, flush: true);
    expect(await reader.listEntries(), isEmpty);
    expect(reader.integrityWarnings.single, contains('版本倒退'));
    expect(await store.file.length(), length);
    expect(author.receivedRecords.records, isEmpty);
    await reader
        .forgetReceiptFor(reader.receivedRecords.records.single)
        .forget();
    expect((await reader.listEntries()).single.body, '第一版');
    expect(reader.isAuthorVerified('document-a'), isFalse);
  });

  test(
    'revoked or deleted shared content leaves an explicit local warning',
    () async {
      await author.setAccess('document-a', [], true);
      expect(await reader.listEntries(), isEmpty);
      expect(reader.integrityWarnings.single, contains('可能被撤销、删除或损坏'));
      reader.lock();
      await reader.unlock(readerPassword);
      expect(await reader.listEntries(), isEmpty);
      expect(reader.integrityWarnings, hasLength(1));
      await reader
          .forgetReceiptFor(reader.receivedRecords.records.single)
          .forget();
      expect(reader.integrityWarnings, isEmpty);
    },
  );

  test(
    'another trusted author cannot replace the pinned document identity',
    () async {
      await store.createSpace(
        'synthetic-creation-credential-v5',
        'third-author-password-123456789',
        '另一来源',
      );
      final other = (await store.open('third-author-password-123456789'))!;
      addTearDown(other.dispose);
      await store.trustAuthor(reader.session!, await store.authorCode(other));
      await author.setAccess('document-a', [], true);
      await store.createRecord(
        other,
        (await RecordCodec(
          recordBytes: store.recordBytes,
          maxBlocks: 4,
        ).encode(entry('替换内容'), revision: 'substitution', version: 99)).single,
        otherShareCodes: [reader.shareCode],
      );
      expect(await reader.listEntries(), isEmpty);
      expect(reader.integrityWarnings.single, contains('来源与此前核对的身份不符'));
    },
  );

  test('same version with changed signed content is quarantined', () async {
    final record = (await store.listRecords(author.session!)).single;
    final content = Map<String, dynamic>.from(record.content);
    // A valid author signature is not sufficient to silently rewrite a version.
    final data = jsonDecode(
      utf8.decode(base64Url.decode(content['data'] as String)),
    ) as Map;
    data['body'] = '修改但没有递增版本';
    final changed =
        await RecordCodec(recordBytes: store.recordBytes, maxBlocks: 4).encode(
          DiaryEntry.fromJson(Map<String, dynamic>.from(data)),
          revision: 'same-version-change',
          version: content['version'] as int,
        );
    await store.updateRecord(author.session!, record.index, changed.single);
    expect(await reader.listEntries(), isEmpty);
    expect(reader.integrityWarnings.single, contains('同一版本内容发生变化'));
  });

  test(
    'malformed signed shared identities do not block healthy records',
    () async {
      await store.createRecord(
        author.session!,
        {'_diaryChunks': 1, 'document': 42},
        otherShareCodes: [reader.shareCode],
      );
      await store.createRecord(
        author.session!,
        {
          'id': ['invalid'],
        },
        otherShareCodes: [reader.shareCode],
      );
      await store.createRecord(
        author.session!,
        {'_diaryChunks': 2, 'document': 'unsupported'},
        otherShareCodes: [reader.shareCode],
      );
      expect((await reader.listEntries()).single.body, '第一版');
      expect(reader.integrityWarnings, hasLength(3));
      expect(reader.isAuthorVerified('document-a'), isTrue);
      // Own malformed data must still be reported, not silently disappear.
      await expectLater(author.listEntries(), throwsA(isA<VaultException>()));
    },
  );

  test(
    'shared ID collision cannot block or replace a locally managed record',
    () async {
      final own = DiaryEntry.fromJson({
        ...entry('自有正文').toJson(),
        'id': 'reader-owned',
      });
      await reader.putEntry(own);
      await store.createRecord(
        author.session!,
        (await RecordCodec(recordBytes: store.recordBytes, maxBlocks: 4).encode(
          DiaryEntry.fromJson({...own.toJson(), 'body': '伪造的同名共享正文'}),
          revision: 'collision',
          version: 1,
        )).single,
        otherShareCodes: [reader.shareCode],
      );
      final all = await reader.listEntries();
      expect(all, hasLength(2));
      expect(all.singleWhere((e) => e.id == own.id).body, '自有正文');
      expect(reader.canManage(own.id), isTrue);
      expect(reader.integrityWarnings.single, contains('身份冲突'));
      await reader.putEntry(
        DiaryEntry.fromJson({...own.toJson(), 'body': '自有记录仍可编辑'}),
      );
      expect(
        (await reader.listEntries()).singleWhere((e) => e.id == own.id).body,
        '自有记录仍可编辑',
      );
    },
  );

  test(
    'trash refresh observes sharing revocation instead of stale cached content',
    () async {
      await author.deleteEntry('document-a');
      expect(await reader.listEntries(), isEmpty);
      expect(await reader.listEntries(trash: true), hasLength(1));
      final snapshot = await reader.listEntrySnapshot();
      expect(snapshot.visible, isEmpty);
      expect(snapshot.trash, hasLength(1));
      await author.setAccess('document-a', [], true);
      final revoked = await reader.listEntrySnapshot();
      expect(revoked.visible, isEmpty);
      expect(revoked.trash, isEmpty);
      expect(await reader.listEntries(trash: true), isEmpty);
      expect(reader.integrityWarnings.single, contains('可能被撤销、删除或损坏'));
      expect(reader.authorCodeFor('document-a'), isNull);
    },
  );
}
