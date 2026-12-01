import 'dart:async';
import 'dart:typed_data';

import 'package:app/core/vault_exception.dart';
import 'package:app/ui/file_inputs.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/transfer_fixture.dart';

void main() {
  test('small input streams exact bytes and counts actual size', () async {
    StreamSelection source() => StreamSelection(() async* {
      yield Uint8List.fromList([1, 2]);
      yield Uint8List(0);
      yield Uint8List.fromList([3, 4]);
    }, size: 1);
    expect(await readPrivateFile(source(), maxBytes: 4), [1, 2, 3, 4]);
    await expectLater(
      readPrivateFile(source(), maxBytes: 3),
      throwsA(isA<VaultException>()),
    );
  });

  test(
    'invalid limit, declared oversize and stale owner never open input',
    () async {
      var opened = 0;
      final source = StreamSelection(() {
        opened++;
        return const Stream.empty();
      }, size: 12);
      await expectLater(
        readPrivateFile(source, maxBytes: -1),
        throwsArgumentError,
      );
      await expectLater(
        readPrivateFile(source, maxBytes: 11),
        throwsA(isA<VaultException>()),
      );
      await expectLater(
        readPrivateFile(
          source,
          maxBytes: 12,
          ensureCurrent: () => throw StateError('stale'),
        ),
        throwsStateError,
      );
      expect(opened, 0);
    },
  );

  test(
    'cancellation releases a pending read despite native cancel hanging',
    () async {
      final listened = Completer<void>();
      final cancel = Completer<void>();
      final release = Completer<void>();
      var cancelled = 0;
      final stream = StreamController<Uint8List>(
        onListen: listened.complete,
        onCancel: () {
          cancelled++;
          return release.future;
        },
      );
      final read = readPrivateFile(
        StreamSelection(() => stream.stream),
        maxBytes: 10,
        cancelled: cancel.future,
      );
      final check = expectLater(read, throwsA(isA<TransferCancelled>()));
      await listened.future;
      stream.add(Uint8List.fromList([1]));
      await Future<void>.delayed(Duration.zero);
      cancel.complete();
      await check.timeout(const Duration(seconds: 2));
      expect(cancelled, 1);
      release.complete();
      await stream.close();
    },
  );

  test('timeout releases a stalled input and a new read can succeed', () async {
    final release = Completer<void>();
    final stream = StreamController<Uint8List>(onCancel: () => release.future);
    await expectLater(
      readPrivateFile(
        StreamSelection(() => stream.stream),
        maxBytes: 10,
        inputTimeout: const Duration(milliseconds: 10),
      ),
      throwsA(isA<TimeoutException>()),
    );
    expect(
      await readPrivateFile(
        StreamSelection(() => Stream.value(Uint8List.fromList([9]))),
        maxBytes: 1,
      ),
      [9],
    );
    release.complete();
    await stream.close();
  });

  test(
    'stream errors and stale completion do not return a partial buffer',
    () async {
      await expectLater(
        readPrivateFile(
          StreamSelection(() async* {
            yield Uint8List.fromList([1]);
            throw StateError('read failed');
          }),
          maxBytes: 5,
        ),
        throwsStateError,
      );
      var current = true;
      await expectLater(
        readPrivateFile(
          StreamSelection(() async* {
            yield Uint8List.fromList([1]);
            current = false;
          }),
          maxBytes: 5,
          ensureCurrent: () {
            if (!current) throw StateError('stale');
          },
        ),
        throwsStateError,
      );
    },
  );
}
