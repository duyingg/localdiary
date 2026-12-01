import 'dart:async';
import 'dart:io';

import 'package:app/core/deniable_store.dart';
import 'package:app/core/diary_entry.dart';
import 'package:app/core/independent_vault.dart';
import 'package:app/core/recovery_policy.dart';
import 'package:app/ui/app_theme.dart';
import 'package:app/ui/home_page.dart';
import 'package:app/core/series_document.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// Migrated user scenarios from pending-test-migration/page_flows_test.dart.
// Fixtures use independent spaces; inheritance and legacy-format assertions
// have no equivalent in the current product and are not imported here.
Future<(Directory, IndependentVault)> fixture() async {
  final dir = await Directory.systemTemp.createTemp('home_flows_');
  final store = DeniableStore(
    File('${dir.path}/diary.spaces'),
    memoryPower: 12,
    spaceSlots: 4,
    recordSlots: 16,
    spaceBytes: 8192,
    recordBytes: 8192,
  );
  await store.initialize(creationPassword: 'synthetic-creation-credential-v5');
  final vault = IndependentVault(
    store,
    recoveryPolicy: RecoveryPolicy.available,
  );
  await vault.load();
  await vault.enterFree();
  return (dir, vault);
}

Future<void> until(WidgetTester tester, bool Function() ready) async {
  final elapsed = Stopwatch()..start();
  while (!ready() && elapsed.elapsed < const Duration(seconds: 10)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    expect(tester.takeException(), isNull);
  }
  expect(ready(), isTrue);
}

Future<void> tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

Future<T> readWhilePumping<T>(
  WidgetTester tester,
  Future<T> Function() read,
) async {
  T? result;
  Object? failure;
  StackTrace? stack;
  var done = false;
  // A queued read may wait on a write started in the widget's FakeAsync zone.
  // Keep pumping that zone while real filesystem work completes.
  await tester.runAsync(() async {
    unawaited(
      read().then(
        (value) {
          result = value;
          done = true;
        },
        onError: (Object error, StackTrace trace) {
          failure = error;
          stack = trace;
          done = true;
        },
      ),
    );
  });
  await until(tester, () => done);
  if (failure != null) Error.throwWithStackTrace(failure!, stack!);
  return result as T;
}

DiaryEntry entry(
  String id,
  String title, {
  String type = '便签',
  String body = '',
  DateTime? date,
}) => DiaryEntry(
  id: id,
  type: type,
  title: title,
  body: body,
  tags: '',
  date: (date ?? DateTime.now()).toIso8601String(),
  pinned: false,
);
Future<void> show(
  WidgetTester tester,
  IndependentVault vault, {
  Brightness brightness = Brightness.light,
  double scale = 1,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: diaryTheme(brightness),
      home: MediaQuery(
        data: MediaQueryData(
          size: tester.view.physicalSize / tester.view.devicePixelRatio,
          textScaler: TextScaler.linear(scale),
        ),
        child: HomePage(initialVault: vault),
      ),
    ),
  );
  await until(
    tester,
    () =>
        find.byType(NavigationBar).evaluate().isNotEmpty ||
        find.byType(NavigationRail).evaluate().isNotEmpty,
  );
}

