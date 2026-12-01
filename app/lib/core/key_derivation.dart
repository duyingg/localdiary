import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:argon2/argon2.dart';

import 'credential_input.dart';

typedef KeyDerivationInput = ({
  String password,
  Uint8List salt,
  int memoryPower,
});

/// Borrows input until completion; returns an independently owned key.
typedef KeyDerivationWorker = Future<Uint8List> Function(KeyDerivationInput);

/// One Argon2 working set at a time per calling isolate. Expired queued work
/// never starts a worker. Running work is awaited, not killed or raced: its
/// late key is erased before the queue position and caller's file lock release.
class KeyDerivationQueue {
  KeyDerivationQueue({this.worker = deriveKeyInBackground});
  static final shared = KeyDerivationQueue();
  final KeyDerivationWorker worker;
  Future<void>? _tail;

  Future<Uint8List> derive(
    String password,
    List<int> salt, {
    required int memoryPower,
    void Function()? ensureCurrent,
  }) async {
    ensureCurrent?.call();
    _validateParameters(salt, memoryPower);
    final normalized = CredentialInput.material(password);
    final input = (
      password: normalized,
      salt: Uint8List.fromList(salt),
      memoryPower: memoryPower,
    );
    final previous = _tail;
    final done = Completer<void>();
    _tail = done.future;
    Uint8List? key;
    var accepted = false;
    try {
      if (previous != null) await previous;
      ensureCurrent?.call();
      key = await worker(input);
      if (key.length != 32) throw StateError('KDF 返回的密钥长度无效');
      ensureCurrent?.call();
      accepted = true;
      return key;
    } finally {
      if (!accepted) key?.fillRange(0, key.length, 0);
      input.salt.fillRange(0, input.salt.length, 0);
      if (identical(_tail, done.future)) _tail = null;
      done.complete();
    }
  }
}

// Only value inputs cross the worker boundary. The validity callback, session,
// queue, filesystem and UI remain in the calling isolate.
Future<Uint8List> deriveKeyInBackground(KeyDerivationInput input) async {
  _validateParameters(input.salt, input.memoryPower);
  final checked = (
    password: CredentialInput.material(input.password),
    salt: input.salt,
    memoryPower: input.memoryPower,
  );
  return Isolate.run(() => _deriveKey(checked));
}

void _validateParameters(List<int> salt, int memoryPower) {
  if (salt.length != 16 || salt.any((value) => value < 0 || value > 255)) {
    throw ArgumentError('KDF 盐格式无效');
  }
  if (memoryPower < 12 || memoryPower > 20) {
    throw ArgumentError('KDF 内存参数无效');
  }
}

Uint8List _deriveKey(KeyDerivationInput input) {
  Uint8List? password;
  Uint8List? result;
  var completed = false;
  try {
    password = utf8.encode(input.password);
    final parameters = Argon2Parameters(
      Argon2Parameters.ARGON2_id,
      input.salt,
      version: Argon2Parameters.ARGON2_VERSION_13,
      iterations: 3,
      lanes: 1,
      memoryPowerOf2: input.memoryPower,
    );
    final generator = Argon2BytesGenerator()..init(parameters);
    result = Uint8List(32);
    generator.generateBytes(password, result, 0, 32);
    completed = true;
    return result;
  } finally {
    password?.fillRange(0, password.length, 0);
    input.salt.fillRange(0, input.salt.length, 0);
    if (!completed) result?.fillRange(0, result.length, 0);
  }
}
