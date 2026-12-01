import 'package:app/ui/privacy_shield.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('locking shield removes private content from accessibility', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    addTearDown(() => privacyCurtain.value = false);
    try {
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => PrivacyShield(child: child!),
          home: Scaffold(
            body: Semantics(
              label: 'private note body',
              child: const Text('private content'),
            ),
          ),
        ),
      );
      expect(
        find.semantics.byLabel(RegExp('private note body')),
        findsOneWidget,
      );
      privacyCurtain.value = true;
      await tester.pump();
      expect(find.semantics.byLabel(RegExp('private note body')), findsNothing);
      privacyCurtain.value = false;
      await tester.pump();
      expect(
        find.semantics.byLabel(RegExp('private note body')),
        findsOneWidget,
      );
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('locking shield removes keyboard focus from the covered editor', (
    tester,
  ) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    addTearDown(() => privacyCurtain.value = false);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => PrivacyShield(child: child!),
        home: Scaffold(body: TextField(focusNode: focus)),
      ),
    );
    await tester.showKeyboard(find.byType(TextField));
    expect(focus.hasFocus, isTrue);
    privacyCurtain.value = true;
    await tester.pump();
    expect(focus.hasFocus, isFalse);
    expect(focus.canRequestFocus, isFalse);
    privacyCurtain.value = false;
    await tester.pump();
    expect(focus.canRequestFocus, isTrue);
    expect(focus.hasFocus, isFalse);
  });
}
