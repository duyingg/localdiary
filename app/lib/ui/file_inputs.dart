import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

import '../core/vault_exception.dart';

/// Copies into a caller-owned staging file without retaining the complete file.
Future<void> copyPrivateFile(
  PlatformFile file,
  File destination, {
  required int maxBytes,
  void Function()? ensureCurrent,
  Future<void>? cancelled,
  Duration inputTimeout = const Duration(seconds: 30),
}) async {
  final input = _PrivateFileInput(
    file,
    maxBytes: maxBytes,
    ensureCurrent: ensureCurrent,
    cancelled: cancelled,
    inputTimeout: inputTimeout,
  );
  RandomAccessFile? output;
  try {
    output = await destination.open(mode: FileMode.writeOnly);
    while (true) {
      final chunk = await input.next();
      if (chunk == null) break;
      for (var start = 0; start < chunk.length; start += 64 * 1024) {
        input.ensureCurrent();
        final end = start + 64 * 1024 < chunk.length
            ? start + 64 * 1024
            : chunk.length;
        await output.writeFrom(chunk, start, end);
      }
    }
    input.ensureCurrent();
    await output.flush();
  } finally {
    input.close();
    await output?.close();
  }
}

/// One bounded stream reader shared by in-memory input and staging copies.
/// Stop accepting input without waiting for a stalled native onCancel callback.
class _PrivateFileInput {
  _PrivateFileInput(
    this.file, {
    required this.maxBytes,
    required this.inputTimeout,
    void Function()? ensureCurrent,
    Future<void>? cancelled,
  }) : _check = ensureCurrent {
    if (maxBytes < 0) throw ArgumentError.value(maxBytes, 'maxBytes');
    if (inputTimeout <= Duration.zero) {
      throw ArgumentError.value(inputTimeout, 'inputTimeout');
    }
    this.ensureCurrent();
    if ((file.lengthSync() ?? 0) > maxBytes) {
      throw VaultException('选择的文件过大');
    }
    // Only one listener per reader, never one retained listener per chunk.
    cancelled?.then((_) => close());
  }
  final PlatformFile file;
  final int maxBytes;
  final Duration inputTimeout;
  final void Function()? _check;
  StreamIterator<Uint8List>? _input;
  Completer<bool>? _waiting;
  bool _closed = false;
  int _count = 0;

  void ensureCurrent() {
    if (_closed) throw TransferCancelled();
    _check?.call();
  }

  Future<Uint8List?> next() async {
    ensureCurrent();
    final input = _input ??= StreamIterator(file.readAsByteStream());
    final pending = Completer<bool>();
    _waiting = pending;
    final timer = Timer(inputTimeout, () {
      if (!pending.isCompleted) {
        pending.completeError(TimeoutException('等待文件数据超时', inputTimeout));
      }
    });
    try {
      input.moveNext().then(
        (value) {
          if (!pending.isCompleted) pending.complete(value);
        },
        onError: (Object error, StackTrace trace) {
          if (!pending.isCompleted) pending.completeError(error, trace);
        },
      );
      final available = await pending.future;
      ensureCurrent();
      if (!available) return null;
      final chunk = input.current;
      _count += chunk.length;
      if (_count > maxBytes) throw VaultException('选择的文件过大');
      return chunk;
    } finally {
      timer.cancel();
      _waiting = null;
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    final pending = _waiting;
    if (pending != null && !pending.isCompleted) {
      pending.completeError(TransferCancelled());
    }
    final input = _input;
    _input = null;
    if (input != null) {
      unawaited(Future<void>.sync(input.cancel).catchError((Object _) {}));
    }
  }
}

Future<Uint8List> readPrivateFile(
  PlatformFile file, {
  required int maxBytes,
  void Function()? ensureCurrent,
  Future<void>? cancelled,
  Duration inputTimeout = const Duration(seconds: 30),
}) async {
  final input = _PrivateFileInput(
    file,
    maxBytes: maxBytes,
    ensureCurrent: ensureCurrent,
    cancelled: cancelled,
    inputTimeout: inputTimeout,
  );
  final builder = BytesBuilder(copy: false);
  try {
    while (true) {
      final chunk = await input.next();
      if (chunk == null) return builder.takeBytes();
      builder.add(chunk);
    }
  } finally {
    builder.clear();
    input.close();
  }
}
