import 'dart:convert';

import 'package:cryptography/cryptography.dart';

import 'package:app/core/deniable_store.dart';
import 'package:app/core/diary_entry.dart';
import 'package:app/core/record_codec.dart';
import 'package:app/core/record_snapshot.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/image_fixtures.dart';

void main() {
  final codec = RecordCodec(recordBytes: 4096, maxBlocks: 4);
  DiaryEntry entry(String id, String body) => DiaryEntry(
    id: id,
    type: '日记',
    title: '分块验证',
    body: body,
    tags: '',
    date: '2026-11-12',
    pinned: false,
    images: [photoFixture()],
  );
  Future<List<Map<String, dynamic>>> encode(String body) =>
      codec.encode(entry('a', body), revision: 'revision-a', version: 1);
  final invalid = throwsA(isA<VaultException>());

  test(
    'multipart unicode and image round trip is independent of physical order',
    () async {
      final chunks = await encode('字🙂' * 500);
      expect(chunks.length, greaterThan(1));
      final decoded = await codec.decode(chunks.reversed.toList());
      expect(decoded.entry.toJson(), entry('a', '字🙂' * 500).toJson());
      expect(() => decoded.entry.images.clear(), throwsUnsupportedError);
      expect(
        chunks.first['part'],
        0,
      ); // Decode must not sort/mutate caller data.
    },
  );
  test(
    'encode rejects oversize documents and version overflow before storage',
    () async {
      await expectLater(encode('x' * 10000), invalid);
      await expectLater(
        codec.encode(entry('', 'body'), revision: 'r', version: 1),
        invalid,
      );
      for (final version in [0, -1, RecordCodec.maxVersion + 1]) {
        await expectLater(
          codec.encode(entry('a', ''), revision: 'r', version: version),
          invalid,
        );
      }
    },
  );
  test(
    'signed payload fields are validated after integrity succeeds',
    () async {
      for (final mutation in <String, Object?>{
        'type': 'unsupported',
        'date': 'not-a-date',
        'body': 123,
      }.entries) {
        final chunks = await encode('body');
        final json = entry('a', 'body').toJson()
          ..[mutation.key] = mutation.value;
        final bytes = utf8.encode(jsonEncode(json));
        chunks.single['data'] = base64UrlEncode(bytes);
        chunks.single['hash'] = base64UrlEncode(
          (await Sha256().hash(bytes)).bytes,
        );
        await expectLater(codec.decode(chunks), invalid);
      }
    },
  );

  test(
    'invalid domain entries cannot be written into an unreadable archive',
    () async {
      for (final changed in [
        {'type': 'unsupported'},
        {'date': ''},
        {
          'images': [
            entry('a', '').images.single.toJson(),
            entry('a', '').images.single.toJson(),
          ],
        },
      ]) {
        expect(
          () => DiaryEntry.fromJson({...entry('a', '').toJson(), ...changed}),
          invalid,
        );
      }
    },
  );

  test('rejects unchunked or unsupported historical bodies', () async {
    await expectLater(codec.decode([entry('a', 'old').toJson()]), invalid);
    final chunks = await encode('body');
    chunks.single['_diaryChunks'] = 2;
    await expectLater(codec.decode(chunks), invalid);
  });
  for (final mutation in <String, Object?>{
    'document': 'other',
    'revision': 'other',
    'version': 2,
    'count': 99,
    'hash': base64UrlEncode(List.filled(32, 0)),
    'part': 0,
    '_diaryChunks': null,
  }.entries) {
    test('rejects mixed or duplicate chunk ${mutation.key}', () async {
      final chunks = await encode('x' * 2000);
      chunks.last[mutation.key] = mutation.value;
      await expectLater(codec.decode(chunks), invalid);
    });
  }
  test('rejects missing, oversize, malformed and tampered data', () async {
    final chunks = await encode('x' * 2000);
    await expectLater(codec.decode([chunks.first]), invalid);
    for (final data in [
      '?',
      'A' * 3000,
      base64UrlEncode([1, 2, 3]),
      '',
    ]) {
      final value = await encode('body');
      value.single['data'] = data;
      await expectLater(codec.decode(value), invalid);
    }
  });
  test(
    'rejects negative, fractional and excessive chunk counts and indexes',
    () async {
      for (final field in ['count', 'part']) {
        for (final value in [-1, 1.5, 1000000]) {
          final chunks = await encode('body');
          chunks.single[field] = value;
          await expectLater(codec.decode(chunks), invalid);
        }
      }
    },
  );

  final verifier = RecordSnapshotVerifier(codec);
  Future<List<DeniableRecord>> blocks(
    String id,
    String body,
    int offset,
    String author,
  ) async => [
    for (final c in await codec.encode(
      entry(id, body),
      revision: 'r',
      version: 1,
    ))
      DeniableRecord(offset + (c['part'] as int), c, authorCode: author),
  ];
  test(
    'shared ID collision cannot corrupt an owned document or mutate input',
    () async {
      final own = await blocks('a', 'own', 0, 'owner');
      final shared = await blocks('a', 'forged', 10, 'sender');
      final physical = [...shared, ...own];
      final snapshot = await verifier.verify(
        physical,
        canManage: (i) => i == 0,
        receipts: {},
      );
      expect(snapshot.documents['a']!.entry.body, 'own');
      expect(snapshot.warnings.single, contains('身份冲突'));
      expect(physical, hasLength(2));
      expect(() => snapshot.documents.clear(), throwsUnsupportedError);
    },
  );
  test(
    'malformed shared document is isolated; owned corruption aborts snapshot',
    () async {
      final good = await blocks('a', 'healthy', 0, 'owner');
      final broken = DeniableRecord(10, {
        '_diaryChunks': 1,
        'document': 'bad',
      }, authorCode: 'sender');
      final snapshot = await verifier.verify(
        [...good, broken],
        canManage: (i) => i == 0,
        receipts: {},
      );
      expect(snapshot.select().single.body, 'healthy');
      expect(snapshot.warnings, hasLength(1));
      await expectLater(
        verifier.verify(
          [...good, broken],
          canManage: (_) => true,
          receipts: {},
        ),
        invalid,
      );
    },
  );
  test('mixed origins and missing origins are rejected', () async {
    final content = await blocks('a', 'x' * 2000, 0, 'author');
    for (final author in ['other', null]) {
      final next = [...content];
      next[0] = DeniableRecord(0, content[0].content, authorCode: author);
      final snapshot = await verifier.verify(
        next,
        canManage: (_) => false,
        receipts: {},
      );
      expect(snapshot.documents, isEmpty);
      expect(snapshot.warnings.single, contains('来源身份不一致'));
    }
  });
}
