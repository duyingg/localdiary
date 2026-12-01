import 'dart:convert';
import 'dart:io';

import 'package:app/core/deniable_store.dart';
import 'package:app/core/independent_vault.dart';
import 'package:app/core/runtime_paths.dart';
import 'package:app/core/recovery_policy.dart';
import 'package:app/core/recovery_card.dart';
import 'package:app/core/diary_entry.dart';
import 'package:app/core/vault_exception.dart';
import 'package:app/core/holiday_ics.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/image_fixtures.dart';
import 'support/visible_package_fixture.dart';

void main() {
  late Directory dir;
  late DeniableStore store;
  late IndependentVault first;
  late IndependentVault second;
  const a = '第一独立空间测试长密码-A123456';
  const b = '第二独立空间测试长密码-B789012';
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('independent_adapter_');
    store = DeniableStore(
      File('${dir.path}/diary.spaces'),

      memoryPower: 12,
      spaceSlots: 8,
      recordSlots: 64,
      spaceBytes: 8192,
      recordBytes: 8192,
    );

    await store.initialize(
      creationPassword: 'synthetic-creation-credential-v5',
      initialPassword: a,
    );
    await store.createSpace('synthetic-creation-credential-v5', b, '另一个空间');
    first = IndependentVault(store, recoveryPolicy: RecoveryPolicy.available);
    second = IndependentVault(store, recoveryPolicy: RecoveryPolicy.available);
    await first.load();
    await second.load();
    await first.unlock(a);
    await second.unlock(b);
    await first.listEntries();
    await second.listEntries();
  });
  tearDown(() async {
    first.lock();
    second.lock();
    await dir.delete(recursive: true);
  });
  DiaryEntry entry(
    String id, {
    String body = '正文',
    List<DiaryImage> images = const [],
  }) => DiaryEntry(
    id: id,

    type: '日记',
    title: '标题',
    body: body,
    tags: '标签',
    date: '2026-10-12',
    pinned: false,
    images: images,
  );

  test(
    'initial creation includes private space and permanent public space',
    () async {
      expect(first.isFree, isFalse);
      final public = (await store.open(''))!;
      final before = await store.file.readAsBytes();
      await expectLater(
        store.changePassword(public, '不能改变免密码空间的密码-123456'),
        throwsA(isA<VaultException>()),
      );
      expect(await store.file.readAsBytes(), before);
      public.dispose();
      await first.enterFree();
      expect(first.isFree, isTrue);
      await expectLater(
        first.changeOwnPassword('', a),
        throwsA(isA<VaultException>()),
      );
      final reopened = (await store.open(''))!;
      reopened.dispose();
    },
  );

  test(
    'unrecoverable program mode rejects card creation and recovery',
    () async {
      final strict = IndependentVault(
        store,
        recoveryPolicy: RecoveryPolicy.unavailable,
      );
      await strict.load();
      await strict.unlock(a);
      await expectLater(
        strict.createRecoveryCard(
          RecoverySetup(
            ownPassword: a,
            questions: RecoveryQuestions('问题一', '问题二'),
            proof: RecoveryProof(
              sourcePassword: b,
              firstAnswer: '独立长答案A-1234567890',
              secondAnswer: '独立长答案B-1234567890',
            ),
          ),
        ),
        throwsA(isA<VaultException>()),
      );
      await expectLater(
        strict.recoverWithCard(
          RecoveryCard.encrypted(
            RecoveryQuestions('问题一', '问题二'),
            List.filled(44, 0),
          ),
          RecoveryProof(
            sourcePassword: b,
            firstAnswer: '答案一',
            secondAnswer: '答案二',
          ),
          'recovered-target-password-456',
        ),
        throwsA(isA<VaultException>()),
      );
      strict.lock();
    },
  );

  test('multipart image survives edit, grants, revoke, trash and oversize rollback', () async {
    final image = DiaryImage(
      id: 'image',
      mimeType: 'image/png',
      data: base64Encode(pngFixture(width: 64, height: 64, level: 0)),
    );
    expect(base64Decode(image.data).length, greaterThan(12000));
    await first.putEntry(entry('large', images: [image]));
    expect((await first.listEntries()).single.images.single.data, image.data);
    expect(await second.listEntries(), isEmpty);
    await first.setAccess('large', [second.shareCode], true);
    expect((await second.listEntries()).single.images.single.data, image.data);
    await expectLater(
      second.putEntry(entry('large', body: '非法替换')),
      throwsA(isA<VaultException>()),
    );
    final before = await store.file.readAsBytes();
    await expectLater(
      first.putEntry(entry('large', body: '超' * 100000)),
      throwsA(isA<VaultException>()),
    );
    expect(await store.file.readAsBytes(), before);
    await first.setAccess('large', [], true);
    expect(await second.listEntries(), isEmpty);
    await first.deleteEntry('large');
    expect(await first.listEntries(), isEmpty);
    expect(
      (await first.listEntries(trash: true)).single.images.single.data,
      image.data,
    );
    await first.restoreEntry('large');
    await first.purgeEntry('large');
    expect(await first.listEntries(), isEmpty);
    expect(first.session!.remainingRecordCapacity, 8);
  });

  test('rapid saves serialize; private preferences and calendar do not cross spaces', () async {
    await Future.wait([
      first.putEntry(entry('same', body: '初稿')),
      first.putEntry(entry('same', body: '末稿')),
    ]);
    expect((await first.listEntries()).single.body, '末稿');
    await first.setDarkAppearance(true);
    await first.setHolidayCalendarIds([7]);
    await first.importHolidays([
      ImportedHoliday(date: DateTime(2026, 10, 12), title: '纪念日', yearly: true),
    ]);
    expect(second.darkAppearance, isFalse);
    expect(second.holidayCalendarIds, isEmpty);
    expect(await second.importedHolidays(), isEmpty);
    await first.enterFree();
    await first.unlock(a);
    expect(first.darkAppearance, isTrue);
    expect(first.holidayCalendarIds, [7]);
    expect((await first.importedHolidays()).single.title, '纪念日');
  });

  test(
    'low-order sharing codes cannot leak a predictable record key',
    () async {
      await first.putEntry(entry('protected'));
      final before = await store.file.readAsBytes();
      for (final point in [
        List<int>.filled(32, 0),
        [1, ...List<int>.filled(31, 0)],
      ]) {
        await expectLater(
          first.setAccess('protected', [
            base64UrlEncode(point).replaceAll('=', ''),
          ], true),
          throwsA(isA<VaultException>()),
        );
        expect(await store.file.readAsBytes(), before);
      }
      expect((await first.listEntries()).single.body, '正文');
      expect(await second.listEntries(), isEmpty);
    },
  );

  test(
    'lock cancels an in-flight unlock instead of resurrecting the session',
    () async {
      final opening = first.unlock(a);
      first.lock();
      await expectLater(opening, throwsA(isA<VaultException>()));
      expect(first.unlocked, isFalse);
    },
  );

  test('recovery requires activated capability and proof; reset and password change revoke it', () async {
    final proof = RecoveryProof(
      sourcePassword: b,
      firstAnswer: 'first-independent-answer-123456',
      secondAnswer: 'second-independent-answer-789012',
    );
    RecoverySetup setup(String password) => RecoverySetup(
      ownPassword: password,
      questions: RecoveryQuestions('问题一', '问题二'),
      proof: proof,
    );
    final card = await first.createRecoveryCard(setup(a));
    const next = 'recovered-target-password-456';
    await expectLater(
      first.recoverWithCard(card, proof, next),
      throwsA(isA<VaultException>()),
    );
    await first.activateRecoveryCard(card, proof);
    final wrong = RecoveryProof(
      sourcePassword: b,
      firstAnswer: 'wrong-independent-answer-123',
      secondAnswer: proof.secondAnswer,
    );
    await expectLater(
      first.recoverWithCard(card, wrong, next),
      throwsA(isA<VaultException>()),
    );
    await first.recoverWithCard(card, proof, next);
    expect(await store.open(a), isNull);
    await first.unlock(next);
    await expectLater(
      first.recoverWithCard(card, proof, 'another-new-password-456'),
      throwsA(isA<VaultException>()),
    );
    final renewed = await first.createRecoveryCard(setup(next));
    await first.activateRecoveryCard(renewed, proof);
    await first.changeOwnPassword(next, 'changed-target-password-789');
    await expectLater(
      first.recoverWithCard(renewed, proof, 'another-new-password-456'),
      throwsA(isA<VaultException>()),
    );
  });

  test('visible package and temporary files preserve content and use data-local D path', () async {
    final photo = photoFixture();
    await first.putEntry(entry('export', images: [photo]));
    final tmp = await RuntimePaths.createTemp(dir, 'backup_');
    expect(tmp.path.toLowerCase(), startsWith(dir.path.toLowerCase()));
    if (Platform.isWindows) expect(tmp.path.toLowerCase(), startsWith('d:'));
    final package = File('${tmp.path}/visible.package');
    await first.exportVisiblePackage(package, '独立资料包长密码-XYZ123456');
    expect(await second.importVisiblePackage(package, '独立资料包长密码-XYZ123456'), 1);
    expect((await second.listEntries()).single.body, '正文');
    expect((await second.listEntries()).single.images.single.data, photo.data);
  });

  test(
    'rejects obsolete plaintext packages without changing archive',
    () async {
      final before = await store.file.readAsBytes();
      final package = File('${dir.path}/obsolete.package');
      await package.writeAsString('{"entries": []}');
      await expectLater(
        first.importVisiblePackage(package, a),
        throwsA(isA<VaultException>()),
      );
      expect(await store.file.readAsBytes(), before);
    },
  );

  test('authenticated malformed package never partially imports its valid first record', () async {
    final before = await store.file.readAsBytes();
    final package = File('${dir.path}/malformed.package');
    final valid = entry('good').toJson();
    for (final secondRecord in [
      {...entry('bad').toJson()}..remove('mood'),
      {...entry('bad').toJson(), 'type': '连载', 'body': 'old plain text'},
      {...entry('bad').toJson(), 'date': '2026-02-31'},
      {
        ...entry('bad').toJson(),
        'images': [
          {'id': 'bad-png', 'mimeType': 'image/png', 'data': 'AA=='},
        ],
      },
      {
        ...entry('bad').toJson(),
        'images': [
          {...photoFixture().toJson(), 'mimeType': 'image/jpeg'},
        ],
      },
      valid,
    ]) {
      await package.writeAsBytes(
        await visibleFixture([valid, secondRecord], a),
      );
      await expectLater(
        first.importVisiblePackage(package, a),
        throwsA(isA<VaultException>()),
      );
      expect(await store.file.readAsBytes(), before);
      expect(await first.listEntries(), isEmpty);
    }
  });
}
