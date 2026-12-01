import 'package:app/core/diary_entry.dart';
import 'package:app/core/received_records.dart';
import 'package:app/core/space_metadata.dart';
import 'package:app/ui/app_theme.dart';
import 'package:app/ui/home_page.dart';
import 'package:app/ui/pages/received_records_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'home_user_flows_test.dart' as flow;
import 'received_records_controller_test.dart' show history;
import 'support/commit_fixture.dart';
import 'support/receipt_fixture.dart';

Future<ReceiptFixture> show(WidgetTester tester) async {
  tester.view.physicalSize = const Size(430, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final f = (await tester.runAsync(ReceiptFixture.create))!;
  addTearDown(() async {
    f.source.io.fail = null;
    f.source.io.afterReplace = null;
    f.source.store.failReads = false;
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(f.dispose);
    diaryThemeMode.value = ThemeMode.light;
  });
  await tester.pumpWidget(MaterialApp(home: HomePage(initialVault: f.reader)));
  await flow.until(
    tester,
    () => find.byType(NavigationBar).evaluate().isNotEmpty,
  );
  await flow.tap(tester, find.text('设置').last);
  await flow.tap(tester, find.text('高级设置'));
  await flow.tap(tester, find.text('共享接收记录'));
  expect(find.byType(ReceivedRecordsPage), findsOneWidget);
  return f;
}

Finder get report => find.byKey(const ValueKey('receipt-report'));

void main() {
  testWidgets(
    'newly read version during confirmation survives the old forget request',
    (tester) async {
      final f = await show(tester);
      final oldButton = tester
          .widget<TextButton>(find.widgetWithText(TextButton, '忘记'))
          .onPressed!;
      oldButton();
      await tester.pump();
      oldButton();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('忘记这篇记录的校验历史？'), findsOneWidget);
      final shown = f.reader.receivedRecords.records.single.receipt.version;
      await flow.readWhilePumping(tester, () async {
        await f.source.vault.putEntry(
          DiaryEntry.fromJson({
            ...commitEntry('new version').toJson(),
            'title': '更新后的共享标题',
          }),
        );
        await f.reader.listEntries();
      });
      final writes = f.source.io.replacements;
      await tester.tap(find.text('忘记校验历史'));
      await flow.until(
        tester,
        () =>
            report.evaluate().isNotEmpty &&
            tester.widget<Text>(report).data!.contains('已经变化'),
      );
      await flow.until(
        tester,
        () => find.text('更新后的共享标题').evaluate().isNotEmpty,
      );
      expect(f.source.io.replacements, writes);
      expect(
        f.reader.receivedRecords.records.single.receipt.version,
        greaterThan(shown),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('successful forget with failed read offers only a read retry', (
    tester,
  ) async {
    final f = await show(tester);
    final writes = f.source.io.replacements;
    f.source.io.afterReplace = () async => f.source.store.failReads = true;
    await tester.tap(find.text('忘记'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('忘记校验历史'));
    await flow.until(
      tester,
      () =>
          report.evaluate().isNotEmpty &&
          tester.widget<Text>(report).data!.contains('校验历史已忘记'),
    );
    expect(find.widgetWithText(TextButton, '忘记'), findsNothing);
    expect(f.source.io.replacements, writes + 1);
    expect(f.reader.receivedRecords.records, isEmpty);
    f.source.store.failReads = false;
    await tester.tap(find.text('重新读取').first);
    await flow.until(tester, () => find.text('尚未核对共享记录').evaluate().isNotEmpty);
    expect(f.source.io.replacements, writes + 1);
    expect(tester.widget<Text>(report).data, isNot(contains('失败')));
    expect(f.reader.isAuthorVerified('record'), isFalse);
    expect(
      (await flow.readWhilePumping(
        tester,
        f.source.vault.listEntries,
      )).single.body,
      'original',
    );
  });

  testWidgets(
    'locking closes receipt confirmation and rejects retained row callbacks',
    (tester) async {
      final f = await show(tester);
      final oldButton = tester
          .widget<TextButton>(find.widgetWithText(TextButton, '忘记'))
          .onPressed!;
      final bytes = await tester.runAsync(f.source.store.file.readAsBytes);
      final writes = f.source.io.replacements;
      oldButton();
      await tester.pump(const Duration(milliseconds: 400));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await flow.until(
        tester,
        () =>
            f.reader.isFree && find.byType(NavigationBar).evaluate().isNotEmpty,
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      oldButton();
      await tester.pumpAndSettle();
      expect(find.byType(ReceivedRecordsPage), findsNothing);
      expect(find.text('忘记这篇记录的校验历史？'), findsNothing);
      expect(f.source.io.replacements, writes);
      expect(await tester.runAsync(f.source.store.file.readAsBytes), bytes);
    },
  );

  testWidgets('leaving receipt page makes its retained action inert', (
    tester,
  ) async {
    final f = await show(tester);
    final oldButton = tester
        .widget<TextButton>(find.widgetWithText(TextButton, '忘记'))
        .onPressed!;
    final writes = f.source.io.replacements;
    await tester.pageBack();
    // Even during the pop transition, the route is no longer active.
    oldButton();
    await tester.pumpAndSettle();
    expect(find.text('忘记这篇记录的校验历史？'), findsNothing);
    expect(find.byType(ReceivedRecordsPage), findsNothing);
    expect(f.source.io.replacements, writes);
    expect(f.reader.receivedRecords.records, hasLength(1));
  });

  testWidgets(
    'long labels and warnings fit a narrow page at large text scale',
    (tester) async {
      tester.view.physicalSize = const Size(320, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final base = history().records.single.receipt;
      final data = ReceivedRecords(
        {
          'record': RecordReceipt(
            author: base.author,
            version: 1,
            hash: base.hash,
            label: '共享记录的较长名称' * 10,
          ),
        },
        ['此前核对的共享记录已不可读，可能被撤销、删除或损坏。' * 3],
      );
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.4)),
            child: child!,
          ),
          home: ReceivedRecordsPage(
            data: data,
            isCurrent: () => true,
            prepareForget: (_) => () async {},
            confirmForget: (_) async => false,
            read: ({required afterCommit}) async => data,
          ),
        ),
      );
      await tester.ensureVisible(find.text('忘记'));
      await tester.pumpAndSettle();
      expect(find.text(data.records.single.title), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
