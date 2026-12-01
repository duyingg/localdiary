import 'dart:async';
import 'dart:io';

import 'package:app/core/deniable_store.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fault_archive_io.dart';

void main() {
  late Directory dir;
  late DeniableStore store;
  late SpaceSession space;
  late FaultIO io;

  late int record;
  const password = 'transaction-private-password-123456';
  const otherPassword = 'another-private-password-789012';
  DeniableStore at(File file, {FaultIO? fault}) => DeniableStore(
    file,
    memoryPower: 12,
    spaceSlots: 4,
    recordSlots: 16,
    spaceBytes: 8192,
    recordBytes: 8192,
    fileIO: fault ?? FaultIO(),
  );
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('store_transactions_');
    io = FaultIO();
    store = at(File('${dir.path}/test.spaces'), fault: io);
    await store.initialize(
      creationPassword: 'synthetic-creation-credential-v5',
      initialPassword: password,
    );
    space = (await store.open(password))!;
    record = await store.createRecord(space, {'text': 'original'});
    io.writes = 0;
  });
  tearDown(() async {
    space.dispose();
    await dir.delete(recursive: true);
  });

  for (final stage in ['copy', 'write', 'flush', 'replace']) {
    test(
      '$stage failure leaves file, allocation and managed records unchanged',
      () async {
        final before = await store.file.readAsBytes();
        final quota = space.remainingRecordCapacity;
        io.fail = stage;
        await expectLater(
          store.replaceRecords(
            space,
            [record],
            [
              {'text': 'changed'},
              {'text': 'added'},
            ],
          ),
          throwsA(isA<FileSystemException>()),
        );
        expect(await store.file.readAsBytes(), before);
        expect(space.remainingRecordCapacity, quota);
        expect(space.canManage(record), isTrue);
        expect(
          (await store.listRecords(space)).single.content['text'],
          'original',
        );
        expect(
          (await dir.list().toList()).where((f) => f.path.endsWith('.tmp')),
          isEmpty,
        );
        io.fail = null;
        await store.updateRecord(space, record, {'text': 'retry'});
        expect(
          (await store.listRecords(space)).single.content['text'],
          'retry',
        );
      },
    );
  }
  test(
    'metadata is published only after successful file replacement',
    () async {
      final flushed = Completer<void>();
      final release = Completer<void>();
      final originalName = space.name;
      io.onFlush = () async {
        flushed.complete();
        await release.future;
      };
      final saving = store.rename(space, '新空间名');
      await flushed.future;
      expect(space.name, originalName);
      release.complete();
      await saving;
      expect(space.name, '新空间名');
      final reopened = (await store.open(password))!;
      expect(reopened.name, '新空间名');
      reopened.dispose();
    },
  );
  test(
    'disposing a session after flush cancels rename and preserves old file',
    () async {
      final before = await store.file.readAsBytes();
      io.onFlush = () async {
        space.dispose();
      };
      await expectLater(
        store.updateRecord(space, record, {'text': 'must not commit'}),
        throwsA(isA<VaultException>()),
      );
      expect(await store.file.readAsBytes(), before);
      io.onFlush = null;
      space = (await store.open(password))!;
      expect(
        (await store.listRecords(space)).single.content['text'],
        'original',
      );
    },
  );
  test(
    'stale sessions cannot read mixed metadata or overwrite newer edits',
    () async {
      final stale = (await store.open(password))!;
      await store.updateRecord(space, record, {'text': 'newest'});
      await expectLater(
        store.listRecords(stale),
        throwsA(isA<VaultException>()),
      );
      await expectLater(
        store.updateRecord(stale, record, {'text': 'stale'}),
        throwsA(isA<VaultException>()),
      );
      await expectLater(
        store.rename(stale, '过期改名'),
        throwsA(isA<VaultException>()),
      );
      expect((await store.listRecords(space)).single.content['text'], 'newest');
      stale.dispose();
    },
  );
  test(
    'independent instances preserve concurrent updates to different spaces',
    () async {
      await store.createSpace(
        'synthetic-creation-credential-v5',
        otherPassword,
        '另一空间',
      );
      final secondStore = at(File('${dir.path}/./test.spaces'));
      final second = (await secondStore.open(otherPassword))!;
      await Future.wait([
        store.updateRecord(space, record, {'text': 'first changed'}),
        secondStore.createRecord(second, {'text': 'second changed'}),
      ]);
      expect(
        (await store.listRecords(space)).single.content['text'],
        'first changed',
      );
      expect(
        (await secondStore.listRecords(second)).single.content['text'],
        'second changed',
      );
      second.dispose();
    },
  );
  test(
    'wrong store cannot use a foreign session even with the same layout',
    () async {
      final other = at(File('${dir.path}/other.spaces'));
      await other.initialize(
        creationPassword: 'synthetic-creation-credential-v5',
        initialPassword: password,
      );
      final before = await other.file.readAsBytes();
      await expectLater(
        other.listRecords(space),
        throwsA(isA<VaultException>()),
      );
      await expectLater(
        other.updateRecord(space, record, {'text': 'wrong archive'}),
        throwsA(isA<VaultException>()),
      );
      expect(await other.file.readAsBytes(), before);
    },
  );
  test(
    'failed password change preserves both disk password and active key',
    () async {
      io.fail = 'replace';
      await expectLater(
        store.changePassword(space, otherPassword),
        throwsA(isA<FileSystemException>()),
      );
      expect(await store.open(otherPassword), isNull);
      final original = (await store.open(password))!;
      original.dispose();
      expect(
        (await store.listRecords(space)).single.content['text'],
        'original',
      );
      io.fail = null;
      await store.changePassword(space, otherPassword);
      expect(await store.open(password), isNull);
      expect(
        (await store.listRecords(space)).single.content['text'],
        'original',
      );
    },
  );
  test('restore cancellation at staging preserves current file and cleans validation files', () async {
    final backup = File('${dir.path}/backup.enc');
    await store.exportEncryptedBackup(backup, otherPassword);
    await store.updateRecord(space, record, {'text': 'current'});
    final before = await store.file.readAsBytes();
    var current = true;
    io.onFlush = () async {
      current = false;
    };
    await expectLater(
      store.restoreEncryptedBackup(
        backup,
        otherPassword,
        password,
        ensureCurrent: () {
          if (!current) throw VaultException('cancelled');
        },
      ),
      throwsA(isA<VaultException>()),
    );
    expect(await store.file.readAsBytes(), before);
    expect(
      (await dir.list().toList()).where(
        (f) =>
            f.path.endsWith('.check') ||
            f.path.endsWith('.check.lock') ||
            f.path.endsWith('.tmp'),
      ),
      isEmpty,
    );
  });
}
