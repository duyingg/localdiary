import 'package:app/core/recovery_card.dart';
import 'package:app/ui/credential_prompts.dart';
import 'package:app/ui/widgets/credential_field.dart';
import 'package:app/ui/widgets/owned_modal.dart';
import 'package:app/ui/widgets/secret_sheet.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<BuildContext> host(WidgetTester tester, {Widget? child}) async {
  late BuildContext context;
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (value) {
          context = value;
          return Scaffold(body: child ?? const Text('root'));
        },
      ),
    ),
  );
  addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
  return context;
}

Finder field(String label) => find.byWidgetPredicate(
  (w) => w is TextField && w.decoration?.labelText == label,
);

Future<void> enter(WidgetTester tester, String label, String value) async {
  await tester.ensureVisible(field(label));
  await tester.pumpAndSettle();
  await tester.enterText(field(label), value);
  await tester.pump();
}

CredentialPrompts prompts(BuildContext context, {bool Function()? current}) =>
    CredentialPrompts(
      context: context,
      isCurrent: current ?? () => true,
      onActivity: () {},
    );

void main() {
  testWidgets(
    'password mismatch stays in form; corrected typed values preserve whitespace',
    (tester) async {
      final context = await host(tester);
      final result = prompts(context).changePassword();
      await tester.pumpAndSettle();
      await enter(tester, '当前密码', ' original secret ');
      await enter(tester, '新密码', ' next strong secret ');
      await enter(tester, '再次输入新密码', 'wrong');
      await tester.tap(find.text('确认'));
      await tester.pumpAndSettle();
      expect(find.text('两次密码不一致'), findsOneWidget);
      final controllers = tester
          .widgetList<TextField>(find.byType(TextField))
          .map((w) => w.controller!)
          .toList();
      expect(controllers.first.text, ' original secret ');
      await enter(tester, '再次输入新密码', ' next strong secret ');
      final submit = tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, '确认'))
          .onPressed!;
      submit();
      submit();
      await tester.pumpAndSettle();
      expect(await result, (
        current: ' original secret ',
        next: ' next strong secret ',
      ));
      expect(controllers.map((c) => c.text), everyElement(isEmpty));
      expect(find.text('root'), findsOneWidget);
    },
  );

  testWidgets(
    'creation form returns separate credential, name, password and disables secret learning',
    (tester) async {
      final context = await host(tester);
      final result = prompts(context).createSpace();
      await tester.pumpAndSettle();
      await enter(tester, '创建口令', 'creator-secret-exact');
      await enter(tester, '空间名称', 'new space');
      await enter(tester, '新密码', 'private-secret-exact');
      await enter(tester, '再次输入新密码', 'private-secret-exact');
      for (final input in tester.widgetList<TextField>(
        find.byType(TextField),
      )) {
        expect(input.autocorrect, isFalse);
        expect(input.enableSuggestions, isFalse);
        expect(input.enableIMEPersonalizedLearning, isFalse);
      }
      await tester.tap(find.text('确认'));
      await tester.pumpAndSettle();
      expect(await result, (
        creationPassword: 'creator-secret-exact',
        name: 'new space',
        password: 'private-secret-exact',
      ));
    },
  );

  testWidgets(
    'recovery form uses domain validation then returns a bounded typed setup',
    (tester) async {
      final context = await host(tester);
      final result = prompts(context).configureRecovery();
      await tester.pumpAndSettle();
      for (final item in {
        '当前空间密码': 'own-password-123456789',
        '用于找回的另一个非空空间密码': 'source-password-987654321',
        '密保问题 1': 'same question',
        '密保问题 2': 'same question',
        '答案 1（至少 15 字符的独立短语）': 'first-independent-answer-123',
        '再次输入答案 1': 'first-independent-answer-123',
        '答案 2（至少 15 字符的独立短语）': 'second-independent-answer-456',
        '再次输入答案 2': 'second-independent-answer-456',
      }.entries) {
        await enter(tester, item.key, item.value);
      }
      await tester.tap(find.text('确认'));
      await tester.pumpAndSettle();
      expect(find.text('请设置两个不同的非空问题'), findsOneWidget);
      await enter(tester, '密保问题 2', 'distinct question');
      await tester.tap(find.text('确认'));
      await tester.pumpAndSettle();
      final setup = (await result)!;
      expect(setup, isA<RecoverySetup>());
      expect(setup.questions.second, 'distinct question');
      expect(setup.proof.firstAnswer, 'first-independent-answer-123');
      expect(setup.proof.secondAnswer, 'second-independent-answer-456');
      expect(setup.ownPassword, 'own-password-123456789');
      expect(setup.proof.sourcePassword, 'source-password-987654321');
    },
  );

  testWidgets(
    'access form validates choice and returns immutable recipients with a boolean',
    (tester) async {
      final context = await host(tester);
      final result = prompts(context).shareAccess();
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextField).first,
        ' first-code \nsecond-code  ',
      );
      await tester.enterText(find.byType(TextField).last, 'maybe');
      await tester.tap(find.text('确认'));
      await tester.pumpAndSettle();
      expect(find.text('请填写是或否'), findsOneWidget);
      await tester.enterText(find.byType(TextField).last, ' 否 ');
      await tester.tap(find.text('确认'));
      await tester.pumpAndSettle();
      final input = (await result)!;
      expect(input.includeSelf, isFalse);
      expect(input.recipients, ['first-code', 'second-code']);
      expect(() => input.recipients.clear(), throwsUnsupportedError);
    },
  );

  testWidgets('old owner cannot open a prompt or publish a later answer', (
    tester,
  ) async {
    final context = await host(tester);
    var current = true;
    final scope = prompts(context, current: () => current);
    final result = scope.ask('secret prompt');
    await tester.pumpAndSettle();
    final input = tester.widget<TextField>(find.byType(TextField));
    expect(input.obscureText, isTrue);
    expect(input.enableIMEPersonalizedLearning, isFalse);
    await tester.enterText(find.byType(TextField), 'private input');
    current = false;
    // The session owner dismisses overlays on lock; a late result is discarded.
    Navigator.of(context).pop('late private input');
    await tester.pumpAndSettle();
    expect(await result, isNull);
    expect(await scope.ask('must not open'), isNull);
    expect(find.text('must not open'), findsNothing);
  });

  testWidgets('retained confirmation button cannot pop the next sheet', (
    tester,
  ) async {
    final context = await host(tester);
    final scope = prompts(context);
    final first = scope.confirm('first', 'explanation', 'accept');
    await tester.pumpAndSettle();
    final old = tester
        .widget<FilledButton>(find.widgetWithText(FilledButton, 'accept'))
        .onPressed!;
    old();
    await tester.pumpAndSettle();
    expect(await first, isTrue);
    final second = scope.ask('second');
    await tester.pumpAndSettle();
    old();
    await tester.pumpAndSettle();
    expect(find.text('second'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(await second, isNull);
  });

  testWidgets(
    'secret lifetime is fixed across rebuilds and visibility changes',
    (tester) async {
      final context = await host(tester);
      final result = prompts(context).reveal('recovered', 'timed secret');
      await tester.pumpAndSettle();
      expect(find.text('timed secret'), findsNothing);
      await tester.tap(find.text('显示'));
      await tester.pump();
      expect(find.text('timed secret'), findsOneWidget);
      await tester.pump(const Duration(seconds: 10));
      await tester.tap(find.text('遮盖'));
      await tester.pump();
      await tester.tap(find.text('显示'));
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      await result;
      expect(find.byType(SecretSheet), findsNothing);
      expect(find.text('timed secret'), findsNothing);
    },
  );

  testWidgets('early close cancels timer without disturbing a later route', (
    tester,
  ) async {
    final context = await host(tester);
    final result = prompts(context).reveal('recovered', 'temporary secret');
    await tester.pumpAndSettle();
    final oldReveal = tester
        .widget<TextButton>(find.widgetWithText(TextButton, '显示'))
        .onPressed!;
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    await result;
    oldReveal();
    expect(tester.takeException(), isNull);
    final later = Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('later page')),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 30));
    expect(find.text('later page'), findsOneWidget);
    Navigator.of(context).pop();
    await tester.pumpAndSettle();
    await later;
  });

  testWidgets(
    'expired secret removes its own covered route and preserves the top route',
    (tester) async {
      final context = await host(tester);
      final result = prompts(context).reveal('covered secret', 'hidden value');
      await tester.pumpAndSettle();
      final later = Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('top route')),
        ),
      );
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 21));
      await tester.pumpAndSettle();
      await result;
      expect(find.text('top route'), findsOneWidget);
      Navigator.of(context).pop();
      await tester.pumpAndSettle();
      await later;
      expect(find.byType(SecretSheet), findsNothing);
    },
  );

  testWidgets('dismiss before first frame never builds private content', (
    tester,
  ) async {
    final context = await host(tester);
    var builds = 0;
    final sheet = OwnedModal<String>();
    final result = sheet.show(context, (_, complete) {
      builds++;
      return const Text('private');
    });
    sheet.dismiss();
    await tester.pumpAndSettle();
    expect(await result, isNull);
    expect(builds, 0);
    expect(find.text('private'), findsNothing);
  });

  testWidgets(
    'generated preview is single-use and confirmation remains manual',
    (tester) async {
      final context = await host(tester);
      final result = prompts(context).changePassword();
      await tester.pumpAndSettle();
      final generate = tester
          .widget<IconButton>(
            find.byWidgetPredicate(
              (w) => w is IconButton && w.tooltip == '生成随机凭据',
            ),
          )
          .onPressed!;
      generate();
      generate();
      await tester.pumpAndSettle();
      expect(find.byType(SecretSheet), findsOneWidget);
      final secret = tester
          .widget<SecretSheet>(find.byType(SecretSheet))
          .secret;
      await tester.tap(find.text('已另行保存，填入'));
      await tester.pumpAndSettle();
      expect(tester.widget<TextField>(field('新密码')).controller!.text, secret);
      expect(
        tester.widget<TextField>(field('再次输入新密码')).controller!.text,
        isEmpty,
      );
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(await result, isNull);
    },
  );

  testWidgets(
    'a changed field is not overwritten by its late generated preview',
    (tester) async {
      final controller = TextEditingController();
      var changes = 0;
      await host(
        tester,
        child: CredentialField(
          label: 'password',
          controller: controller,
          onActivity: () {},
          onChanged: (_) => changes++,
        ),
      );
      await tester.tap(find.byTooltip('生成随机凭据'));
      await tester.pumpAndSettle();
      controller.text = 'newer input';
      await tester.tap(find.text('已另行保存，填入'));
      await tester.pumpAndSettle();
      expect(controller.text, 'newer input');
      expect(changes, 0);
      await tester.pumpWidget(const SizedBox.shrink());
      controller.dispose();
    },
  );

  testWidgets(
    'removing the generator owner dismisses its preview without filling',
    (tester) async {
      final visible = ValueNotifier(true);
      var changes = 0;
      await host(
        tester,
        child: ValueListenableBuilder<bool>(
          valueListenable: visible,
          builder: (_, value, child) => value
              ? CredentialField(
                  label: 'private',
                  onActivity: () {},
                  onChanged: (_) => changes++,
                )
              : const Text('owner removed'),
        ),
      );
      await tester.tap(find.byTooltip('生成随机凭据'));
      await tester.pumpAndSettle();
      visible.value = false;
      await tester.pumpAndSettle();
      expect(find.byType(SecretSheet), findsNothing);
      expect(find.text('owner removed'), findsOneWidget);
      expect(changes, 0);
      visible.dispose();
    },
  );

  testWidgets(
    'recovery inputs and inline errors fit with keyboard and large text',
    (tester) async {
      tester.view.physicalSize = const Size(320, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(1.4),
              viewInsets: const EdgeInsets.only(bottom: 160),
            ),
            child: child!,
          ),
          home: Builder(
            builder: (value) {
              context = value;
              return const Scaffold(body: Text('root'));
            },
          ),
        ),
      );
      final result = prompts(context).configureRecovery();
      await tester.pumpAndSettle();
      await enter(tester, '再次输入答案 2', 'different');
      await tester.tap(find.text('确认'));
      await tester.pumpAndSettle();
      final error = find.byKey(const ValueKey('credential-error'));
      await tester.ensureVisible(error);
      await tester.pumpAndSettle();
      expect(error, findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(await result, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('expired generated preview never fills the field', (
    tester,
  ) async {
    var changes = 0;
    await host(
      tester,
      child: CredentialField(
        label: 'private',
        onActivity: () {},
        onChanged: (_) => changes++,
      ),
    );
    await tester.tap(find.byTooltip('生成随机凭据'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 61));
    await tester.pumpAndSettle();
    expect(find.byType(SecretSheet), findsNothing);
    expect(changes, 0);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
  });
}
