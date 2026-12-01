import 'dart:convert';
import 'dart:typed_data';

import 'package:app/core/image_jobs.dart';
import 'package:app/core/image_worker.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/image_fixtures.dart';

void main() {
  test('real worker returns pixels and acknowledges exit', () async {
    final worker = ImageWorker.start(
      ImageRequest.decode(base64Encode(pngFixture()), 'image/png'),
    );
    final result = await worker.result;
    expect(result.mimeType, 'raw/rgba');
    expect(result.bytes.take(4), [0, 0, 255, 255]);
    worker.cancel(); // A result already delivered remains successful.
    await worker.exited;
    expect(identical(await worker.result, result), isTrue);
  });

  test('real decode error also acknowledges worker exit', () async {
    final worker = ImageWorker.start(
      ImageRequest.import(Uint8List.fromList([1, 2, 3])),
    );
    await expectLater(worker.result, throwsA(isA<VaultException>()));
    await worker.exited;
  });

  test(
    'cancelling before a spawn handle arrives still waits for real exit',
    () async {
      for (var i = 0; i < 12; i++) {
        final worker = ImageWorker.start(ImageRequest.import(pngFixture()));
        worker.cancel();
        worker.cancel();
        await expectLater(worker.result, throwsA(isA<ImageCancelled>()));
        await worker.exited;
      }
    },
  );

  test(
    'untransferable reused input fails spawning without leaking a release wait',
    () async {
      final request = ImageRequest.import(pngFixture());
      final first = ImageWorker.start(request);
      await first.result;
      await first.exited;
      final reused = ImageWorker.start(request);
      await expectLater(reused.result, throwsA(isA<VaultException>()));
      await reused.exited;
      final fresh = ImageWorker.start(ImageRequest.import(pngFixture()));
      expect((await fresh.result).width, 2);
      await fresh.exited;
    },
  );

  test(
    'real cancellation burst releases all slots before a fresh decode',
    () async {
      final jobs = ImageJobs();
      final cancelled = [
        for (var i = 0; i < 24; i++) jobs.import(pngFixture()),
      ];
      for (final job in cancelled) {
        job.cancel();
      }
      await Future.wait(
        cancelled.map(
          (job) => expectLater(job.result, throwsA(isA<ImageCancelled>())),
        ),
      );
      await Future.wait(cancelled.map((job) => job.released));
      final fresh = jobs.decode(
        base64Encode(pngFixture(width: 7)),
        'image/png',
      );
      expect((await fresh.result).width, 7);
      await fresh.released;
    },
  );
}
