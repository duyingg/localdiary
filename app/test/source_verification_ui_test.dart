import 'package:app/core/diary_entry.dart';
import 'package:app/core/series_document.dart';
import 'package:app/ui/home_page.dart';
import 'package:app/ui/shared_record_reader.dart';
import 'package:app/ui/widgets/record_detail.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'home_user_flows_test.dart' as flow;
import 'support/commit_fixture.dart';
import 'support/receipt_fixture.dart';

DiaryEntry displayed(String body, {bool series = false}) => series
    ? DiaryEntry.fromJson({
        ...commitEntry(body).toJson(),
        'title': '共享连载',
        'type': '连载',
        'body': SeriesDocument(
          synopsis: body,
          chapters: const [],
          startedAt: '2026-11-13T00:00:00',
        ).encode(),
      })
    : commitEntry(body);

Future<ReceiptFixture> show(
  WidgetTester tester, {
  bool series = false,
  bool wide = false,
}) async {
  tester.view.physicalSize = Size(wide ? 1300 : 390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final f = (await tester.runAsync(
    () => ReceiptFixture.create(verify: false),
  ))!;
  if (series) {
    await tester.runAsync(
      () => f.source.vault.putEntry(displayed('original', series: true)),
    );
  }
  addTearDown(() async {
    f.source.io.afterReplace = null;
    f.source.store.failReads = false;
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(f.dispose);
  });
  await tester.pumpWidget(MaterialApp(home: HomePage(initialVault: f.reader)));
  await flow.until(
    tester,
    () => find
        .byType(wide ? NavigationRail : NavigationBar)
        .evaluate()
        .isNotEmpty,
  );
  if (series) await flow.tap(tester, find.text('连载').last);
  if (!wide) {
    await flow.tap(tester, find.text(series ? '共享连载' : '原始标题').first);
    expect(find.byType(SharedRecordReader), findsOneWidget);
  }
  return f;
}

Future<void> submit(WidgetTester tester, ReceiptFixture f) async {
  final code = (await tester.runAsync(() => f.source.vault.myAuthorCode))!;
  await tester.enterText(find.byType(TextField), code);
  await tester.tap(find.text('继续'));
}

void main() {
  for (final series in [false, true]) {
    testWidgets(
      '${series ? 'series' : 'record'} reader never attaches new-version trust to old displayed content',
      (tester) async {
        final f = await show(tester, series: series);
        await flow.tap(tester, find.text('核对'));
        await flow.readWhilePumping(
          tester,
          () => f.source.vault.putEntry(
            displayed('changed while confirming', series: series),
          ),
        );
        final before = await tester.runAsync(f.source.store.file.readAsBytes);
        await submit(tester, f);
        await flow.until(
          tester,
          () => find.textContaining('记录内容或来源状态已变化').evaluate().isNotEmpty,
        );
        expect(find.text('来源身份已核对'), findsNothing);
        expect(find.text('original'), findsNothing);
        expect(f.reader.receivedRecords.records, isEmpty);
        expect(await tester.runAsync(f.source.store.file.readAsBytes), before);
        await tester.pageBack();
        await tester.pumpAndSettle();
        await flow.tap(tester, find.text(series ? '共享连载' : '原始标题').first);
        expect(find.text('changed while confirming'), findsOneWidget);
        await flow.tap(tester, find.text('核对'));
        await submit(tester, f);
        await flow.until(
          tester,
          () => find.text('来源身份已核对').evaluate().isNotEmpty,
        );
        expect(f.reader.receivedRecords.records, hasLength(1));
        expect(find.text('changed while confirming'), findsOneWidget);
      },
    );
  }

  testWidgets(
    'desktop verification freezes its version before the prompt even when content is identical',
    (tester) async {
      final f = await show(tester, wide: true);
      expect(find.byType(SharedRecordReader), findsNothing);
      await flow.tap(tester, find.text('核对'));
      await flow.readWhilePumping(
        tester,
        () => f.source.vault.setAccess('record', [f.reader.shareCode], true),
      );
      final before = await tester.runAsync(f.source.store.file.readAsBytes);
      await submit(tester, f);
      await flow.until(
        tester,
        () => find.text('记录内容或权限已变化，请重新读取后再操作。').evaluate().isNotEmpty,
      );
      expect(f.reader.receivedRecords.records, isEmpty);
      expect(find.text('来源身份已核对'), findsNothing);
      expect(await tester.runAsync(f.source.store.file.readAsBytes), before);
    },
  );

  testWidgets(
    'saved verification with failed refresh offers read-only retry without replaying trust',
    (tester) async {
      final f = await show(tester);
      final writes = f.source.io.replacements;
      f.source.io.afterReplace = () async {
        f.source.store.failReads = true;
      };
      await flow.tap(tester, find.text('核对'));
      await submit(tester, f);
      await flow.until(
        tester,
        () => find.textContaining('来源核对已保存，当前记录待重新读取').evaluate().isNotEmpty,
      );
      expect(f.source.io.replacements, writes + 1);
      expect(find.text('核对'), findsNothing);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('更改已保存，列表待刷新'), findsOneWidget);
      f.source.store.failReads = false;
      await tester.tap(find.text('重新读取'));
      await flow.until(
        tester,
        () => find.byType(NavigationBar).evaluate().isNotEmpty,
      );
      await flow.tap(tester, find.text('原始标题').first);
      expect(find.text('来源身份已核对'), findsOneWidget);
      expect(f.source.io.replacements, writes + 1);
    },
  );

  testWidgets('reader disposal makes its retained verify button inert', (
    tester,
  ) async {
    final f = await show(tester);
    final verify = tester
        .widget<RecordDetail>(find.byType(RecordDetail))
        .onVerify!;
    await tester.pageBack();
    await tester.pumpAndSettle();
    final before = await tester.runAsync(f.source.store.file.readAsBytes);
    verify();
    await tester.pumpAndSettle();
    expect(find.text('核对共享记录来源'), findsNothing);
    expect(await tester.runAsync(f.source.store.file.readAsBytes), before);
  });

  testWidgets(
    'duplicate verify buttons open one prompt and locking suppresses late submission',
    (tester) async {
      final f = await show(tester);
      final verify = tester
          .widget<RecordDetail>(find.byType(RecordDetail))
          .onVerify!;
      verify();
      verify();
      await tester.pumpAndSettle();
      expect(find.text('核对共享记录来源'), findsOneWidget);
      final code = (await tester.runAsync(() => f.source.vault.myAuthorCode))!;
      await tester.enterText(find.byType(TextField), code);
      final oldSubmit = tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '继续'))
          .onPressed!;
      final before = await tester.runAsync(f.source.store.file.readAsBytes);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await flow.until(
        tester,
        () =>
            f.reader.isFree && find.byType(NavigationBar).evaluate().isNotEmpty,
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      oldSubmit();
      await tester.pumpAndSettle();
      expect(find.byType(SharedRecordReader), findsNothing);
      expect(await tester.runAsync(f.source.store.file.readAsBytes), before);
    },
  );
}
