import 'dart:async';
import 'dart:typed_data';

import 'image_jobs.dart';
import 'image_processing.dart';

/// Owns a single selection/processing operation. Normal close awaits pending;
/// privacy close cancels immediately and ignores a late native-picker result.
class ImageImport {
  ImageImport({ImageJobs? jobs, this.onChanged})
    : _jobs = jobs ?? ImageJobs.shared;
  final ImageJobs _jobs;
  final void Function()? onChanged;
  Completer<void>? _pending;
  ImageJob? _job;
  bool _disposed = false;
  Future<void>? get pending => _pending?.future;
  bool get busy => _pending != null;
  Future<void> start({
    required Future<Uint8List?> Function() select,
    required void Function(SanitizedImage) accept,
  }) {
    if (_disposed) return Future.error(const ImageCancelled());
    if (_pending != null) return _pending!.future;
    final done = _pending = Completer<void>();
    onChanged?.call();
    bool current() => !_disposed && identical(_pending, done);
    Future<void> work() async {
      try {
        final bytes = await select();
        if (!current() || bytes == null) return;
        final job = _job = _jobs.import(bytes);
        final image = await job.result;
        if (current()) accept(image);
      } catch (e, trace) {
        if (current()) done.completeError(e, trace);
      } finally {
        if (current()) {
          _job = null;
          _pending = null;
          if (!done.isCompleted) done.complete();
          onChanged?.call();
        }
      }
    }

    unawaited(work());
    return done.future;
  }

  void cancel() {
    final done = _pending;
    _pending = null;
    _job?.cancel();
    _job = null;
    if (done != null && !done.isCompleted) done.complete();
    if (!_disposed) onChanged?.call();
  }

  void dispose() {
    _disposed = true;
    cancel();
  }
}
