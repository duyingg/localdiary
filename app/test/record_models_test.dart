import 'dart:convert';

import 'package:app/core/diary_entry.dart';
import 'package:app/core/encoded_data.dart';
import 'package:app/core/image_envelope.dart';
import 'package:app/core/series_document.dart';
import 'package:app/core/space_metadata.dart';
import 'package:app/core/vault_exception.dart';
import 'package:app/core/visible_package.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/image_fixtures.dart';

void main() {
  final invalid = throwsA(isA<VaultException>());
  DiaryEntry entry({List<DiaryImage> images = const []}) => DiaryEntry(
    id: 'record',
    type: '日记',
    title: '标题',
    body: '正文',
    tags: '',
    date: '2026-11-12',
    pinned: false,
    images: images,
  );
  SeriesDocument series({List<SeriesChapter> chapters = const []}) =>
      SeriesDocument(
        synopsis: '简介',
        chapters: chapters,
        startedAt: '2026-11-12',
      );

  test(
    'record schema requires every current field and rejects unknown fields',
    () {
      final json = entry().toJson();
      for (final key in json.keys) {
        expect(
          () => DiaryEntry.fromJson({...json}..remove(key)),
          invalid,
          reason: key,
        );
      }
      expect(() => DiaryEntry.fromJson({...json, 'level': 1}), invalid);
      for (final mutation in <String, Object?>{
        'pinned': 0,
        'completed': null,
        'body': [],
        'images': {},
        'type': '未知',
        'title': 'x' * 4097,
      }.entries) {
        expect(
          () => DiaryEntry.fromJson({...json, mutation.key: mutation.value}),
          invalid,
        );
      }
    },
  );

  test(
    'ISO dates reject normalized overflow, invalid zones and loose syntax',
    () {
      for (final date in [
        '2026-02-29',
        '2024-02-30',
        '2026-13-01',
        '0000-01-01',
        '2026-01-01T24:00:00',
        '2026-01-01T00:60:00',
        '2026-01-01T00:00:60',
        '2026-01-01T00:00:00+24:00',
        '2026-01-01T00:00:00+08:60',
        '20260101',
      ]) {
        expect(() => dataDate(date), invalid, reason: date);
      }
      for (final date in [
        '2024-02-29',
        '2026-11-12T23:59:59.123456',
        '2026-11-12T23:59:59.123456+08:00',
        '2026-11-12T23:59:59Z',
      ]) {
        expect(dataDate(date), date);
      }
    },
  );

  test(
    'image encoding rejects malformed, noncanonical and unsupported input',
    () {
      for (final data in [
        '',
        'AA',
        'AB==',
        'AAB=',
        'AA==\n',
        'AA__',
        'A===',
        '====',
        '%41A==',
      ]) {
        expect(
          () =>
              DiaryImage(id: 'i', mimeType: 'image/png', data: data).validate(),
          invalid,
          reason: data,
        );
      }
      for (var length = 1; length < 260; length++) {
        final data = base64Encode(List.generate(length, (i) => (i * 17) % 256));
        expect(base64Encode(decodeImageData(data)), data);
        expect(
          () => DiaryImage(
            id: 'i',
            mimeType: 'image/jpeg',
            data: data,
          ).validate(),
          invalid,
        );
      }
      expect(
        () => DiaryImage(
          id: 'i',
          mimeType: 'image/svg+xml',
          data: 'AA==',
        ).validate(),
        invalid,
      );
      expect(
        () => DiaryImage(
          id: 'i',
          mimeType: 'image/png',
          data: 'A' * (((DiaryImage.maxBytes + 2) ~/ 3) * 4),
        ).validate(),
        invalid,
      );
    },
  );

  test(
    'image identities and count are checked and record snapshots are immutable',
    () {
      final image = photoFixture(id: 'i');
      final mutable = [image];
      final snapshot = entry(images: mutable);
      mutable.clear();
      expect(snapshot.images, hasLength(1));
      expect(() => snapshot.images.clear(), throwsUnsupportedError);
      expect(() => entry(images: [image, image]).validate(), invalid);
      expect(() => entry(images: List.filled(5, image)).validate(), invalid);
      expect(
        () => DiaryImage.fromJson({...image.toJson(), 'extra': true}),
        invalid,
      );
    },
  );

  test(
    'series accepts only complete current structure without legacy fallback',
    () {
      final json = jsonDecode(series().encode()) as Map<String, dynamic>;
      for (final body in [
        'plain text',
        '[]',
        '{',
        jsonEncode({...json, 'kind': 'series-v1'}),
        jsonEncode({...json, 'kind': 'series-v2'}),
      ]) {
        expect(() => SeriesDocument.parse(body), invalid);
      }
      for (final key in json.keys) {
        expect(
          () => SeriesDocument.parse(jsonEncode({...json}..remove(key))),
          invalid,
          reason: key,
        );
      }
      for (final mutation in <String, Object?>{
        'goalInput': 1.5,
        'finished': 1,
        'goalKind': 'unsupported',
        'chapters': [null],
        'startedAt': '2026-02-31',
      }.entries) {
        expect(
          () => SeriesDocument.parse(
            jsonEncode({...json, mutation.key: mutation.value}),
          ),
          invalid,
        );
      }
      expect(
        () => SeriesChapter.fromJson({
          'title': '一',
          'body': '正文',
          'createdAt': '2026-11-12',
          'complete': true,
        }),
        invalid,
      );
    },
  );

  test(
    'series chapters are immutable and goal progress does not finish a series',
    () {
      final chapters = [
        const SeriesChapter(title: '一', body: '文字🙂', createdAt: '2026-11-12'),
      ];
      final doc = series(chapters: chapters)
          .copyWith(goalKind: 'words', goalInput: '3');
      chapters.clear();
      expect(doc.wordCount, 3);
      expect(doc.updatedDays, 1);
      expect(doc.progress, 1);
      expect(doc.finished, isFalse);
      expect(() => doc.chapters.clear(), throwsUnsupportedError);
      expect(SeriesDocument.parse(doc.encode()).encode(), doc.encode());
    },
  );

  test('unfinished goal text survives a recovery checkpoint without integer coercion', () {
    for (final input in [
      '',
      '1.5',
      '-1',
      '0x10',
      '+2',
      '2147483648',
      '  abc  ',
    ]) {
      final doc = series().copyWith(goalKind: 'chapters', goalInput: input);
      expect(doc.validateGoalForSave, invalid);
      expect(doc.progress, isNull);
      final record = DiaryEntry.fromJson({
        ...entry().toJson(),
        'type': '连载',
        'body': doc.encode(),
      });
      final checkpoint = RecoveryDraft(entry: record, base: null);
      final restored = RecoveryDraft.fromJson(checkpoint.toJson());
      expect(SeriesDocument.parse(restored.entry.body).goalInput, input);
    }
  });

  test('invalid series content is rejected at the record boundary', () {
    expect(
      () => DiaryEntry.fromJson({
        ...entry().toJson(),
        'type': '连载',
        'body': 'legacy',
      }),
      invalid,
    );
  });

  test('visible packages require their schema and reject duplicate, deleted or excessive records', () {
    final raw = VisiblePackage([entry()]).toJson();
    expect(
      VisiblePackage.fromJson(raw, maxEntries: 1).entries.single.body,
      '正文',
    );
    for (final malformed in [
      {'entries': []},
      {...raw, 'extra': true},
      {...raw, 'kind': 'old'},
      {
        ...raw,
        'entries': [entry().toJson(), entry().toJson()],
      },
      {
        ...raw,
        'entries': [
          {...entry().toJson(), 'deleted': true},
        ],
      },
      {
        ...raw,
        'entries': [
          {...entry().toJson()}..remove('id'),
        ],
      },
    ]) {
      expect(() => VisiblePackage.fromJson(malformed, maxEntries: 4), invalid);
    }
    expect(() => VisiblePackage.fromJson(raw, maxEntries: 0), invalid);
    expect(
      () => VisiblePackage.fromJson(raw, maxEntries: 1).entries.clear(),
      throwsUnsupportedError,
    );
  });
}
