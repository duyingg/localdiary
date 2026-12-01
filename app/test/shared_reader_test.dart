import 'dart:io';

import 'package:app/core/deniable_store.dart';
import 'package:app/core/independent_vault.dart';
import 'package:app/core/recovery_policy.dart';
import 'package:app/core/diary_entry.dart';
import 'package:app/ui/home_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/image_fixtures.dart';

Future<void> frames(WidgetTester tester, {Finder? until}) async {
  for (var i = 0; i < (until == null ? 50 : 500); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    expect(tester.takeException(), isNull);
    if (until != null && until.evaluate().isNotEmpty) return;
  }
  expect(tester.takeException(), isNull);
}

void main() {
  testWidgets(
    'shared mobile reader scrolls and refreshes verified author in place',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      late Directory dir;
      late IndependentVault reader;
      late String authorCode;
      await tester.runAsync(() async {
        dir = await Directory.systemTemp.createTemp('shared_reader_');
        final store = DeniableStore(
          File('${dir.path}/diary.spaces'),
          memoryPower: 12,

          spaceSlots: 4,
          recordSlots: 16,
          spaceBytes: 8192,
          recordBytes: 8192,
        );

        await store.initialize(
          creationPassword: 'synthetic-creation-credential-v5',
          initialPassword: '来源独立口令-123456789012',
        );
        await store.createSpace(
          'synthetic-creation-credential-v5',
          '收件独立口令-123456789012',
          '收件人',
        );
        final author = IndependentVault(
          store,
          recoveryPolicy: RecoveryPolicy.available,
        );
        reader = IndependentVault(
          store,
          recoveryPolicy: RecoveryPolicy.available,
        );
        await reader.load();
        await author.unlock('来源独立口令-123456789012');
        await reader.unlock('收件独立口令-123456789012');
        authorCode = await author.myAuthorCode;
        await author.putEntry(
          DiaryEntry(
            id: 'shared',

            type: '备忘录',
            title: '共享清单',
            body: '- [ ] 只读事项',
            tags: '',
            date: '2026-10-13',
            pinned: false,
            images: [photoFixture()],
          ),
        );
        await author.setAccess('shared', [reader.shareCode], true);
        await store.createRecord(
          author.session!,
          {'_diaryChunks': 1, 'document': null},
          otherShareCodes: [reader.shareCode],
        );
        author.lock();
      });
      addTearDown(() async {
        reader.lock();
        await dir.delete(recursive: true);
      });
      await tester.pumpWidget(
        MaterialApp(home: HomePage(initialVault: reader)),
      );
      await frames(tester);
      expect(find.text('部分共享内容异常或已不可读，异常内容已隐藏。'), findsOneWidget);
      await tester.tap(find.text('查看与处理'));
      await tester.pumpAndSettle();
      expect(find.text('一篇共享记录格式无效，已隐藏。'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.tap(find.text('共享清单').first);
      await frames(tester, until: find.byType(RawImage));
      expect(tester.widget<RawImage>(find.byType(RawImage)).image!.width, 2);
      expect(tester.takeException(), isNull);
      expect(find.text('共享记录的来源尚未核对'), findsOneWidget);
      final checkbox = tester.widget<CheckboxListTile>(
        find.byType(CheckboxListTile),
      );
      expect(checkbox.onChanged, isNull);
      await tester.tap(find.text('核对'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), authorCode);
      await tester.tap(find.text('继续'));
      await frames(tester, until: find.text('来源身份已核对'));
      expect(find.text('来源身份已核对'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
