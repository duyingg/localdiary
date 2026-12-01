import 'package:app/ui/privacy_shield.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('non-Windows lock and inactive cover sit above pushed routes', (
    tester,
  ) async {
    addTearDown(() => privacyCurtain.value = false);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => PrivacyShield(child: child!),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.push<void>(
                context,
                MaterialPageRoute(
                  builder: (_) => const Scaffold(body: Text('敏感编辑页')),
                ),
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(find.text('敏感编辑页'), findsOneWidget);
    privacyCurtain.value = true;
    await tester.pump();
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is ColoredBox && widget.color == const Color(0xFF071426),
      ),
      findsOneWidget,
    );
    privacyCurtain.value = false;
    await tester.pump();
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is ColoredBox && widget.color == const Color(0xFF071426),
      ),
      findsNothing,
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is ColoredBox && widget.color == const Color(0xFF071426),
      ),
      findsOneWidget,
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets(
    'Windows lifecycle cannot leave a curtain after focus recovery; locking always covers',
    (tester) async {
      addTearDown(() => privacyCurtain.value = false);
      addTearDown(
        () => tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        ),
      );
      await tester.pumpWidget(
        const MaterialApp(home: PrivacyShield(child: Text('content'))),
      );
      final curtain = find.byWidgetPredicate(
        (widget) =>
            widget is ColoredBox && widget.color == const Color(0xFF071426),
      );
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
        await tester.pump();
        expect(curtain, findsNothing);
        privacyCurtain.value = true;
        // Hidden/paused states disable frames. Verify the queued lock on the
        // first resumed frame, rather than requiring a paint while suspended.
        if (!tester.binding.framesEnabled) {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
        }
        await tester.pump();
        expect(curtain, findsOneWidget);
        privacyCurtain.value = false;
        await tester.pump();
        expect(curtain, findsNothing);
      }
    },
    variant: TargetPlatformVariant.only(TargetPlatform.windows),
  );

  testWidgets('non-Windows shield mounted while inactive is already covered', (
    tester,
  ) async {
    addTearDown(
      () => tester.binding.handleAppLifecycleStateChanged(
        AppLifecycleState.resumed,
      ),
    );
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pumpWidget(
      const MaterialApp(home: PrivacyShield(child: Text('content'))),
    );
    final curtain = find.byWidgetPredicate(
      (widget) =>
          widget is ColoredBox && widget.color == const Color(0xFF071426),
    );
    expect(curtain, findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(curtain, findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
}
