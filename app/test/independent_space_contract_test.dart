import 'dart:convert';
import 'dart:io';

import 'package:app/core/deniable_store.dart';
import 'package:app/core/holiday_ics.dart';
import 'package:app/core/independent_vault.dart';
import 'package:app/core/recovery_policy.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

// Valid contracts retained from the frozen pre-refactor test sources.
// Creation uses cards and equal independent partitions; no legacy fixture is read.
void main() {
  const a = 'space-contract-first-password-123456';
  const b = 'space-contract-second-password-123456';
  const c = 'space-contract-third-password-123456';
  const next = 'space-contract-replacement-password-123456';
  const backupSecret = 'space-contract-backup-password-123456';
  late Directory directory;
  late DeniableStore store;

  late SpaceSession first;
  final sessions = <SpaceSession>[];
  Future<SpaceSession> open(String password) async {
    final value = (await store.open(password))!;
    sessions.add(value);
    return value;
  }

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('space_contracts_');
    store = DeniableStore(
      File('${directory.path}/test.spaces'),
      memoryPower: 12,
      spaceSlots: 4,
      recordSlots: 16,
      spaceBytes: 8192,
      recordBytes: 8192,
    );
    await store.initialize(
      creationPassword: 'synthetic-creation-credential-v5',
      initialPassword: a,
      initialName: '第一独立空间',
    );
    first = await open(a);
  });
  tearDown(() async {
    for (final session in sessions) {
      session.dispose();
    }
    sessions.clear();
    final temp = await Directory.systemTemp.resolveSymbolicLinks();
    final actual = Directory(await directory.resolveSymbolicLinks());
    if (await actual.parent.resolveSymbolicLinks() != temp ||
        !actual.path
            .split(Platform.pathSeparator)
            .last
            .startsWith('space_contracts_')) {
      throw StateError('fixture cleanup escaped its temporary parent');
    }
    await actual.delete(recursive: true);
  });

  test('known passwords open only their space; names stay encrypted and capacity stays fixed', () async {
    final size = await store.file.length();
    await store.createSpace('synthetic-creation-credential-v5', b, '第二独立空间');
    final second = await open(b);
    expect(first.name, '第一独立空间');
    expect(second.name, '第二独立空间');
    expect(first.remainingRecordCapacity, second.remainingRecordCapacity);
    expect(await store.file.length(), size);
    expect(await store.open('unknown-password-123456789'), isNull);
    final decoded = utf8.decode(
      await store.file.readAsBytes(),
      allowMalformed: true,
    );
    for (final plain in ['第一独立空间', '第二独立空间', a, b]) {
      expect(decoded, isNot(contains(plain)));
    }
  });

  test('grant recipients cannot edit; excluding the owner relinquishes reading and management', () async {
    await store.createSpace('synthetic-creation-credential-v5', b, '收件人');
    final second = await open(b);
    final index = await store.createRecord(first, {'body': 'first'});
    expect(await store.listRecords(second), isEmpty);
    await store.updateRecord(first, index, {'body': 'updated'});
    await store.setRecordAccess(
      first,
      index,
      otherShareCodes: [second.shareCode],
    );
    expect((await store.listRecords(second)).single.content['body'], 'updated');
    final before = await store.file.readAsBytes();
    await expectLater(
      store.updateRecord(second, index, {'body': 'intrusion'}),
      throwsA(isA<VaultException>()),
    );
    expect(await store.file.readAsBytes(), before);
    await store.setRecordAccess(first, index);
    expect(await store.listRecords(second), isEmpty);
    await store.setRecordAccess(
      first,
      index,
      otherShareCodes: [second.shareCode],
      includeSelf: false,
    );
    expect(await store.listRecords(first), isEmpty);
    expect((await store.listRecords(second)).single.content['body'], 'updated');
    expect(first.canManage(index), isFalse);
    final excluded = await store.file.readAsBytes();
    await expectLater(
      store.setRecordAccess(first, index),
      throwsA(isA<VaultException>()),
    );
    expect(await store.file.readAsBytes(), excluded);
  });

  test(
    'empty-password records survive reopening and stay outside private views',
    () async {
      final public = await open('');
      await store.createRecord(public, {'title': '日常公开内容'});
      public.dispose();
      expect(
        (await store.listRecords(await open(''))).single.content['title'],
        '日常公开内容',
      );
      expect(await store.listRecords(first), isEmpty);
    },
  );

  test(
    'a stale session cannot allocate a record after another login saved',
    () async {
      final stale = await open(a);
      await store.createRecord(first, {'title': '先保存'});
      final before = await store.file.readAsBytes();
      await expectLater(
        store.createRecord(stale, {'title': '过期新增'}),
        throwsA(isA<VaultException>()),
      );
      expect(await store.file.readAsBytes(), before);
      expect(
        (await store.listRecords(await open(a))).single.content['title'],
        '先保存',
      );
    },
  );

  test('password collision is rejected and changing one password preserves another space', () async {
    await store.createSpace('synthetic-creation-credential-v5', b, '另一个空间');
    final second = await open(b);
    await store.createRecord(first, {'title': '改密后保留'});
    await store.createRecord(second, {'title': '其他空间保留'});
    final before = await store.file.readAsBytes();
    await expectLater(
      store.changePassword(first, b),
      throwsA(isA<VaultException>()),
    );
    expect(await store.file.readAsBytes(), before);
    await store.changePassword(first, next);
    expect(await store.open(a), isNull);
    expect(
      (await store.listRecords(await open(next))).single.content['title'],
      '改密后保留',
    );
    expect((await store.listRecords(second)).single.content['title'], '其他空间保留');
    expect(
      (await store.listRecords(await open(b))).single.content['title'],
      '其他空间保留',
    );
  });

  test('deleting a shared record removes all current grants and returns the owned capacity', () async {
    await store.createSpace('synthetic-creation-credential-v5', b, '收件人');
    final second = await open(b);
    final capacity = first.remainingRecordCapacity;
    final index = await store.createRecord(
      first,
      {'title': '共享待删除'},
      otherShareCodes: [second.shareCode],
    );
    expect(await store.listRecords(second), hasLength(1));
    await store.deleteRecord(first, index);
    expect(await store.listRecords(first), isEmpty);
    expect(await store.listRecords(second), isEmpty);
    expect(first.remainingRecordCapacity, capacity);
    expect((await open(a)).remainingRecordCapacity, capacity);
  });

  test('three peer spaces have no creator privilege and see only their explicit grants', () async {
    await store.createSpace('synthetic-creation-credential-v5', b, '同级一');
    await store.createSpace('synthetic-creation-credential-v5', c, '同级二');
    final second = await open(b), third = await open(c);
    await store.createRecord(second, {'title': '仅同级一'});
    await store.createRecord(third, {'title': '仅同级二'});
    expect(await store.listRecords(first), isEmpty);
    expect((await store.listRecords(second)).single.content['title'], '仅同级一');
    expect((await store.listRecords(third)).single.content['title'], '仅同级二');
    await store.createRecord(
      second,
      {'title': '明确给第一空间'},
      otherShareCodes: [first.shareCode],
    );
    expect((await store.listRecords(first)).single.content['title'], '明确给第一空间');
    expect((await store.listRecords(third)).single.content['title'], '仅同级二');
  });

  test('whole backup validates both credentials and every block before restoring all spaces', () async {
    await store.createSpace('synthetic-creation-credential-v5', b, '第二空间');
    final second = await open(b);
    final index = await store.createRecord(first, {'title': '备份时内容'});
    await store.createRecord(second, {'title': '第二空间内容'});
    final backup = File('${directory.path}/archive.backup');
    await store.exportEncryptedBackup(backup, backupSecret);
    expect(
      utf8.decode(await backup.readAsBytes(), allowMalformed: true),
      isNot(contains('备份时内容')),
    );
    await store.updateRecord(first, index, {'title': '备份之后'});
    final current = await store.file.readAsBytes();
    for (final credentials in [
      ('wrong-backup-password', a),
      (backupSecret, 'wrong-space-password'),
      (backupSecret, ''),
    ]) {
      await expectLater(
        store.restoreEncryptedBackup(backup, credentials.$1, credentials.$2),
        throwsA(isA<VaultException>()),
      );
      expect(await store.file.readAsBytes(), current);
    }
    final damaged = File('${directory.path}/damaged.backup');
    final bytes = await backup.readAsBytes();
    bytes[bytes.length - 1] ^= 1;
    await damaged.writeAsBytes(bytes, flush: true);
    await expectLater(
      store.restoreEncryptedBackup(damaged, backupSecret, a),
      throwsA(isA<VaultException>()),
    );
    expect(await store.file.readAsBytes(), current);
    await store.restoreEncryptedBackup(backup, backupSecret, a);
    expect(
      (await store.listRecords(await open(a))).single.content['title'],
      '备份时内容',
    );
    expect(
      (await store.listRecords(await open(b))).single.content['title'],
      '第二空间内容',
    );
    await expectLater(
      store.createRecord(first, {'title': '旧会话'}),
      throwsA(isA<VaultException>()),
    );
  });

  test('space names, idle settings and calendars remain independent across creation, lock and reopen', () async {
    final vault = IndependentVault(
      store,
      recoveryPolicy: RecoveryPolicy.available,
    );
    addTearDown(vault.lock);
    await vault.enterFree();
    await vault.renameSpace('公开档案');
    await vault.setIdleMinutes(1);
    await vault.setHolidayCalendarIds([7]);
    await vault.importHolidays([
      ImportedHoliday(date: DateTime(2026, 10, 9), title: '公共节日', yearly: true),
    ]);
    await store.createSpace('synthetic-creation-credential-v5', b, '新独立空间');
    expect((await vault.importedHolidays()).single.title, '公共节日');
    await vault.unlock(a);
    expect(vault.idleMinutes, 5);
    expect(vault.holidayCalendarIds, isEmpty);
    expect(await vault.importedHolidays(), isEmpty);
    await vault.renameSpace('私密档案');
    await vault.setIdleMinutes(15);
    await vault.setHolidayCalendarIds([42]);
    await vault.importHolidays([
      ImportedHoliday(
        date: DateTime(2026, 10, 10),
        title: '私密纪念日',
        yearly: true,
      ),
    ]);
    final before = await store.file.readAsBytes();
    await expectLater(vault.setIdleMinutes(0), throwsA(isA<VaultException>()));
    expect(await store.file.readAsBytes(), before);
    expect(utf8.decode(before, allowMalformed: true), isNot(contains('私密纪念日')));
    vault.lock();
    await expectLater(vault.importedHolidays(), throwsA(isA<VaultException>()));
    final reopened = vault.reopen();
    addTearDown(reopened.lock);
    await reopened.enterFree();
    expect(reopened.spaceName, '公开档案');
    expect(reopened.idleMinutes, 1);
    expect(reopened.holidayCalendarIds, [7]);
    expect((await reopened.importedHolidays()).single.title, '公共节日');
    await reopened.unlock(a);
    expect(reopened.spaceName, '私密档案');
    expect(reopened.idleMinutes, 15);
    expect(reopened.holidayCalendarIds, [42]);
    expect((await reopened.importedHolidays()).single.title, '私密纪念日');
    await reopened.unlock(b);
    expect(reopened.spaceName, '新独立空间');
    expect(reopened.idleMinutes, 5);
    expect(reopened.holidayCalendarIds, isEmpty);
    expect(await reopened.importedHolidays(), isEmpty);
  });
}
