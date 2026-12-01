import 'package:app/ui/independent_home.dart';
import 'package:app/ui/pages/startup_page.dart';
import 'package:app/ui/startup_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'home_user_flows_test.dart' as flow;
import 'independent_home_test.dart' show disposeFixture;
import 'support/startup_fixture.dart';

Future<StartupFixture> show(WidgetTester tester) async {
  final f = (await tester.runAsync(
    () => StartupFixture.create(policy: false),
  ))!;
  addTearDown(() => disposeFixture(tester, f.directory));
  await tester.pumpWidget(
    MaterialApp(home: IndependentHome(initialStore: f.store)),
  );
  await flow.until(
    tester,
    () => find.byType(StartupSetupPage).evaluate().isNotEmpty,
  );
  return f;
}

void main() {
  testWidgets(
    'small screen starts daily records without credential or policy fields',
    (tester) async {
      tester.view.physicalSize = const Size(320, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      ArchiveCreation? input;
      await tester.pumpWidget(
        MaterialApp(
          home: StartupSetupPage(
            view: const StartupView(phase: StartupPhase.setup),
            onCreate: (value) => input = value,
            onRestore: (_) {},
            onRetry: () {},
          ),
        ),
      );
      expect(find.byType(TextField), findsNothing);
      await tester.ensureVisible(find.text('开始记录'));
      await tester.tap(find.text('开始记录'));
      expect(input, isNotNull);
      expect(input!.creationPassword, isNull);
      expect(input!.password, isNull);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'first run creates daily archive without choosing recovery policy',
    (tester) async {
      final f = await show(tester);
      expect(find.byType(TextField), findsNothing);
      await flow.tap(tester, find.text('开始记录'));
      await flow.until(tester, () => find.text('日常会话').evaluate().isNotEmpty);
      expect(f.io.replacements, 1);
      expect(await tester.runAsync(f.policyFile.exists), isFalse);
      await flow.tap(tester, find.text('设置').last);
      await flow.tap(tester, find.text('高级设置'));
      expect(find.text('启用独立空间'), findsOneWidget);
      await tester.ensureVisible(find.text('设置密码恢复方式'));
      expect(find.text('设置密码恢复方式'), findsOneWidget);
    },
  );

  testWidgets(
    'failed verification retains the created archive and retry only reopens',
    (tester) async {
      final f = await show(tester);
      f.io.afterReplace = () async => f.store.failOpens = true;
      await flow.tap(tester, find.text('开始记录'));
      await flow.until(
        tester,
        () => find.text('重新打开已创建的档案').evaluate().isNotEmpty,
      );
      expect(f.io.replacements, 1);
      f.store.failOpens = false;
      await flow.tap(tester, find.text('重新打开已创建的档案'));
      await flow.until(tester, () => find.text('日常会话').evaluate().isNotEmpty);
      expect(f.io.replacements, 1);
    },
  );
}
