import 'package:flutter/material.dart';

/// One sheet or dialog route and one result. Retained buttons and late timers
/// can finish only this route, never a newer route pushed above it.
class OwnedModal<T> {
  ModalRoute<dynamic>? _route;
  bool _shown = false, _closed = false;
  T? _result;

  Future<T?> show(
    BuildContext context,
    Widget Function(BuildContext, void Function(T?)) builder,
  ) => _present(
    builder,
    (build) => showModalBottomSheet<T>(
      context: context,
      useSafeArea: true,
      isScrollControlled: true,
      showDragHandle: true,
      builder: build,
    ),
  );

  Future<T?> dialog(
    BuildContext context,
    Widget Function(BuildContext, void Function(T?)) builder,
  ) => _present(
    builder,
    (build) => showDialog<T>(context: context, builder: build),
  );

  Future<T?> _present(
    Widget Function(BuildContext, void Function(T?)) builder,
    Future<T?> Function(WidgetBuilder) present,
  ) async {
    if (_shown) throw StateError('Modal already shown');
    _shown = true;
    try {
      return await present((context) {
        _route ??= ModalRoute.of(context)!;
        if (_closed) {
          _finishAfterFrame();
          return const SizedBox.shrink();
        }
        return builder(context, close);
      });
    } finally {
      _closed = true;
      _route = null;
      _result = null;
    }
  }

  void close([T? result]) {
    if (_closed) return;
    _closed = true;
    // A covered or not-yet-built sheet has no current user confirmation.
    // Dismiss only its own route, without delivering a late accepted value.
    _result = _route?.isCurrent == true ? result : null;
    _finish();
  }

  /// Safe from a parent's dispose while the Navigator is updating its stack.
  void dismiss() {
    if (_closed) return;
    _closed = true;
    _finishAfterFrame();
  }

  void _finishAfterFrame() {
    final binding = WidgetsBinding.instance;
    binding.addPostFrameCallback((_) => _finish());
    // Registering a post-frame callback does not itself request a frame.
    // An idle owner disposal must close its route without another user event.
    binding.ensureVisualUpdate();
  }

  void _finish() {
    final route = _route;
    final navigator = route?.navigator;
    if (route == null || navigator == null || !route.isActive) return;
    if (route.isCurrent) {
      navigator.pop<T>(_result);
    } else {
      navigator.removeRoute(route, _result);
    }
  }
}
