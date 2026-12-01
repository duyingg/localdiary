import 'dart:io';
import 'dart:typed_data';

import 'package:app/core/archive_crypto.dart';
import 'package:app/core/archive_layout.dart';
import 'package:app/core/deniable_store.dart';
import 'package:app/core/diary_entry.dart';
import 'package:app/core/encoded_data.dart';
import 'package:app/core/space_metadata.dart';
import 'package:app/core/space_context.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final invalid = throwsA(isA<VaultException>());
  final layout = ArchiveLayout(
    spaceSlots: 4,
    recordSlots: 16,
    spaceBytes: 8192,
    recordBytes: 8192,
  );
  final code = encodeBytes(List.filled(32, 2));
  SpaceMetadata fixture() {
    final base = SpaceMetadata.create(
      layout,
      1,
      '测试',
      List.filled(32, 1),
      code,
    );
    final record = ManagedRecord([code], List.filled(32, 3));
    try {
      return base.copyWith(recordPool: [5, 6, 7], managed: {4: record});
    } finally {
      base.dispose();
      record.dispose();
    }
  }

  final entry = DiaryEntry(
    id: 'draft',
    type: '便签',
    title: '草稿',
    body: 'body',
    tags: '',
    date: '2026-11-12',
    pinned: false,
  );
  test('typed state round trip has immutable collections and independently owned secrets', () {
    final state = fixture();
    final copy = SpaceMetadata.fromJson(state.toJson(), layout, 1);
    final next = state.copyWith(name: '新名称');
    state.dispose();
    expect(() => state.privateKey.copyBytes(), invalid);
    expect(copy.privateKey.copyBytes(), List.filled(32, 1));
    expect(next.managed[4]!.signingSeed.copyBytes(), List.filled(32, 3));
    expect(() => copy.recordPool.clear(), throwsUnsupportedError);
    expect(() => copy.managed.clear(), throwsUnsupportedError);
    expect(() => copy.managed[4]!.codes.clear(), throwsUnsupportedError);
    expect(() => copy.copyWith(name: ''), invalid);
    expect(copy.managed[4]!.signingSeed.copyBytes(), List.filled(32, 3));
    next.dispose();
    copy.dispose();
  });
  final corruptions = <String, void Function(Map<String, dynamic>)>{
    'invalid draft type': (j) => j['recoveryDraft'] = {
      ...RecoveryDraft(entry: entry, base: null).toJson(),
      'entry': {...entry.toJson(), 'type': 'unknown'},
    },
    'invalid draft date': (j) => j['recoveryDraft'] = {
      ...RecoveryDraft(entry: entry, base: null).toJson(),
      'entry': {...entry.toJson(), 'date': 'invalid'},
    },
    'missing required field': (j) => j.remove('idleMinutes'),
    'unknown legacy field': (j) => j['level'] = 1,
    'invalid name': (j) => j['name'] = '',
    'invalid idle timeout': (j) => j['idleMinutes'] = 0,
    'noncanonical public key': (j) => j['publicKey'] = code.replaceAll('=', ''),
    'short private key': (j) => j['privateKey'] = encodeBytes([1]),
    'out-of-partition free slot': (j) => j['recordPool'] = [0],
    'duplicate free slot': (j) => j['recordPool'] = [5, 5],
    'managed/free overlap': (j) => j['recordPool'] = [4, 5],
    'foreign managed slot': (j) =>
        j['managed'] = {'0': (j['managed'] as Map)['4']},
    'index alias': (j) => j['managed'] = {'04': (j['managed'] as Map)['4']},
    'manager cannot read': (j) =>
        (j['managed']['4'] as Map)['codes'] = [encodeBytes(List.filled(32, 4))],
    'duplicate recipients': (j) =>
        (j['managed']['4'] as Map)['codes'] = [code, code],
    'empty recipients': (j) => (j['managed']['4'] as Map)['codes'] = [],
    'invalid signing seed': (j) =>
        (j['managed']['4'] as Map)['signingSeed'] = '?',
    'invalid trusted identity': (j) => j['trustedAuthors'] = ['?'],
    'duplicate trusted identity': (j) => j['trustedAuthors'] = [code, code],
    'untrusted receipt': (j) => j['recordReceipts'] = {
      'doc': {'author': code, 'version': 1, 'hash': code, 'label': 'test'},
    },
    'boolean as text': (j) => j['preferences']['darkAppearance'] = 'true',
    'duplicate calendars': (j) => j['preferences']['calendars'] = [1, 1],
    'negative calendar': (j) => j['preferences']['calendars'] = [-1],
    'rolled over holiday date': (j) => j['preferences']['holidays'] = [
      {'date': '2026-02-31', 'title': 'bad', 'yearly': false},
    ],
    'mismatched draft identity': (j) => j['recoveryDraft'] = {
      ...RecoveryDraft(entry: entry, base: null).toJson(),
      'id': 'other',
    },
    'fractional draft version': (j) => j['recoveryDraft'] = {
      ...RecoveryDraft(entry: entry, base: null).toJson(),
      'base': {
        'id': entry.id,
        'revision': 'revision',
        'number': 1.5,
        'hash': code,
      },
    },
  };
  for (final mutation in corruptions.entries) {
    test('rejects ${mutation.key} before exposing space state', () {
      final state = fixture();
      final json = state.toJson();
      state.dispose();
      mutation.value(json);
      expect(() => SpaceMetadata.fromJson(json, layout, 1), invalid);
    });
  }
  test('draft quota and public trust restrictions apply to candidates', () {
    final state = fixture();
    final huge = DiaryEntry.fromJson({...entry.toJson(), 'body': 'x' * 25000});
    expect(
      () => state.copyWith(draft: RecoveryDraft(entry: huge, base: null)),
      invalid,
    );
    state.dispose();
    final public = SpaceMetadata.create(
      layout,
      0,
      '日常',
      List.filled(32, 1),
      code,
    );
    expect(() => public.copyWith(trustedAuthors: [code]), invalid);
    public.dispose();
  });
  test('receipt identity, digest, version and rollback constraints are centralized', () {
    final receipt = RecordReceipt(
      author: code,
      version: 2,
      hash: code,
      label: 'known',
    );
    expect(
      receipt.accepts(
        RecordReceipt(author: code, version: 1, hash: code, label: 'old'),
      ),
      isFalse,
    );
    expect(
      () => RecordReceipt(author: code, version: 0, hash: code, label: ''),
      invalid,
    );
    expect(
      () => RecordReceipt(author: code, version: 1, hash: '?', label: ''),
      invalid,
    );
  });
  test(
    'authenticated but inconsistent key pair or allocation cannot open',
    () async {
      final dir = await Directory.systemTemp.createTemp('metadata_validation_');
      addTearDown(() => dir.delete(recursive: true));
      final store = DeniableStore(
        File('${dir.path}/test.spaces'),
        memoryPower: 12,
        spaceSlots: 4,
        recordSlots: 16,
        spaceBytes: 8192,
        recordBytes: 8192,
      );
      const password = 'schema-private-password-123456';
      await store.initialize(
        creationPassword: 'synthetic-creation-credential-v5',
        initialPassword: password,
      );
      final session = (await store.open(password))!;
      final slot = session.slot;
      session.dispose();
      final crypto = ArchiveCrypto(memoryPower: 12);
      final original = await store.file.readAsBytes();
      final key = await crypto.derive(password, original.sublist(0, 16));
      final offset = layout.spaceOffset(slot);
      final context = SpaceContext(
        archiveId: original.sublist(0, 16),
        layout: layout,
        slot: slot,
        memoryPower: 12,
      );
      try {
        for (final field in ['privateKey', 'recordPool']) {
          final json = await crypto.openSpace(
            original.sublist(offset, offset + layout.spaceBytes),
            key,
            context,
          );
          json[field] = field == 'privateKey'
              ? encodeBytes(List.filled(32, 7))
              : [0];
          final mutated = Uint8List.fromList(original);
          mutated.setRange(
            offset,
            offset + layout.spaceBytes,
            await crypto.sealSpace(json, key, context),
          );
          await store.file.writeAsBytes(mutated, flush: true);
          expect(await store.open(password), isNull);
          expect(await store.file.readAsBytes(), mutated);
        }
      } finally {
        key.fillRange(0, key.length, 0);
      }
    },
  );
}
