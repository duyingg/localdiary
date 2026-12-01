import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'image_envelope.dart';
import 'image_processing.dart';
import 'image_preview.dart';
import 'vault_exception.dart';

class ImageCancelled implements Exception {
  const ImageCancelled();
}

sealed class ImageRequest {
  ImageRequest();

  factory ImageRequest.import(Uint8List bytes) {
    if (bytes.isEmpty || bytes.length > ImageLimits.inputBytes) {
      throw const FormatException('图片文件为空或超过容量');
    }
    return _ImportBytes(TransferableTypedData.fromList([bytes]));
  }

  factory ImageRequest.decode(
    String data,
    String mimeType, {
    ImageDecodeSize size = ImageDecodeSize.full,
  }) {
    if (data.isEmpty || data.length > ImageLimits.storedEncodedChars) {
      throw const FormatException('图片编码超过容量');
    }
    if (mimeType != 'image/jpeg' && mimeType != 'image/png') {
      throw const FormatException('只支持 JPEG 或 PNG 图片');
    }
    return _StoredImage(data, mimeType, size);
  }
}

final class _ImportBytes extends ImageRequest {
  _ImportBytes(this.data);
  final TransferableTypedData data;
}

final class _StoredImage extends ImageRequest {
  _StoredImage(this.data, this.mimeType, this.size);
  final String data, mimeType;
  final ImageDecodeSize size;
}

typedef ImageWorkerLauncher = ImageWorker Function(ImageRequest input);

/// Result availability and isolate exit are separate boundaries. Cancellation
/// completes result promptly; exited waits for the runtime's exit notification.
abstract interface class ImageWorker {
  static ImageWorker start(ImageRequest input) => _IsolateImageWorker(input);
  Future<SanitizedImage> get result;
  Future<void> get exited;
  void cancel();
}

class _IsolateImageWorker implements ImageWorker {
  _IsolateImageWorker(ImageRequest input) {
    // Result, error and exit handlers are installed before the worker can run.
    _port.listen(_message);
    unawaited(result.then<void>((_) {}, onError: (Object _, StackTrace _) {}));
    unawaited(_spawn(input));
  }
  final _port = ReceivePort();
  final _result = Completer<SanitizedImage>();
  final _exit = Completer<void>();
  Isolate? _isolate;
  bool _cancelled = false;
  @override
  Future<SanitizedImage> get result => _result.future;
  @override
  Future<void> get exited => _exit.future;

  Future<void> _spawn(ImageRequest input) async {
    try {
      final isolate = await Isolate.spawn(
        _imageWorker,
        (input, _port.sendPort),
        onError: _port.sendPort,
        onExit: _port.sendPort,
        errorsAreFatal: true,
        debugName: 'diary-image',
      );
      if (_exit.isCompleted) return;
      _isolate = isolate;
      if (_cancelled) isolate.kill(priority: Isolate.immediate);
    } catch (_) {
      _fail(VaultException('无法启动图片处理'));
      _finishExit(); // A failed spawn has no isolate to wait for.
    }
  }

  void _message(dynamic message) {
    if (message == null) {
      _fail(VaultException('图片处理提前结束'));
      _finishExit();
      return;
    }
    if (_result.isCompleted) return;
    if (message is (String, int, int, int, int, TransferableTypedData)) {
      try {
        _result.complete(
          SanitizedImage(
            message.$1,
            message.$6.materialize().asUint8List(),
            message.$2,
            message.$3,
            sourceWidth: message.$4,
            sourceHeight: message.$5,
          ),
        );
      } catch (_) {
        _fail(VaultException('图片处理结果无效'));
      }
    } else {
      _fail(VaultException(message is String ? message : '图片处理失败'));
    }
  }

  void _fail(Object error) {
    if (!_result.isCompleted) _result.completeError(error);
  }

  void _finishExit() {
    if (_exit.isCompleted) return;
    _isolate = null;
    _port.close();
    _exit.complete();
  }

  @override
  void cancel() {
    if (_exit.isCompleted || _cancelled) return;
    _cancelled = true;
    _fail(const ImageCancelled());
    _isolate?.kill(priority: Isolate.immediate);
  }
}

void _imageWorker((ImageRequest, SendPort) request) {
  try {
    final result = switch (request.$1) {
      _ImportBytes(:final data) => sanitizeImageBytes(
        data.materialize().asUint8List(),
      ),
      _StoredImage(:final data, :final mimeType, :final size) =>
        decodeStoredPixels(decodeImageData(data), mimeType, size: size),
    };
    Isolate.exit(request.$2, (
      result.mimeType,
      result.width,
      result.height,
      result.sourceWidth,
      result.sourceHeight,
      TransferableTypedData.fromList([result.bytes]),
    ));
  } catch (error) {
    Isolate.exit(
      request.$2,
      error is FormatException ? error.message : '图片无法解码或格式无效',
    );
  }
}
