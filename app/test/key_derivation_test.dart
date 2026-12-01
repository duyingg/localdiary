import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:app/core/archive_crypto.dart';
import 'package:app/core/key_derivation.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final salt = Uint8List.fromList(List.generate(16, (i) => i));
  test('default crypto instances share one derivation queue', () {
    expect(
      identical(
        ArchiveCrypto(memoryPower: 12).derivationQueue,
        ArchiveCrypto(memoryPower: 16).derivationQueue,
      ),
      isTrue,
    );
  });

  test(
    'real worker preserves normalized derivation and keeps guard local',
    () async {
      final port = ReceivePort();
      final queue = KeyDerivationQueue();
      var checks = 0;
      try {
        final key = await queue.derive(
          'cafe\u0301密码',
          salt,
          memoryPower: 12,
          ensureCurrent: () {
            port.sendPort;
            checks++;
          },
        );
        final normalized = await queue.derive('café密码', salt, memoryPower: 12);
        expect(key, normalized);
        // Frozen 1.1.36 implementation, Argon2id v1.3 / t=3 / m=2^12.
        expect(
          base64Encode(key),
          'alALDEZO7pnZ1F4OnVyUeNv0qIFxy9oMOmp6dJpMrSM=',
        );
        expect(checks, greaterThan(0));
        expect(salt, List.generate(16, (i) => i));
        key.fillRange(0, key.length, 0);
        normalized.fillRange(0, normalized.length, 0);
      } finally {
        port.close();
      }
    },
  );

  test('expired queued requests do not compute and live requests retain FIFO order', () async {
    final gate = Completer<Uint8List>();
    final calls = <String>[];
    final inputs = <KeyDerivationInput>[];
    final queue = KeyDerivationQueue(
      worker: (input) async {
        calls.add(input.password);
        inputs.add(input);
        if (input.password == 'first') return gate.future;
        return Uint8List.fromList(List.filled(32, 7));
      },
    );
    var current = true;
    final first = queue.derive('first', salt, memoryPower: 12);
    final stale = queue.derive(
      'stale',
      salt,
      memoryPower: 12,
      ensureCurrent: () {
        if (!current) throw VaultException('expired');
      },
    );
    final rejection = expectLater(stale, throwsA(isA<VaultException>()));
    final next = queue.derive('next', salt, memoryPower: 12);
    expect(calls, ['first']);
    current = false;
    gate.complete(Uint8List(32));
    await first;
    await rejection;
    expect(await next, List.filled(32, 7));
    expect(calls, ['first', 'next']);
    expect(inputs.every((input) => input.salt.every((v) => v == 0)), isTrue);
    expect(salt, List.generate(16, (i) => i));
  });

  test('a stale running key is erased before the next worker starts', () async {
    final gate = Completer<Uint8List>();
    final late = Uint8List.fromList(List.filled(32, 99));
    var calls = 0, current = true;
    final queue = KeyDerivationQueue(
      worker: (input) async {
        if (++calls == 1) return gate.future;
        expect(late, List.filled(32, 0));
        return Uint8List.fromList(List.filled(32, 2));
      },
    );
    final pending = queue.derive(
      'old',
      salt,
      memoryPower: 12,
      ensureCurrent: () {
        if (!current) throw StateError('expired');
      },
    );
    final rejected = expectLater(pending, throwsStateError);
    final next = queue.derive('new', salt, memoryPower: 12);
    current = false;
    expect(calls, 1);
    gate.complete(late);
    await rejected;
    expect(await next, List.filled(32, 2));
    expect(calls, 2);
  });

  test(
    'startup and asynchronous failures release the queue and frozen salt',
    () async {
      final inputs = <KeyDerivationInput>[];
      final queue = KeyDerivationQueue(
        worker: (input) {
          inputs.add(input);
          if (input.password == 'sync') throw StateError('spawn');
          if (input.password == 'async') {
            return Future.error(StateError('worker'));
          }
          return Future.value(Uint8List.fromList(List.filled(32, 3)));
        },
      );
      await expectLater(
        queue.derive('sync', salt, memoryPower: 12),
        throwsStateError,
      );
      await expectLater(
        queue.derive('async', salt, memoryPower: 12),
        throwsStateError,
      );
      expect(
        await queue.derive('retry', salt, memoryPower: 12),
        List.filled(32, 3),
      );
      expect(inputs.every((i) => i.salt.every((v) => v == 0)), isTrue);
    },
  );

  test(
    'salt is frozen on submission and accepted keys belong to the caller',
    () async {
      final gate = Completer<Uint8List>();
      final callerSalt = Uint8List.fromList(salt);
      final owned = Uint8List.fromList(List.filled(32, 4));
      var calls = 0;
      final queue = KeyDerivationQueue(
        worker: (input) async {
          if (++calls == 1) return gate.future;
          expect(input.salt, salt);
          return owned;
        },
      );
      final first = queue.derive('first', salt, memoryPower: 12);
      var current = true;
      final second = queue.derive(
        'second',
        callerSalt,
        memoryPower: 12,
        ensureCurrent: () {
          if (!current) throw StateError('expired');
        },
      );
      callerSalt.fillRange(0, callerSalt.length, 0);
      gate.complete(Uint8List(32));
      await first;
      expect(identical(await second, owned), isTrue);
      current = false;
      expect(owned, List.filled(32, 4));
    },
  );

  test('invalid input and expired callers never enter a worker', () async {
    var calls = 0;
    final queue = KeyDerivationQueue(
      worker: (_) async {
        calls++;
        return Uint8List(32);
      },
    );
    await expectLater(
      queue.derive('x', [1], memoryPower: 12),
      throwsArgumentError,
    );
    await expectLater(
      queue.derive('x', salt, memoryPower: 21),
      throwsArgumentError,
    );
    await expectLater(
      queue.derive(
        'x',
        salt,
        memoryPower: 12,
        ensureCurrent: () => throw StateError('expired'),
      ),
      throwsStateError,
    );
    expect(calls, 0);
  });

  test(
    'malformed worker output is erased and does not poison the queue',
    () async {
      final invalid = Uint8List.fromList([1, 2, 3]);
      var calls = 0;
      final queue = KeyDerivationQueue(
        worker: (_) async => ++calls == 1 ? invalid : Uint8List(32),
      );
      await expectLater(
        queue.derive('bad', salt, memoryPower: 12),
        throwsStateError,
      );
      expect(invalid, [0, 0, 0]);
      expect(await queue.derive('retry', salt, memoryPower: 12), hasLength(32));
    },
  );
}
