import 'package:app/core/recovery_card.dart';
import 'package:app/ui/recovery_page.dart';
import 'package:app/ui/unlock_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'credential_prompts_test.dart' show host;

void main() {
  for (final recovery in [false, true]) {
    testWidgets(
      '${recovery ? 'recovery' : 'unlock'} submits once and old callbacks cannot pop a new page',
      (tester) async {
        final context = await host(tester);
        final page = Navigator.of(context).push<Object>(
          MaterialPageRoute(
            builder: (_) => recovery
                ? RecoveryPage(
                    questions: RecoveryQuestions('first?', 'second?'),
                  )
                : const UnlockPage(),
          ),
        );
        await tester.pumpAndSettle();
        final inputs = find.byType(TextField);
        await tester.enterText(inputs.first, ' first exact secret ');
        if (recovery) {
          await tester.enterText(inputs.last, ' second exact secret ');
        }
        await tester.pump();
        final controllers = tester
            .widgetList<TextField>(inputs)
            .map((w) => w.controller!)
            .toList();
        for (final field in tester.widgetList<TextField>(inputs)) {
          expect(field.autocorrect, isFalse);
          expect(field.enableSuggestions, isFalse);
          expect(field.enableIMEPersonalizedLearning, isFalse);
        }
        final submit = tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, recovery ? '继续' : '进入'),
            )
            .onPressed!;
        final oldBack = tester
            .widget<BackButton>(find.byType(BackButton))
            .onPressed!;
        submit();
        submit();
        await tester.pumpAndSettle();
        expect(
          await page,
          recovery
              ? (' first exact secret ', ' second exact secret ')
              : (' first exact secret ', false),
        );
        expect(controllers.map((c) => c.text), everyElement(isEmpty));
        final later = Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => const Scaffold(body: Text('new route')),
          ),
        );
        await tester.pumpAndSettle();
        oldBack();
        submit();
        await tester.pumpAndSettle();
        expect(find.text('new route'), findsOneWidget);
        Navigator.of(context).pop();
        await tester.pumpAndSettle();
        await later;
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('covered unlock page cannot submit into the modal above it', (
    tester,
  ) async {
    final context = await host(tester);
    final page = Navigator.of(context)
        .push<Object>(MaterialPageRoute(builder: (_) => const UnlockPage()));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'private exact value');
    await tester.pump();
    final submit = tester
        .widget<FilledButton>(find.widgetWithText(FilledButton, '进入'))
        .onPressed!;
    final modal = showModalBottomSheet<void>(
      context: context,
      builder: (_) => const Text('separate modal'),
    );
    await tester.pumpAndSettle();
    submit();
    await tester.pumpAndSettle();
    expect(find.text('separate modal'), findsOneWidget);
    Navigator.of(context).pop();
    await tester.pumpAndSettle();
    await modal;
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'private exact value',
    );
    submit();
    await tester.pumpAndSettle();
    expect(await page, ('private exact value', false));
  });
}
