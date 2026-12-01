import 'package:app/core/recovery_card.dart';
import 'package:app/ui/recovery_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'typed recovery questions remain scrollable and return exactly the entered answers',
    (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      (String, String)? result;
      var activity = 0;
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(1.4)),
            child: child!,
          ),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                child: const Text('打开'),
                onPressed: () async {
                  result = await Navigator.push<(String, String)>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => RecoveryPage(
                        questions: RecoveryQuestions('问题一' * 30, '问题二' * 30),
                        onActivity: () => activity++,
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      for (var i = 0; i < 2; i++) {
        final field = find.byWidgetPredicate(
          (widget) =>
              widget is TextField &&
              widget.decoration?.labelText == (i == 0 ? '第一个答案' : '第二个答案'),
        );
        await tester.scrollUntilVisible(
          field,
          200,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          field,
          i == 0 ? ' first exact answer ' : '第二个独立答案',
        );
      }
      final next = find.text('继续');
      await tester.scrollUntilVisible(
        next,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(next);
      await tester.pumpAndSettle();
      expect(result, (' first exact answer ', '第二个独立答案'));
      expect(activity, 2);
      expect(tester.takeException(), isNull);
    },
  );
}
