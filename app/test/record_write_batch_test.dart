import 'dart:typed_data';

import 'package:app/core/archive_crypto.dart';
import 'package:app/core/encoded_data.dart';
import 'package:app/core/record_crypto.dart';
import 'package:app/core/record_write_batch.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late ArchiveCrypto crypto;
  late Uint8List author;
  late List<String> codes;
  late List<RecordRecipient> readers;
  setUp(() async {
    crypto = ArchiveCrypto(memoryPower: 12);
    author = crypto.bytes(32);
    codes = [];
    readers = [];
    for (var i = 0; i < 2; i++) {
      final pair = await crypto.exchange.newKeyPair();
      final private = Uint8List.fromList(await pair.extractPrivateKeyBytes());
      try {
        final code = encodeBytes((await pair.extractPublicKey()).bytes);
        codes.add(code);
        readers.add(RecordRecipient(private, code));
      } finally {
        private.fillRange(0, private.length, 0);
        pair.destroy();
      }
    }
  });
  tearDown(() {
    author.fillRange(0, author.length, 0);
    for (final reader in readers) {
      reader.dispose();
    }
  });

  RecordWriteRequest request(
    List<int> indices,
    List<Map<String, dynamic>> contents, {
    List<int> erased = const [],
  }) => RecordWriteRequest(
    recordBytes: 8192,
    memoryPower: 12,
    indices: indices,
    contents: contents,
    recipients: codes,
    erased: erased,
    authorPrivate: contents.isEmpty ? null : Uint8List.fromList(author),
  );

  test(
    'real batch preserves content, recipients, author and slot signatures',
    () async {
      final content = [
        <String, dynamic>{
          'text': '第一条',
          'nested': {
            'values': [1, 2],
          },
        },
        <String, dynamic>{'text': 'second', 'done': true},
      ];
      final input = request([3, 5], content, erased: [8]);
      final originalAuthor = List<int>.of(author);
      final output = await sealRecordBatch(input);
      final parser = RecordCrypto(crypto, recordBytes: input.recordBytes);
      try {
        expect(output.records.map((r) => r.index), [3, 5, 8]);
        expect(input.authorPrivate, everyElement(0));
        expect(author, originalAuthor);
        expect(
          output.records[0].signingSeed,
          isNot(output.records[1].signingSeed),
        );
        for (var i = 0; i < 2; i++) {
          final record = output.records[i];
          expect(record.bytes.length, input.recordBytes);
          for (final reader in readers) {
            final opened = (await parser.open(
              record.bytes,
              reader.pair,
              record.index,
            ))!;
            expect(opened.content, content[i]);
            expect(opened.authorCode, await crypto.authorCode(author));
            expect(
              opened.signingCode,
              await crypto.signingCode(record.signingSeed!),
            );
            expect(
              await parser.open(record.bytes, reader.pair, record.index + 1),
              isNull,
            );
          }
        }
        final blank = output.records.last;
        expect(blank.bytes.length, input.recordBytes);
        expect(blank.signingSeed, isNull);
        for (final reader in readers) {
          expect(
            await parser.open(blank.bytes, reader.pair, blank.index),
            isNull,
          );
        }
      } finally {
        output.dispose();
      }
      output.dispose();
      for (final record in output.records.take(2)) {
        expect(record.signingSeed, everyElement(0));
        expect(
          await parser.open(record.bytes, readers.first.pair, record.index),
          isNotNull,
        );
      }
    },
  );

  test(
    'a later oversized record fails the entire worker and releases input',
    () async {
      final input = request(
        [1, 2],
        [
          {'text': 'valid first record'},
          {'text': 'x' * 20000},
        ],
      );
      await expectLater(sealRecordBatch(input), throwsA(isA<VaultException>()));
      expect(input.authorPrivate, everyElement(0));
      final retry = await sealRecordBatch(
        request(
          [1],
          [
            {'text': 'retry'},
          ],
        ),
      );
      try {
        expect(retry.records, hasLength(1));
      } finally {
        retry.dispose();
      }
    },
  );

  test('deletion-only work needs no author private key', () async {
    final input = request([], [], erased: [1, 2]);
    expect(input.authorPrivate, isNull);
    final output = await sealRecordBatch(input);
    try {
      final parser = RecordCrypto(crypto, recordBytes: input.recordBytes);
      for (final record in output.records) {
        expect(record.signingSeed, isNull);
        expect(record.bytes.length, input.recordBytes);
        expect(
          await parser.open(record.bytes, readers.first.pair, record.index),
          isNull,
        );
      }
    } finally {
      output.dispose();
    }
  });

  test(
    'invalid worker request releases the caller-owned private copy',
    () async {
      final input = request([], [
        {'text': 'missing slot'},
      ]);
      await expectLater(sealRecordBatch(input), throwsArgumentError);
      expect(input.authorPrivate, everyElement(0));
      expect(author, isNot(everyElement(0)));
    },
  );
}
