import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'archive_crypto.dart';
import 'vault_exception.dart';
import 'visible_package.dart';
import 'visible_package_codec.dart';

/// Takes ownership of the derived key. Only values cross the worker boundary;
/// the password, KDF queue, source handle and validity callback stay with host.
class PackageDecodeRequest {
  PackageDecodeRequest({
    required this.header,
    required this.key,
    required this.maxEntryBytes,
    required this.maxEntries,
  });
  final VisiblePackageHeader header;
  final Uint8List key;
  final int maxEntryBytes, maxEntries;

  void dispose() => key.fillRange(0, key.length, 0);
}

class PackageDecodeCancelled extends VaultException {
  PackageDecodeCancelled() : super('资料包读取已取消');
}

typedef PackageDecodeLauncher = PackageDecodeJob Function(
  PackageDecodeRequest request, {
  required PackageRead read,
  void Function()? ensureCurrent,
});

/// One decoder per package. Completion includes worker cleanup and any host
/// read still in flight, so the caller can then close its original file handle.
abstract interface class PackageDecodeJob {
  static PackageDecodeJob start(
    PackageDecodeRequest request, {
    required PackageRead read,
    void Function()? ensureCurrent,
  }) => _IsolatePackageDecodeJob(request, read, ensureCurrent);
  Future<VisiblePackage> get result;
  void cancel();
}

class _IsolatePackageDecodeJob implements PackageDecodeJob {
  _IsolatePackageDecodeJob(this._request, this._read, this._ensureCurrent) {
    _port.listen(_receive);
    result = _run();
  }
  final PackageDecodeRequest _request;
  final PackageRead _read;
  final void Function()? _ensureCurrent;
  final _port = ReceivePort();
  SendPort? _cancellation;
  Future<void>? _pending;
  Object? _failure;
  StackTrace? _trace;
  bool _cancelled = false, _settling = false, _settled = false;
  int _offset = VisiblePackageCodec.headerBytes;
  @override
  late final Future<VisiblePackage> result;

  void _check() {
    if (_cancelled) throw PackageDecodeCancelled();
    _ensureCurrent?.call();
  }

  @override
  void cancel() {
    if (_settled || _cancelled) return;
    _cancelled = true;
    _cancellation?.send(null);
  }

  void _fail(Object error, StackTrace trace) {
    _failure ??= error;
    _trace ??= trace;
    cancel();
  }

  void _receive(Object? message) {
    if (message is SendPort) {
      _cancellation = message;
      if (_cancelled || _settling) message.send(null);
      return;
    }
    if (message is! (int, int, SendPort)) {
      _fail(StateError('资料包工作任务消息无效'), StackTrace.current);
      return;
    }
    final (offset, count, reply) = message;
    if (_settling || _cancelled) {
      reply.send(null);
      return;
    }
    if (_pending != null) {
      _fail(StateError('资料包工作任务重复读取'), StackTrace.current);
      reply.send(null);
      return;
    }
    // Acknowledge only after releasing the request slot. The worker may send
    // its next request immediately, even when the host's microtasks are gated
    // by a UI scheduler. Completion still includes any outstanding host read.
    late final Future<void> pending;
    pending = _serve(offset, count).then((response) {
      if (identical(_pending, pending)) _pending = null;
      reply.send(response);
    });
    _pending = pending;
  }

  Future<Object?> _serve(int offset, int count) async {
    try {
      _check();
      if (offset == -1 && count == 0) {
        return true; // Yield/check between entries, including final return.
      }
      if (offset != _offset ||
          count <= 0 ||
          count > VisiblePackageCodec.chunkBytes + ArchiveCrypto.overhead ||
          offset + count > _request.header.fileBytes) {
        throw StateError('资料包工作任务读取范围无效');
      }
      final bytes = await _read(offset, count);
      _check();
      if (bytes.length != count) throw VaultException('资料包读取不完整');
      _offset += count;
      return TransferableTypedData.fromList([bytes]);
    } catch (error, trace) {
      _fail(error, trace);
      return null;
    }
  }

  Future<VisiblePackage> _run() async {
    VisiblePackage? decoded;
    Object? failure;
    StackTrace? trace;
    try {
      _check();
      decoded = await _launch(_request, _port.sendPort);
    } catch (error, stack) {
      failure = error;
      trace = stack;
    } finally {
      _settling = true;
      await _pending;
      _settled = true;
      _port.close();
      _request.dispose();
    }
    // Preserve host exceptions (including session cancellation and I/O errors)
    // without trying to send arbitrary local objects through an isolate.
    if (_failure != null) Error.throwWithStackTrace(_failure!, _trace!);
    _check();
    if (failure != null) Error.throwWithStackTrace(failure, trace!);
    if (_offset != _request.header.fileBytes) {
      throw VaultException('资料包读取不完整');
    }
    return decoded!;
  }
}

Future<VisiblePackage> _launch(PackageDecodeRequest request, SendPort host) =>
    Isolate.run(() => _decode(request, host));

Future<VisiblePackage> _decode(
  PackageDecodeRequest request,
  SendPort host,
) async {
  final cancellation = ReceivePort();
  final cancelled = Completer<void>();
  cancellation.listen((_) {
    if (!cancelled.isCompleted) cancelled.complete();
  });
  host.send(cancellation.sendPort);
  void check() {
    if (cancelled.isCompleted) throw PackageDecodeCancelled();
  }

  Future<Object?> pull(int offset, int count) async {
    check();
    final reply = ReceivePort();
    try {
      host.send((offset, count, reply.sendPort));
      final message = await Future.any<Object?>([
        reply.first,
        cancelled.future.then((_) => null),
      ]);
      check();
      if (message == null) throw PackageDecodeCancelled();
      return message;
    } finally {
      reply.close();
    }
  }

  try {
    return await VisiblePackageCodec(
      ArchiveCrypto(memoryPower: request.header.memoryPower),
      maxEntryBytes: request.maxEntryBytes,
    ).decodeWithKey(
      header: request.header,
      key: request.key,
      maxEntries: request.maxEntries,
      ensureCurrent: check,
      checkpoint: () async {
        if (await pull(-1, 0) != true) throw StateError('资料包检查点无效');
      },
      read: (offset, count) async {
        final bytes = await pull(offset, count);
        if (bytes is! TransferableTypedData) throw StateError('资料包读取结果无效');
        return bytes.materialize().asUint8List();
      },
    );
  } finally {
    request.dispose();
    cancellation.close();
  }
}
