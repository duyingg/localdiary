import 'dart:ui' as ui;

import 'package:app/core/diary_entry.dart';
import 'package:app/core/recovery_card.dart';
import 'package:app/core/series_document.dart';
import 'package:app/ui/app_theme.dart';
import 'package:app/ui/entry_editor.dart';
import 'package:app/ui/info_pages.dart';
import 'package:app/ui/recovery_page.dart';
import 'package:app/ui/unlock_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'home_user_flows_test.dart' as flow;
import 'support/commit_fixture.dart';

// These are route, content and layout assertions, not golden-image or device QA.
void viewport(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<CommitFixture> fixture(WidgetTester tester) async {
  final f = (await tester.runAsync(CommitFixture.create))!;
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(f.dispose);
  });
  return f;
}

void main() {
  testWidgets(
    'five main pages fit the original 320x700 viewport at 1.4 text scale',
    (tester) async {
      viewport(tester, const Size(320, 700));
      final f = await fixture(tester);
      await flow.show(tester, f.vault, scale: 1.4);
      for (final label in ['待办', '连载', '日历', '设置', '记录']) {
        await flow.tap(tester, find.text(label).last);
        expect(tester.takeException(), isNull, reason: label);
      }
    },
  );

  for (final brightness in [Brightness.light, Brightness.dark]) {
    testWidgets(
      'settings opens help and about routes on a phone in $brightness',
      (tester) async {
        viewport(tester, const Size(390, 844));
        final f = await fixture(tester);
        await flow.show(tester, f.vault, brightness: brightness);
        await flow.tap(tester, find.text('设置').last);
        await tester.scrollUntilVisible(
          find.text('使用帮助'),
          180,
          scrollable: find.byType(Scrollable).last,
        );
        await flow.tap(tester, find.text('使用帮助'));
        expect(find.byType(HelpPage), findsOneWidget);
        expect(find.text('开始使用'), findsOneWidget);
        expect(find.byType(AlertDialog), findsNothing);
        await tester.pageBack();
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.text('关于'),
          180,
          scrollable: find.byType(Scrollable).last,
        );
        await flow.tap(tester, find.text('关于'));
        expect(find.byType(AboutPage), findsOneWidget);
        expect(find.text('版本 $appVersion'), findsOneWidget);
        expect(find.byType(Image), findsOneWidget);
        // Decode the actual bundled cover, rather than relying on a file-size proxy.
        final dimensions = await tester.runAsync(() async {
          final bytes = await rootBundle.load(
            'assets/images/sengmao_archive_cover.png',
          );
          final codec = await ui.instantiateImageCodec(
            bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes),
          );
          try {
            final frame = await codec.getNextFrame();
            final result = (frame.image.width, frame.image.height);
            frame.image.dispose();
            return result;
          } finally {
            codec.dispose();
          }
        });
        expect(dimensions!.$1, greaterThan(0));
        expect(dimensions.$2, greaterThan(0));
        expect(tester.takeException(), isNull);
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.text('本地备份'), findsOneWidget);
      },
    );
  }

  for (final layout in [
    (const Size(390, 844), Brightness.light),
    (const Size(1280, 800), Brightness.light),
    (const Size(768, 1024), Brightness.dark),
  ]) {
    testWidgets(
      'populated public pages preserve content and navigation at ${layout.$1} in ${layout.$2}',
      (tester) async {
        viewport(tester, layout.$1);
        final f = await fixture(tester);
        await tester.runAsync(() async {
          await f.vault.enterFree();
          await f.vault.putEntry(
            flow.entry('note', '一段安静的午后', body: '阳光落在书页上'),
          );
          await f.vault.putEntry(
            flow.entry('todo', '今天的计划', type: '备忘录', body: '- [ ] 整理房间'),
          );
          await f.vault.putEntry(
            flow.entry(
              'serial',
              '雾城来信',
              type: '连载',
              body: SeriesDocument(
                synopsis: '一封信',
                chapters: [],
                startedAt: '2026-11-13',
              ).encode(),
            ),
          );
        });
        await flow.show(tester, f.vault, brightness: layout.$2);
        expect(find.text('日常会话'), findsOneWidget);
        expect(find.text('一段安静的午后'), findsWidgets);
        if (layout.$1.width == 1280) {
          expect(find.byType(NavigationRail), findsOneWidget);
        }
        await flow.tap(tester, find.text('待办').last);
        expect(find.text('整理房间'), findsOneWidget);
        await flow.tap(tester, find.text('连载').last);
        expect(find.text('雾城来信'), findsOneWidget);
        await flow.tap(tester, find.text('日历').last);
        await tester.scrollUntilVisible(
          find.text('今天的计划'),
          200,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.pumpAndSettle();
        expect(find.text('今天的计划'), findsOneWidget);
        await flow.tap(tester, find.text('设置').last);
        expect(find.text('空间名称'), findsOneWidget);
        await flow.tap(tester, find.text('高级设置'));
        expect(find.text('新增独立空间'), findsOneWidget);
        expect(find.text('修改当前空间密码'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'record order switches between pinned and date priority without access levels',
    (tester) async {
      viewport(tester, const Size(390, 844));
      final f = await fixture(tester);
      await tester.runAsync(() async {
        await f.vault.enterFree();
        await f.vault.putEntry(
          DiaryEntry(
            id: 'old',
            type: '便签',
            title: '置顶较旧记录',
            body: '',
            tags: '',
            date: '2026-01-01',
            pinned: true,
          ),
        );
        await f.vault.putEntry(
          flow.entry('new', '较新记录', date: DateTime(2026, 11, 13)),
        );
      });
      await flow.show(tester, f.vault);
      expect(
        tester.getTopLeft(find.text('置顶较旧记录')).dy,
        lessThan(tester.getTopLeft(find.text('较新记录')).dy),
      );
      await flow.tap(tester, find.byTooltip('当前按置顶排序，切换为时间优先'));
      expect(
        tester.getTopLeft(find.text('较新记录')).dy,
        lessThan(tester.getTopLeft(find.text('置顶较旧记录')).dy),
      );
      await flow.tap(tester, find.byTooltip('当前按时间排序，切换为置顶优先'));
      expect(
        tester.getTopLeft(find.text('置顶较旧记录')).dy,
        lessThan(tester.getTopLeft(find.text('较新记录')).dy),
      );
    },
  );

  testWidgets(
    'phone editor names the current space and saves with a keyboard visible',
    (tester) async {
      viewport(tester, const Size(390, 844));
      final writes = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          theme: diaryTheme(Brightness.light),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              viewInsets: const EdgeInsets.only(bottom: 180),
              textScaler: const TextScaler.linear(1.2),
            ),
            child: child!,
          ),
          home: EntryEditor(
            initial: flow.entry('note', '原标题'),
            id: 'note',
            spaceName: '当前私人空间',
            onAutosave: (entry) async => writes.add(entry.title),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('当前私人空间'), findsOneWidget);
      expect(find.text('访问等级'), findsNothing);
      await tester.enterText(find.byType(TextField).first, '手机新标题');
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pump();
      expect(writes.last, '手机新标题');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'phone unlock and recovery expose their current inputs without overflow',
    (tester) async {
      viewport(tester, const Size(390, 844));
      await tester.pumpWidget(
        MaterialApp(
          theme: diaryTheme(Brightness.dark),
          home: const UnlockPage(),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('忘记密码？'), findsOneWidget);
      await tester.enterText(
        find.byType(TextField).first,
        'private-password-123456789',
      );
      await tester.ensureVisible(find.text('进入'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(
        MaterialApp(
          theme: diaryTheme(Brightness.dark),
          home: RecoveryPage(
            questions: RecoveryQuestions('第一个问题是什么？', '第二个问题是什么？'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('第一个问题是什么？'), findsOneWidget);
      await tester.enterText(
        find.byType(TextField).first,
        'first-independent-answer',
      );
      await tester.enterText(
        find.byType(TextField).last,
        'second-independent-answer',
      );
      await tester.ensureVisible(find.text('继续'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'phone private space exposes backup, creation and trash actions without an administrator role',
    (tester) async {
      viewport(tester, const Size(390, 844));
      final f = await fixture(tester);
      await tester.runAsync(() => f.vault.deleteEntry('record'));
      await flow.show(tester, f.vault);
      await flow.tap(tester, find.text('设置').last);
      await flow.tap(tester, find.text('本地备份'));
      expect(find.text('创建完整加密备份'), findsOneWidget);
      await flow.tap(tester, find.text('设置').first);
      await flow.tap(tester, find.text('高级设置'));
      await flow.tap(tester, find.text('新增独立空间'));
      expect(find.text('空间名称'), findsOneWidget);
      expect(find.text('创建口令'), findsOneWidget);
      expect(find.text('确认'), findsOneWidget);
      await flow.tap(tester, find.text('取消'));
      await flow.tap(tester, find.text('设置').first);
      await flow.tap(tester, find.text('回收站').last);
      expect(find.text('原始标题'), findsOneWidget);
      await flow.tap(tester, find.text('选择'));
      expect(find.text('恢复 (0)'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'private login reveals its record and returning to public immediately removes it',
    (tester) async {
      viewport(tester, const Size(390, 844));
      final f = await fixture(tester);
      await tester.runAsync(f.vault.enterFree);
      await flow.show(tester, f.vault);
      expect(find.text('原始标题'), findsNothing);
      await flow.tap(tester, find.text('日常会话'));
      await tester.enterText(
        find.byType(TextField).first,
        CommitFixture.password,
      );
      await tester.pump();
      await tester.tap(find.text('进入'));
      await flow.until(tester, () => find.text('原始标题').evaluate().isNotEmpty);
      await flow.tap(tester, find.text('私人记录'));
      // Locking starts real I/O and a progress indicator. Drive I/O frames
      // instead of pumpAndSettle, which only advances the fake animation clock.
      await tester.tap(find.text('返回日常会话'));
      await tester.pump();
      expect(find.text('原始标题'), findsNothing);
      await flow.until(
        tester,
        () => f.vault.isFree && find.text('日常会话').evaluate().isNotEmpty,
      );
      expect(find.text('原始标题'), findsNothing);
      expect(find.text('original'), findsNothing);
    },
  );
}
