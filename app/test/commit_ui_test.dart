import 'package:app/ui/home_page.dart';
import 'package:app/ui/entry_editor.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/commit_fixture.dart';

Future<void> drive(WidgetTester tester, bool Function() done) async {
  final watch = Stopwatch()..start();
  while (!done() && watch.elapsed < const Duration(seconds: 15)) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    expect(tester.takeException(), isNull);
  }
  expect(done(), isTrue);
}

void main() {
  testWidgets('saved editor closes and read retry never repeats its write', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(430, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final f = (await tester.runAsync(CommitFixture.create))!;
    addTearDown(() async {
      await tester.runAsync(f.dispose);
    });
    await tester.pumpWidget(MaterialApp(home: HomePage(initialVault: f.vault)));
    await drive(tester, () => find.text('原始标题').evaluate().isNotEmpty);
    await tester.tap(find.text('原始标题').first);
    await tester.pumpAndSettle();
    expect(find.byType(EntryEditor), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, '保存后的标题');
    final replacements = f.io.replacements;
    f.io.afterReplace = () async {
      f.store.failReads = true;
    };
    await tester.tap(find.text('完成'));
    await drive(tester, () => find.text('更改已保存，列表待刷新').evaluate().isNotEmpty);
    await tester.pumpAndSettle();
    expect(find.byType(EntryEditor), findsNothing);
    expect(find.textContaining('无需重复执行操作'), findsOneWidget);
    expect(find.textContaining('保存失败'), findsNothing);
    expect(f.io.replacements, replacements + 1);
    final reads = f.store.reads;
    await tester.tap(find.text('重新读取'));
    await drive(
      tester,
      () =>
          f.store.reads > reads &&
          find.text('更改已保存，列表待刷新').evaluate().isNotEmpty,
    );
    expect(f.io.replacements, replacements + 1);
    f.store.failReads = false;
    await tester.tap(find.text('重新读取'));
    await drive(tester, () => find.text('保存后的标题').evaluate().isNotEmpty);
    expect(f.io.replacements, replacements + 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