void main() {
  late Directory directory;
  late IndependentVault vault;
  Future<void> prepare(WidgetTester tester) async {
    (directory, vault) = (await tester.runAsync(fixture))!;
    addTearDown(() async {
      vault.lock();
      await directory.delete(recursive: true);
    });
  }

  for (final layout in [
    (320.0, 1.4, Brightness.light),
    (430.0, 1.0, Brightness.light),
    (1100.0, 1.2, Brightness.dark),
  ]) {
    testWidgets(
      'all five pages fit ${layout.$1}px at scale ${layout.$2} in ${layout.$3}',
      (tester) async {
        tester.view.physicalSize = Size(layout.$1, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await prepare(tester);
        await show(tester, vault, brightness: layout.$3, scale: layout.$2);
        for (final label in ['待办', '连载', '日历', '设置', '记录']) {
          await tap(tester, find.text(label).last);
        }
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
  testWidgets('todo checkbox persists and empty search can clear its filter', (
    tester,
  ) async {
    await prepare(tester);
    await tester.runAsync(
      () => vault.putEntry(
        entry('todo', '周末准备', type: '备忘录', body: '- [ ] 整理房间'),
      ),
    );
    await show(tester, vault);
    await tap(tester, find.text('待办').last);
    await tap(tester, find.byType(Checkbox).first);
    final saved = await readWhilePumping(tester, () => vault.listEntries());
    expect(saved.single.body, '- [x] 整理房间');
    await tap(tester, find.text('记录').last);
    await tap(tester, find.byTooltip('搜索记录'));
    await tester.enterText(find.byType(TextField).first, '不存在的标题');
    await tester.pumpAndSettle();
    expect(find.text('周末准备'), findsNothing);
    await tap(tester, find.text('清除筛选'));
    expect(find.text('周末准备'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets('overdue todo remains actionable under the today filter', (
    tester,
  ) async {
    await prepare(tester);
    await tester.runAsync(
      () => vault.putEntry(
        entry(
          'overdue',
          '过期事项',
          type: '备忘录',
          date: DateTime.now().subtract(const Duration(days: 1)),
        ),
      ),
    );
    await show(tester, vault);
    await tap(tester, find.text('待办').last);
    expect(find.text('已逾期  1'), findsOneWidget);
    await tap(tester, find.text('今天').first);
    expect(find.text('过期事项'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets(
    'series chapter persists and deletion moves the series to trash',
    (tester) async {
      await prepare(tester);
      await tester.runAsync(
        () => vault.putEntry(
          entry(
            'series',
            '雾城来信',
            type: '连载',
            body: SeriesDocument(
              synopsis: '初稿',
              chapters: [],
              startedAt: '2026-11-12',
            ).encode(),
          ),
        ),
      );
      await show(tester, vault);
      await tap(tester, find.text('连载').last);
      await tap(tester, find.text('雾城来信'));
      await tap(tester, find.byType(FloatingActionButton));
      await tester.enterText(find.byType(TextField).first, '第一章');
      await tester.enterText(find.byType(TextField).last, '海边的信');
      await tap(tester, find.text('完成').last);
      await until(tester, () => find.byTooltip('连载操作').evaluate().isNotEmpty);
      final saved = await readWhilePumping(tester, () => vault.listEntries());
      expect(
        SeriesDocument.parse(saved.single.body).chapters.single.body,
        '海边的信',
      );
      await tap(tester, find.byTooltip('连载操作'));
      await tap(tester, find.text('删除连载'));
      await tap(tester, find.text('删除').last);
      final deleted = await readWhilePumping(
        tester,
        () => vault.listEntries(trash: true),
      );
      expect(deleted.single.title, '雾城来信');
      await until(
        tester,
        () => find.byType(NavigationBar).evaluate().isNotEmpty,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
  testWidgets('multi-select trash restore persists the selected record', (
    tester,
  ) async {
    await prepare(tester);
    await tester.runAsync(() async {
      await vault.putEntry(entry('trash', '可恢复的便签', body: '正文'));
      await vault.deleteEntry('trash');
    });
    await show(tester, vault);
    await tap(tester, find.text('设置').last);
    await tap(tester, find.text('回收站'));
    await tap(tester, find.text('选择'));
    await tap(tester, find.byType(Checkbox).first);
    await tap(tester, find.text('恢复 (1)'));
    await tap(tester, find.text('恢复').last);
    final restored = await readWhilePumping(tester, () => vault.listEntries());
    expect(restored.single.title, '可恢复的便签');
    await until(tester, () => find.text('回收站为空').evaluate().isNotEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets(
    'calendar selection does not filter records and settings reopens at its root',
    (tester) async {
      await prepare(tester);
      await tester.runAsync(() => vault.putEntry(entry('record', '不会消失的记录')));
      await show(tester, vault);
      await tap(tester, find.text('日历').last);
      await tap(tester, find.text(DateTime.now().day == 1 ? '2' : '1').first);
      await tap(tester, find.text('记录').last);
      expect(find.text('不会消失的记录'), findsOneWidget);
      await tap(tester, find.text('设置').last);
      await tap(tester, find.text('回收站'));
      await tap(tester, find.text('记录').last);
      await tap(tester, find.text('设置').last);
      expect(find.textContaining('当前会话'), findsWidgets);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
