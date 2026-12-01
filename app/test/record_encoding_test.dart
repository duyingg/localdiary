import 'dart:convert';

import 'package:app/core/diary_entry.dart';
import 'package:app/core/record_codec.dart';
import 'package:app/core/record_encoding.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

DiaryEntry entry(
  String id, {
  String body = '正文',
  List<DiaryImage> images = const [],
}) => DiaryEntry(
  id: id,
  type: '日记',
  title: 'synthetic $id',
  body: body,
  tags: '合成',
  date: '2026-11-15',
  pinned: false,
  images: images,
);

RecordEncodingRequest request(
  List<RecordEncoding> records, {
  int capacity = 8,
}) => RecordEncodingRequest(
  records: records,
  recordBytes: 8192,
  maxBlocks: 8,
  capacity: capacity,
);

void main() {
  test('real encoding worker preserves canonical chunks, media and decoded metadata', () async {
    final image = DiaryImage(
      id: 'image',
      mimeType: 'image/png',
      data: base64Encode(img.encodePng(img.Image(width: 8, height: 8))),
    );
    final source = [
      RecordEncoding(
        entry('short', images: [image]),
        revision: 'revision-one',
        version: 2,
      ),
      RecordEncoding(
        entry('long', body: '中文 😀\n' * 1000),
        revision: 'revision-two',
        version: 3,
      ),
    ];
    final encoded = await encodeRecordBatch(request(source));
    final codec = RecordCodec(recordBytes: 8192, maxBlocks: 8);
    var offset = 0;
    for (var i = 0; i < source.length; i++) {
      final value = source[i];
      final expected = await codec.encode(
        value.entry,
        revision: value.revision,
        version: value.version,
      );
      final chunks = encoded.contents.sublist(
        offset,
        offset + encoded.lengths[i],
      );
      expect(chunks, expected);
      final decoded = await codec.decode(chunks);
      expect(decoded.entry.toJson(), value.entry.toJson());
      expect(encoded.documents[i].entry.toJson(), decoded.entry.toJson());
      expect(encoded.documents[i].hash, decoded.hash);
      expect(encoded.documents[i].storedHash, decoded.storedHash);
      expect(encoded.documents[i].revision, value.revision);
      expect(encoded.documents[i].version, value.version);
      offset += chunks.length;
    }
    expect(encoded.lengths.last, greaterThan(1));
    expect(offset, encoded.contents.length);
  });

  test(
    'request and result collections cannot adopt later caller changes',
    () async {
      final source = [
        RecordEncoding(entry('stable'), revision: 'revision', version: 1),
      ];
      final input = request(source);
      source.clear();
      final encoded = await encodeRecordBatch(input);
      expect(encoded.documents.single.entry.id, 'stable');
      expect(() => input.records.clear(), throwsUnsupportedError);
      expect(() => encoded.contents.clear(), throwsUnsupportedError);
      expect(
        () => encoded.contents.first['data'] = 'changed',
        throwsUnsupportedError,
      );
      expect(() => encoded.lengths.clear(), throwsUnsupportedError);
      expect(() => encoded.documents.clear(), throwsUnsupportedError);
    },
  );

  test(
    'later invalid image rejects the whole batch and a fresh retry can succeed',
    () async {
      await expectLater(
        encodeRecordBatch(
          request([
            RecordEncoding(entry('first'), revision: 'one', version: 1),
            RecordEncoding(
              entry(
                'bad',
                images: [
                  DiaryImage(
                    id: 'bad-image',
                    mimeType: 'image/png',
                    data: 'invalid',
                  ),
                ],
              ),
              revision: 'two',
              version: 1,
            ),
          ]),
        ),
        throwsA(isA<VaultException>()),
      );
      final retry = await encodeRecordBatch(
        request([
          RecordEncoding(entry('retry'), revision: 'three', version: 1),
        ]),
      );
      expect(retry.documents.single.entry.id, 'retry');
    },
  );

  test(
    'aggregate block capacity is enforced before returning any documents',
    () async {
      final input = request([
        RecordEncoding(
          entry('one', body: 'x' * 6000),
          revision: 'one',
          version: 1,
        ),
        RecordEncoding(
          entry('two', body: 'x' * 6000),
          revision: 'two',
          version: 1,
        ),
      ], capacity: 3);
      await expectLater(
        encodeRecordBatch(input),
        throwsA(isA<VaultException>()),
      );
    },
  );

  test('duplicate document identities cannot form a batch', () async {
    await expectLater(
      encodeRecordBatch(
        request([
          RecordEncoding(entry('same'), revision: 'one', version: 1),
          RecordEncoding(entry('same'), revision: 'two', version: 1),
        ]),
      ),
      throwsA(isA<VaultException>()),
    );
  });

  test('empty batch with no remaining capacity produces no blocks', () async {
    final output = await encodeRecordBatch(request([], capacity: 0));
    expect(output.documents, isEmpty);
    expect(output.contents, isEmpty);
    expect(output.lengths, isEmpty);
  });

  test('metadata copies retain immutable content and image identity without mutating originals', () {
    final image = DiaryImage(
      id: 'image',
      mimeType: 'image/png',
      data: base64Encode(img.encodePng(img.Image(width: 8, height: 8))),
    );
    final original = entry('original', images: [image]);
    original.validate();
    final before = original.toJson();
    final changed = original.copyWith(
      id: 'new',
      title: 'new title',
      deleted: true,
    );
    expect(original.toJson(), before);
    expect(changed.toJson(), {
      ...before,
      'id': 'new',
      'title': 'new title',
      'deleted': true,
    });
    expect(changed.images.single, same(image));
    expect(() => changed.images.clear(), throwsUnsupportedError);
  });
}
