import 'package:app/ui/pages/advanced_settings_page.dart';
import 'package:app/ui/pages/settings_page.dart';
import 'package:app/ui/widgets/secret_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'credential_prompts_test.dart' show field, enter;
import 'home_user_flows_test.dart' as flow;
import 'settings_ui_test.dart' as settings;
import 'support/commit_fixture.dart';

void main() {
  testWidgets(
    'correcting password confirmation commits once and persists the new credential',
    (tester) async {
      final f = await settings.show(tester);
      await flow.tap(tester, find.text('修改当前空间密码'));
      await flow.tap(tester, find.text('继续'));
      final before = f.io.replacements;
      const next = 'replacement-private-password-123456789';
      await enter(tester, '当前密码', CommitFixture.password);
      await enter(tester, '新密码', next);
      await enter(tester, '再次输入新密码', 'mismatch');
      await flow.tap(tester, find.text('确认'));
      expect(find.text('两次密码不一致'), findsOneWidget);
      expect(f.io.replacements, before);
      await enter(tester, '再次输入新密码', next);
      final submit = tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '确认'))
          .onPressed!;
      submit();
      submit();
      await flow.until(
        tester,
        () =>
            f.io.replacements == before + 1 &&
            find.byType(SettingsPage).evaluate().isNotEmpty &&
            tester.widget<SettingsPage>(find.byType(SettingsPage)).onAction !=
                null,
      );
      expect(f.io.replacements, before + 1);
      await flow.readWhilePumping(tester, () async {
        expect(await f.store.open(CommitFixture.password), isNull);
        final reopened = await f.store.open(next);
        expect(reopened, isNotNull);
        reopened?.dispose();
      });
      expect(find.byType(TextField), findsNothing);
    },
  );

  testWidgets(
    'typed creation credential creates the requested independent space',
    (tester) async {
      final f = await settings.show(tester);
      await flow.tap(tester, find.text('高级设置'));
      await flow.tap(tester, find.text('新增独立空间'));
      final before = f.io.replacements;
      const password = 'new-independent-password-123456';
      await enter(tester, '创建口令', 'synthetic-creation-credential-v5');
      await enter(tester, '空间名称', '新建测试空间');
      await enter(tester, '新密码', password);
      await enter(tester, '再次输入新密码', password);
      await tester.tap(find.text('确认'));
      await flow.until(
        tester,
        () =>
            f.io.replacements == before + 1 &&
            find.byType(AdvancedSettingsPage).evaluate().isNotEmpty &&
            tester
                    .widget<AdvancedSettingsPage>(
                      find.byType(AdvancedSettingsPage),
                    )
                    .onAction !=
                null,
      );
      await flow.readWhilePumping(tester, () async {
        final opened = await f.store.open(password);
        expect(opened?.name, '新建测试空间');
        expect(opened?.slot, isNot(f.vault.session!.slot));
        opened?.dispose();
      });
      expect(f.io.replacements, before + 1);
    },
  );

  testWidgets(
    'lock dismisses generated preview and its form, and old acceptance cannot write',
    (tester) async {
      final f = await settings.show(tester);
      await flow.tap(tester, find.text('修改当前空间密码'));
      await flow.tap(tester, find.text('继续'));
      await enter(tester, '当前密码', CommitFixture.password);
      final input = tester.widget<TextField>(field('新密码')).controller!;
      await tester.tap(find.byTooltip('生成随机凭据'));
      await tester.pumpAndSettle();
      expect(find.byType(SecretSheet), findsOneWidget);
      final oldAccept = tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '已另行保存，填入'))
          .onPressed!;
      final before = await tester.runAsync(f.store.file.readAsBytes);
      final writes = f.io.replacements;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await flow.until(
        tester,
        () =>
            f.vault.isFree && find.byType(NavigationBar).evaluate().isNotEmpty,
      );
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      oldAccept();
      await tester.pump(const Duration(seconds: 61));
      await tester.pumpAndSettle();
      expect(find.byType(SecretSheet), findsNothing);
      expect(find.byType(TextField), findsNothing);
      expect(input.text, isEmpty);
      expect(f.io.replacements, writes);
      expect(await tester.runAsync(f.store.file.readAsBytes), before);
    },
  );
}
