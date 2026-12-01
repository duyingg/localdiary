import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'image_processing.dart';
import 'image_preview.dart';
import 'image_worker.dart';
import 'vault_exception.dart';

export 'image_worker.dart' show ImageCancelled;

enum ImageJobState { queued, running, complete, cancelled }

/// A queue slot belongs to the worker until its exit is acknowledged. A view
/// can stop awaiting a cancelled result without starting an overlapping worker.
class ImageJobs {
  ImageJobs({
    this.timeout = const Duration(seconds: 20),
    ImageWorkerLauncher? start,
  }) : _start = start ?? ImageWorker.start;
  static final shared = ImageJobs();
  final Duration timeout;
  final ImageWorkerLauncher _start;
  final _queued = Queue<ImageJob>();
  ImageJob? _active;

  /// Wait for resources of currently admitted work; does not cancel work or
  /// include jobs admitted after this call. Useful when an owner shuts down.
  Future<void> settle() async {
    await Future.wait([
      if (_active case final job?) job.released,
      for (final job in _queued) job.released,
    ]);
  }

  ImageJob import(Uint8List bytes) => _add(ImageRequest.import(bytes));
  ImageJob decode(
    String data,
    String mimeType, {
    ImageDecodeSize size = ImageDecodeSize.full,
  }) => _add(ImageRequest.decode(data, mimeType, size: size));

  ImageJob _add(ImageRequest input) {
    final job = ImageJob._(this, input);
    _queued.add(job);
    _pump();
    return job;
  }

  void _pump() {
    if (_active != null || _queued.isEmpty) return;
    final job = _active = _queued.removeFirst();
    job._state = ImageJobState.running;
    unawaited(_run(job));
  }

  Future<void> _run(ImageJob job) async {
    ImageWorker? worker;
    try {
      worker = job._worker = _start(job._input!);
      job._input = null;
      if (job._done.isCompleted) {
        worker.cancel();
      } else {
        job._deadline = Timer(timeout, () {
          job._fail(VaultException('图片处理超时，请选择较小的图片'));
          worker!.cancel();
        });
      }
      final result = worker.result.then<void>(
        job._succeed,
        onError: (Object error, StackTrace _) => job._fail(error),
      );
      await Future.wait([result, worker.exited]);
    } catch (_) {
      job._fail(VaultException('无法启动图片处理'));
      if (worker != null) {
        worker.cancel();
        await worker.exited;
      }
    } finally {
      job._deadline?.cancel();
      job._deadline = null;
      job._worker = null;
      job._input = null;
      job._release();
      _active = null;
      _pump();
    }
  }
}

class ImageJob {
  ImageJob._(this._owner, this._input) {
    unawaited(result.then<void>((_) {}, onError: (Object _, StackTrace _) {}));
  }
  final ImageJobs _owner;
  ImageRequest? _input;
  ImageWorker? _worker;
  Timer? _deadline;
  final _done = Completer<SanitizedImage>();
  final _released = Completer<void>();
  ImageJobState _state = ImageJobState.queued;
  ImageJobState get state => _state;
  Future<SanitizedImage> get result => _done.future;

  /// Queued cancellation releases immediately; running jobs wait for exit.
  Future<void> get released => _released.future;

  void _succeed(SanitizedImage value) {
    if (_done.isCompleted) return;
    _deadline?.cancel();
    _deadline = null;
    _state = ImageJobState.complete;
    _done.complete(value);
  }

  void _fail(Object error) {
    if (_done.isCompleted) return;
    _deadline?.cancel();
    _deadline = null;
    _state = error is ImageCancelled
        ? ImageJobState.cancelled
        : ImageJobState.complete;
    _done.completeError(error);
  }

  void _release() {
    if (!_released.isCompleted) _released.complete();
  }

  void cancel() {
    if (_done.isCompleted) return;
    _fail(const ImageCancelled());
    if (_owner._queued.remove(this)) {
      _input = null;
      _release();
    } else {
      _worker?.cancel();
    }
  }
}
