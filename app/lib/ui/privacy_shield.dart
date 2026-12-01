import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// Covers the navigator, including pushed editors and modal routes.
final ValueNotifier<bool> privacyCurtain = ValueNotifier(false);

class PrivacyShield extends StatefulWidget {
  final Widget child;
  const PrivacyShield({super.key, required this.child});

  @override
  State<PrivacyShield> createState() => _PrivacyShieldState();
}

class _PrivacyShieldState extends State<PrivacyShield>
    with WidgetsBindingObserver {
  bool backgrounded = false;

  @override
  void initState() {
    super.initState();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    backgrounded = lifecycle != null && lifecycle != AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (mounted) {
      setState(() => backgrounded = state != AppLifecycleState.resumed);
    }
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<bool>(
    valueListenable: privacyCurtain,
    builder: (context, locking, _) {
      // Preserve Windows policy: only explicit session locking triggers this
      // curtain, avoiding a lingering lifecycle mask after a native picker.
      // Locking covers every target; target-platform policy is host-testable.
      final covered =
          locking ||
          (defaultTargetPlatform != TargetPlatform.windows && backgrounded);
      return Stack(
        fit: StackFit.expand,
        children: [
          ExcludeFocus(
            excluding: covered,
            child: ExcludeSemantics(excluding: covered, child: widget.child),
          ),
          if (covered) const ColoredBox(color: Color(0xFF071426)),
        ],
      );
    },
  );
}
