import 'dart:async';
import 'dart:typed_data';

import 'package:app/core/image_jobs.dart';
import 'package:app/core/image_processing.dart';
import 'package:app/core/image_worker.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/image_fixtures.dart';

class ControlledWorker implements ImageWorker {
  ControlledWorker({this.cancelCompletesResult = true});
  final bool cancelCompletesResult;
  final answer = Completer<SanitizedImage>();
  final exit = Completer<void>();
  var stops = 0;
  @override
  Future<SanitizedImage> get result => answer.future;
  @override
  Future<void> get exited => exit.future;
  @override
  void cancel() {
    if (stops != 0) return;
    stops++;
    if (cancelCompletesResult && !answer.isCompleted) {
      answer.completeError(const ImageCancelled());
    }
  }

  void succeed() {
    answer.complete(SanitizedImage('raw/rgba', Uint8List(4), 1, 1));
  }

  void finish() {
    succeed();
    exit.complete();
  }
}

Future<void> turn() => Future<void>.delayed(Duration.zero);

void main() {
  test(
    'settle waits for queued work as well as the current worker exit',
    () async {
      final firstWorker = ControlledWorker();
      final secondWorker = ControlledWorker();
      var launches = 0;
      final jobs = ImageJobs(
        start: (_) => ++launches == 1 ? firstWorker : secondWorker,
      );
      jobs.import(pngFixture());
      jobs.import(pngFixture());
      var settled = false;
      final barrier = jobs.settle().then((_) => settled = true);
      firstWorker.finish();
      await turn();
      expect(settled, isFalse);
      secondWorker.succeed();
      await turn();
      expect(settled, isFalse);
      secondWorker.exit.complete();
      await barrier;
      expect(settled, isTrue);
      await jobs.settle();
    },
  );

  for (final failure in [false, true]) {
    test(
      'completed result failure=$failure retains its slot until exit',
      () async {
        final firstWorker = ControlledWorker();
        final secondWorker = ControlledWorker();
        var launches = 0;
        final jobs = ImageJobs(
          start: (_) => ++launches == 1 ? firstWorker : secondWorker,
        );
        final first = jobs.import(pngFixture());
        final second = jobs.import(pngFixture());
        var released = false;
        unawaited(first.released.then((_) => released = true));
        if (failure) {
          firstWorker.answer.completeError(StateError('decode'));
          await expectLater(first.result, throwsStateError);
        } else {
          firstWorker.succeed();
          await first.result;
        }
        await turn();
        expect(released, isFalse);
        expect(second.state, ImageJobState.queued);
        expect(launches, 1);
        firstWorker.exit.complete();
        await first.released;
        expect(launches, 2);
        expect(second.state, ImageJobState.running);
        secondWorker.finish();
        await second.result;
        await second.released;
      },
    );
  }

  test(
    'cancel returns promptly while the successor waits for actual exit',
    () async {
      final firstWorker = ControlledWorker();
      final secondWorker = ControlledWorker();
      var launches = 0;
      final jobs = ImageJobs(
        start: (_) => ++launches == 1 ? firstWorker : secondWorker,
      );
      final first = jobs.import(pngFixture());
      final second = jobs.import(pngFixture());
      first.cancel();
      first.cancel();
      await expectLater(first.result, throwsA(isA<ImageCancelled>()));
      await turn();
      expect(firstWorker.stops, 1);
      expect(second.state, ImageJobState.queued);
      expect(launches, 1);
      firstWorker.exit.complete();
      await first.released;
      secondWorker.finish();
      await second.result;
      await second.released;
      expect(first.state, ImageJobState.cancelled);
    },
  );

  test(
    'queued cancellation releases its input without spawning a worker',
    () async {
      final firstWorker = ControlledWorker();
      final lastWorker = ControlledWorker();
      var launches = 0;
      final jobs = ImageJobs(
        start: (_) => ++launches == 1 ? firstWorker : lastWorker,
      );
      final first = jobs.import(pngFixture());
      final removed = jobs.import(pngFixture());
      final last = jobs.import(pngFixture());
      removed.cancel();
      await removed.released;
      await expectLater(removed.result, throwsA(isA<ImageCancelled>()));
      expect(launches, 1);
      firstWorker.finish();
      await first.released;
      expect(launches, 2);
      lastWorker.finish();
      await last.released;
    },
  );

  test(
    'timeout reports failure but cannot reuse an unacknowledged slot',
    () async {
      final firstWorker = ControlledWorker();
      var launches = 0;
      final jobs = ImageJobs(
        timeout: Duration.zero,
        start: (_) {
          if (++launches == 1) return firstWorker;
          return ControlledWorker()..finish();
        },
      );
      final first = jobs.import(pngFixture());
      final second = jobs.import(pngFixture());
      await expectLater(
        first.result,
        throwsA(
          isA<VaultException>().having(
            (e) => e.toString(),
            'reason',
            contains('超时'),
          ),
        ),
      );
      expect(firstWorker.stops, 1);
      expect(second.state, ImageJobState.queued);
      expect(launches, 1);
      firstWorker.exit.complete();
      await first.released;
      await second.result;
      await second.released;
      expect(launches, 2);
    },
  );

  test(
    'a delivered result stops its processing deadline while waiting for exit',
    () async {
      final worker = ControlledWorker();
      final jobs = ImageJobs(timeout: Duration.zero, start: (_) => worker);
      final job = jobs.import(pngFixture());
      worker.succeed();
      final value = await job.result;
      await turn();
      expect(worker.stops, 0);
      expect(identical(await job.result, value), isTrue);
      expect(job.state, ImageJobState.complete);
      worker.exit.complete();
      await job.released;
    },
  );

  test(
    'late result after cancellation is ignored until its worker exits',
    () async {
      final worker = ControlledWorker(cancelCompletesResult: false);
      var launches = 0;
      final jobs = ImageJobs(
        start: (_) {
          if (++launches == 1) return worker;
          return ControlledWorker()..finish();
        },
      );
      final first = jobs.import(pngFixture());
      final second = jobs.import(pngFixture());
      first.cancel();
      await expectLater(first.result, throwsA(isA<ImageCancelled>()));
      worker.succeed();
      await turn();
      expect(first.state, ImageJobState.cancelled);
      expect(second.state, ImageJobState.queued);
      worker.exit.complete();
      await first.released;
      await second.result;
      await second.released;
    },
  );

  test(
    'launcher failure releases a slot and does not poison later work',
    () async {
      var launches = 0;
      final jobs = ImageJobs(
        start: (_) {
          if (++launches == 1) throw StateError('cannot spawn');
          return ControlledWorker()..finish();
        },
      );
      final first = jobs.import(pngFixture());
      final second = jobs.import(pngFixture());
      await expectLater(first.result, throwsA(isA<VaultException>()));
      await first.released;
      expect((await second.result).width, 1);
      await second.released;
    },
  );
}
