import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:app/core/image_import.dart';
import 'package:app/core/image_envelope.dart';
import 'package:app/core/image_jobs.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/image_fixtures.dart';

void main() {
  test(
    'workers snapshot source, serialize jobs and return bounded RGBA',
    () async {
      final jobs = ImageJobs();
      final bytes = pngFixture();
      final first = jobs.import(bytes);
      final second = jobs.decode(base64Encode(bytes), 'image/png');
      bytes.fillRange(0, bytes.length, 0);
      expect(first.state, ImageJobState.running);
      expect(second.state, ImageJobState.queued);
      expect((await first.result).mimeType, 'image/png');
      final decoded = await second.result;
      expect((decoded.width, decoded.height), (2, 3));
      expect(decoded.bytes.length, 24);
      expect(decoded.mimeType, 'raw/rgba');
    },
  );

  test('cancelling running and queued work allows the next worker', () async {
    final jobs = ImageJobs();
    final first = jobs.import(pngFixture());
    final second = jobs.import(pngFixture());
    final third = jobs.import(pngFixture());
    first.cancel();
    second.cancel();
    await expectLater(first.result, throwsA(isA<ImageCancelled>()));
    await expectLater(second.result, throwsA(isA<ImageCancelled>()));
    expect(first.state, ImageJobState.cancelled);
    expect(second.state, ImageJobState.cancelled);
    expect((await third.result).width, 2);
  });

  test('worker failure releases its queue slot', () async {
    final jobs = ImageJobs();
    final bad = jobs.import(Uint8List.fromList([1, 2, 3]));
    final good = jobs.import(pngFixture());
    await expectLater(bad.result, throwsA(isA<VaultException>()));
    expect((await good.result).height, 3);
  });

  test('encoded display rejects noncanonical text inside the worker and drains its queue', () async {
    final jobs = ImageJobs();
    final data = base64Encode(pngFixture());
    final bad = jobs.decode('%69${data.substring(1)}', 'image/png');
    final good = jobs.decode(data, 'image/png');
    await expectLater(bad.result, throwsA(isA<VaultException>()));
    expect((await good.result).bytes.length, 24);
  });

  test(
    'encoded display checks admission size and media type before queuing',
    () {
      final jobs = ImageJobs();
      expect(() => jobs.decode('', 'image/png'), throwsFormatException);
      expect(
        () => jobs.decode(
          'a' * (ImageLimits.storedEncodedChars + 1),
          'image/png',
        ),
        throwsFormatException,
      );
      expect(
        () => jobs.decode(base64Encode(pngFixture()), 'image/gif'),
        throwsFormatException,
      );
    },
  );

  test('stored media type is checked against the decoded container', () async {
    final job = ImageJobs().decode(base64Encode(pngFixture()), 'image/jpeg');
    await expectLater(job.result, throwsA(isA<VaultException>()));
  });

  test('deadline fails work and drains queued jobs without hanging', () async {
    final jobs = ImageJobs(timeout: Duration.zero);
    final results = [jobs.import(pngFixture()), jobs.import(pngFixture())];
    for (final job in results) {
      await expectLater(
        job.result,
        throwsA(
          isA<VaultException>().having(
            (e) => e.toString(),
            'reason',
            contains('超时'),
          ),
        ),
      );
    }
    expect(results.every((job) => job.state == ImageJobState.complete), isTrue);
  });

  test('duplicate import taps coalesce and accept once', () async {
    final picker = Completer<Uint8List?>();
    final owner = ImageImport();
    var calls = 0, accepted = 0;
    final result = owner.start(
      select: () {
        calls++;
        return picker.future;
      },
      accept: (_) => accepted++,
    );
    final duplicate = owner.start(
      select: () async {
        calls++;
        return null;
      },
      accept: (_) => accepted++,
    );
    expect(identical(result, duplicate), isTrue);
    expect(owner.busy, isTrue);
    picker.complete(pngFixture());
    await result;
    expect(calls, 1);
    expect(accepted, 1);
    expect(owner.busy, isFalse);
    owner.dispose();
  });

  test(
    'cancel completes pending selection and ignores late picker errors',
    () async {
      final picker = Completer<Uint8List?>();
      final owner = ImageImport();
      var accepted = 0;
      final pending = owner.start(
        select: () => picker.future,
        accept: (_) => accepted++,
      );
      owner.cancel();
      await pending;
      picker.completeError(StateError('native picker closed late'));
      await Future<void>.delayed(Duration.zero);
      expect(accepted, 0);
      expect(owner.busy, isFalse);
      await owner.start(
        select: () async => pngFixture(),
        accept: (_) => accepted++,
      );
      expect(accepted, 1);
      owner.dispose();
    },
  );

  test(
    'dispose invalidates a late result without notifying or accepting',
    () async {
      final picker = Completer<Uint8List?>();
      var notices = 0, accepted = 0;
      final owner = ImageImport(onChanged: () => notices++);
      final pending = owner.start(
        select: () => picker.future,
        accept: (_) => accepted++,
      );
      owner.dispose();
      await pending;
      picker.complete(pngFixture());
      await Future<void>.delayed(Duration.zero);
      expect(accepted, 0);
      expect(notices, 1);
      await expectLater(
        owner.start(select: () async => null, accept: (_) {}),
        throwsA(isA<ImageCancelled>()),
      );
    },
  );

  test('processing errors clear busy state and permit retry', () async {
    final owner = ImageImport();
    final failed = owner.start(
      select: () async => Uint8List.fromList([1]),
      accept: (_) => fail('invalid accepted'),
    );
    await expectLater(failed, throwsA(isA<VaultException>()));
    expect(owner.busy, isFalse);
    var accepted = 0;
    await owner.start(
      select: () async => pngFixture(),
      accept: (_) => accepted++,
    );
    expect(accepted, 1);
    owner.dispose();
  });

  test(
    'cancelled processing and late old selection cannot clear a new import',
    () async {
      final owner = ImageImport();
      var accepted = 0;
      final first = owner.start(
        select: () async => pngFixture(),
        accept: (_) => accepted++,
      );
      await Future<void>.value();
      owner.cancel();
      await first;
      final oldPicker = Completer<Uint8List?>();
      final old = owner.start(
        select: () => oldPicker.future,
        accept: (_) => accepted++,
      );
      owner.cancel();
      await old;
      final newPicker = Completer<Uint8List?>();
      final current = owner.start(
        select: () => newPicker.future,
        accept: (_) => accepted++,
      );
      oldPicker.complete(pngFixture());
      await Future<void>.value();
      expect(owner.busy, isTrue);
      expect(accepted, 0);
      newPicker.complete(pngFixture());
      await current;
      expect(accepted, 1);
      owner.dispose();
    },
  );
}
