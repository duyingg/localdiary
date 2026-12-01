import 'package:app/core/recovery_card.dart';
import 'package:app/ui/credential_prompts.dart';
import 'package:app/ui/pages/startup_page.dart';
import 'package:app/ui/recovery_page.dart';
import 'package:app/ui/startup_controller.dart';
import 'package:app/ui/unlock_page.dart';
import 'package:app/ui/widgets/credential_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<BuildContext> host(WidgetTester tester) async {
  late BuildContext context;
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (value) {
          context = value;
          return const Scaffold(body: Text('root'));
        },
      ),
    ),
  );
  addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
  return context;
}

Finder field(String label) => find.byWidgetPredicate(
  (widget) => widget is TextField && widget.decoration?.labelText == label,
);

Future<void> enter(WidgetTester tester, Finder input, String value) async {
  await tester.ensureVisible(input);
  await tester.pumpAndSettle();
  await tester.enterText(input, value);
  await tester.pump();
}

Future<void> submit(WidgetTester tester, String label) async {
  final button = find.widgetWithText(FilledButton, label);
  await tester.ensureVisible(button);
  await tester.pumpAndSettle();
  await tester.tap(button);
  await tester.pumpAndSettle();
}

void main() {
  final oversized = 'x' * 1025;
  const valid = ' valid-private-password ';
  const tooLong = '输入过长，请缩短后重试';

  testWidgets(
    'unlock keeps oversized input on screen and corrected input returns unchanged',
    (tester) async {
      final context = await host(tester);
      final result = Navigator.of(context).push<(String?, bool)?>(
        MaterialPageRoute(builder: (_) => const UnlockPage()),
      );
      await tester.pumpAndSettle();
      await enter(tester, find.byType(TextField), oversized);
      await submit(tester, '进入');
      expect(find.text(tooLong), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        oversized,
      );
      await enter(tester, find.byType(TextField), valid);
      await submit(tester, '进入');
      expect(await result, (valid, false));
    },
  );

  testWidgets(
    'recovery answers are rejected whole instead of silently truncated',
    (tester) async {
      final context = await host(tester);
      final result = Navigator.of(context).push<(String, String)>(
        MaterialPageRoute(
          builder: (_) =>
              RecoveryPage(questions: RecoveryQuestions('first?', 'second?')),
        ),
      );
      await tester.pumpAndSettle();
      await enter(tester, field('第一个答案'), oversized);
      await enter(tester, field('第二个答案'), 'second answer');
      await submit(tester, '继续');
      expect(find.text(tooLong), findsOneWidget);
      expect(
        tester.widget<TextField>(field('第一个答案')).controller!.text,
        oversized,
      );
      await enter(tester, field('第一个答案'), ' first answer ');
      await submit(tester, '继续');
      expect(await result, (' first answer ', 'second answer'));
    },
  );

  testWidgets('shared password prompt keeps errors inline and can be retried', (
    tester,
  ) async {
    final context = await host(tester);
    final result = CredentialPrompts(
      context: context,
      isCurrent: () => true,
      onActivity: () {},
    ).ask('输入备份密码');
    await tester.pumpAndSettle();
    await enter(tester, field('密码'), oversized);
    await submit(tester, '继续');
    expect(find.text(tooLong), findsOneWidget);
    await enter(tester, field('密码'), valid);
    await submit(tester, '继续');
    expect(await result, valid);
  });

  testWidgets('generated credential field does not truncate pasted secrets', (
    tester,
  ) async {
    final controller = TextEditingController();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CredentialField(
            controller: controller,
            label: 'answer',
            maxLength: 1024,
            onChanged: (_) {},
            onActivity: () {},
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(TextField), oversized);
    expect(controller.text, oversized);
    await tester.pumpWidget(const SizedBox.shrink());
    controller.dispose();
  });

  testWidgets(
    'startup restore rejects bad credentials before opening the file picker',
    (tester) async {
      var calls = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: StartupSetupPage(
            view: const StartupView(phase: StartupPhase.setup),
            onCreate: (_) {
              calls++;
            },
            onRestore: (_) {
              calls++;
            },
            onRetry: () {},
          ),
        ),
      );
      final restore = find.text('从加密备份恢复');
      await tester.ensureVisible(restore);
      await tester.tap(restore);
      await tester.pumpAndSettle();
      await enter(tester, field('独立备份密码'), oversized);
      await enter(tester, field('私人空间密码（未启用独立空间可留空）'), valid);
      await submit(tester, '选择备份并恢复');
      expect(find.text(tooLong), findsOneWidget);
      expect(calls, 0);
      await enter(tester, field('独立备份密码'), valid);
      await submit(tester, '选择备份并恢复');
      expect(calls, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
