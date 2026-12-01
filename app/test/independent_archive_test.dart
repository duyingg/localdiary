import 'dart:io';

import 'package:app/core/deniable_store.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory dir;
  late DeniableStore store;

  const lowPassword = '低空间独立长口令-123456';
  const hiddenPassword = '隐藏空间独立长口令-789012';
  DeniableStore at(File file) => DeniableStore(
    file,
    memoryPower: 12,

    spaceSlots: 8,
    recordSlots: 16,
    spaceBytes: 4096,
    recordBytes: 8192,
  );

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('independent_archive_');
    store = at(File('${dir.path}/diary.spaces'));
    await store.initialize(
      creationPassword: 'synthetic-creation-credential-v5',
    );
  });
  tearDown(() async => dir.delete(recursive: true));

  test(
    'concurrent creation reserves separate spaces without overwrite',
    () async {
      final outcomes = await Future.wait([
        store
            .createSpace(
              'synthetic-creation-credential-v5',
              lowPassword,
              '第一请求',
            )
            .then((_) => true, onError: (_) => false),
        store
            .createSpace(
              'synthetic-creation-credential-v5',
              hiddenPassword,
              '第二请求',
            )
            .then((_) => true, onError: (_) => false),
      ]);
      expect(outcomes.where((ok) => ok), hasLength(2));
      final first = await store.open(lowPassword);
      final second = await store.open(hiddenPassword);
      expect([first, second].whereType<SpaceSession>(), hasLength(2));
      first?.dispose();
      second?.dispose();
    },
  );

  test('production v3 layout initializes, saves, lists and restores a backup', () async {
    final production = DeniableStore.independent(
      File('${dir.path}/production.spaces'),
    );

    final watch = Stopwatch()..start();
    await production.initialize(
      creationPassword: 'synthetic-creation-credential-v5',
    );
    expect(await production.file.length(), 68157456);
    await production.createSpace(
      'synthetic-creation-credential-v5',
      lowPassword,
      '生产布局',
    );
    final space = (await production.open(lowPassword))!;
    expect(space.remainingRecordCapacity, 32);
    await production.createRecord(space, {'title': '默认参数实际读写'});
    expect(
      (await production.listRecords(space)).single.content['title'],
      '默认参数实际读写',
    );
    final backup = File('${dir.path}/production.backup');
    const backupPassword = '生产布局备份独立长口令-ABC123456';
    await production.exportEncryptedBackup(backup, backupPassword);
    await production.restoreEncryptedBackup(
      backup,
      backupPassword,
      lowPassword,
    );
    final restored = (await production.open(lowPassword))!;
    expect(
      (await production.listRecords(restored)).single.content['title'],
      '默认参数实际读写',
    );
    space.dispose();
    restored.dispose();
    // ignore: avoid_print
    print(
      'Production v3 initialization, record and backup round trip: ${watch.elapsedMilliseconds} ms',
    );
  }, timeout: const Timeout(Duration(minutes: 3)));

  // Reproduces the old v2 attack without passwords: all eight X25519
  // encodings have a zero top bit in used records; uniform empty bytes pass
  // with probability 1/256. After repair EVERY slot passes before/after use.
  Future<void> expectUniformEnvelopeShape(DeniableStore archive) async {
    final bytes = await archive.file.readAsBytes();
    var candidates = 0;
    for (var record = 0; record < archive.recordSlots; record++) {
      final start =
          16 +
          archive.spaceSlots * archive.spaceBytes +
          record * archive.recordBytes;
      if (List.generate(
        8,
        (i) => bytes[start + i * 92 + 31] & 128,
      ).every((bit) => bit == 0)) {
        candidates++;
      }
    }
    expect(candidates, archive.recordSlots);
  }

  test(
    'unused, occupied and deleted records defeat the top-bit classifier',
    () async {
      await expectUniformEnvelopeShape(store);
      await store.createSpace(
        'synthetic-creation-credential-v5',
        lowPassword,
        '本空间',
      );
      final low = (await store.open(lowPassword))!;
      final index = await store.createRecord(low, {'title': '内容'});
      await expectUniformEnvelopeShape(store);
      await store.deleteRecord(low, index);
      await expectUniformEnvelopeShape(store);
      expect(await store.listRecords(low), isEmpty);
      low.dispose();
    },
  );

  test('current space reports damage to its own managed record', () async {
    await store.createSpace(
      'synthetic-creation-credential-v5',
      lowPassword,
      '损坏告警',
    );
    final own = (await store.open(lowPassword))!;
    final index = await store.createRecord(own, {'title': '不可静默丢失'});
    final offset =
        16 + store.spaceSlots * store.spaceBytes + index * store.recordBytes;
    final handle = await store.file.open(mode: FileMode.writeOnly);
    try {
      await handle.setPosition(offset);
      await handle.writeFrom(List.filled(store.recordBytes, 0));
      await handle.flush();
    } finally {
      await handle.close();
    }
    await expectLater(store.listRecords(own), throwsA(isA<VaultException>()));
    own.dispose();
  });

  test(
    'shared author identity is separate and can be pinned by a recipient',
    () async {
      await store.createSpace(
        'synthetic-creation-credential-v5',
        lowPassword,
        '作者',
      );
      await store.createSpace(
        'synthetic-creation-credential-v5',
        hiddenPassword,
        '收件人',
      );
      final author = (await store.open(lowPassword))!;
      final recipient = (await store.open(hiddenPassword))!;
      final index = await store.createRecord(
        author,
        {'title': '已授权内容'},
        otherShareCodes: [recipient.shareCode],
      );
      final unverified = (await store.listRecords(recipient)).single;
      expect(unverified.authorVerified, isFalse);
      expect(unverified.authorCode, await store.authorCode(author));
      final public = (await store.open(''))!;
      await expectLater(
        store.trustAuthor(public, unverified.authorCode!),
        throwsA(isA<VaultException>()),
      );
      await expectLater(
        store.trustAuthor(recipient, await store.authorCode(public)),
        throwsA(isA<VaultException>()),
      );
      public.dispose();
      await store.trustAuthor(recipient, unverified.authorCode!);
      expect(
        (await store.listRecords(recipient)).single.authorVerified,
        isTrue,
      );
      await store.updateRecord(author, index, {'title': '更新内容'});
      final updated = (await store.listRecords(recipient)).single;
      expect(updated.content['title'], '更新内容');
      expect(updated.authorVerified, isTrue);
      author.dispose();
      recipient.dispose();
    },
  );

  test(
    'same low view and capacity with and without an occupied hidden partition',
    () async {
      await store.createSpace(
        'synthetic-creation-credential-v5',
        lowPassword,
        '同样的低空间',
      );
      final low = (await store.open(lowPassword))!;
      await store.createRecord(low, {'title': '可见记录'});
      final control = at(File('${dir.path}/control.spaces'));
      await store.file.copy(control.file.path);
      final controlLow = (await control.open(lowPassword))!;
      final publicBefore = (await store.open(''))!;
      final original = await store.file.readAsBytes();
      await store.createSpace(
        'synthetic-creation-credential-v5',
        hiddenPassword,
        '另一个空间',
      );
      final hidden = (await store.open(hiddenPassword))!;
      expect(hidden.remainingRecordCapacity, 2);
      for (var i = 0; i < 2; i++) {
        await store.createRecord(hidden, {'title': '隐藏记录$i'});
      }
      final after = await store.file.readAsBytes();
      expect(after.length, original.length);
      // No mutation to public/low slot, no shared global allocation metadata.
      for (final session in [low, publicBefore]) {
        final start = 16 + session.slot * store.spaceBytes;
        expect(
          after.sublist(start, start + store.spaceBytes),
          original.sublist(start, start + store.spaceBytes),
        );
      }
      expect(low.name, controlLow.name);
      expect(low.shareCode, controlLow.shareCode);
      expect(low.remainingRecordCapacity, controlLow.remainingRecordCapacity);
      expect(
        (await store.listRecords(low)).map((e) => e.content),
        (await control.listRecords(controlLow)).map((e) => e.content),
      );
      await store.createRecord(low, {'title': '填满本空间'});
      await control.createRecord(controlLow, {'title': '填满本空间'});
      for (final session in [low, controlLow]) {
        await expectLater(
          session.store.createRecord(session, {'title': '超出容量'}),
          throwsA(isA<VaultException>()),
        );
      }
      expect(await store.listRecords(hidden), hasLength(2));
      await expectUniformEnvelopeShape(store);
      await expectUniformEnvelopeShape(control);
      low.dispose();
      controlLow.dispose();
      publicBefore.dispose();
      hidden.dispose();
    },
  );

  test(
    'v3 sharing, self exclusion, and full backup remain functional',
    () async {
      await store.createSpace(
        'synthetic-creation-credential-v5',
        lowPassword,
        '本空间',
      );
      await store.createSpace(
        'synthetic-creation-credential-v5',
        hiddenPassword,
        '另一空间',
      );
      final low = (await store.open(lowPassword))!;
      final hidden = (await store.open(hiddenPassword))!;
      final index = await store.createRecord(
        hidden,
        {'body': '逐篇授权'},
        otherShareCodes: [low.shareCode],
      );
      expect(await store.listRecords(low), hasLength(1));
      await store.setRecordAccess(hidden, index);
      expect(await store.listRecords(low), isEmpty);
      await store.setRecordAccess(
        hidden,
        index,
        otherShareCodes: [low.shareCode],
        includeSelf: false,
      );
      expect(await store.listRecords(hidden), isEmpty);
      expect(await store.listRecords(low), hasLength(1));
      final backup = File('${dir.path}/backup.spaces-backup');
      await store.exportEncryptedBackup(backup, '独立备份长口令-ABC12345');
      await store.restoreEncryptedBackup(
        backup,
        '独立备份长口令-ABC12345',
        lowPassword,
      );
      final reopened = (await store.open(lowPassword))!;
      expect(await store.listRecords(reopened), hasLength(1));
      low.dispose();
      hidden.dispose();
      reopened.dispose();
    },
  );
}
