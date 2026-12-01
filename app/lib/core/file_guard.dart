import 'dart:async';
import 'dart:io';

/// Canonical queue + OS sidecar lock. File I/O in the app belongs to one isolate;
/// POSIX locks alone do not serialize different isolates in the same process.
class FileGuard {
  static final _queues = <String, Future<void>>{};

  static String key(String path) =>
      Platform.isWindows ? path.toLowerCase() : path;

  static Future<File> canonical(File file) async {
    await file.parent.create(recursive: true);
    final parent = await file.parent.resolveSymbolicLinks();
    return File(
      '$parent${Platform.pathSeparator}${file.uri.pathSegments.last}',
    );
  }

  static Future<T> protect<T>(
    File file,
    Future<T> Function(File) action,
  ) async {
    final normalized = await canonical(file);
    final identity = key(normalized.path);
    final previous = _queues[identity];
    final done = Completer<void>();
    _queues[identity] = done.future;
    if (previous != null) await previous;
    RandomAccessFile? lock;
    try {
      final sidecar = File('${normalized.path}.lock');
      final type = await FileSystemEntity.type(
        sidecar.path,
        followLinks: false,
      );
      if (type != FileSystemEntityType.file &&
          type != FileSystemEntityType.notFound) {
        throw FileSystemException('锁文件必须是普通文件', sidecar.path);
      }
      lock = await sidecar.open(mode: FileMode.append);
      await lock.lock(FileLock.blockingExclusive);
      return await action(normalized);
    } finally {
      try {
        await lock?.close();
      } on FileSystemException {
        /* best effort */
      }
      if (identical(_queues[identity], done.future)) _queues.remove(identity);
      done.complete();
    }
  }

  /// Verify a direct, non-linked child before deleting. No recursive deletion.
  /// Cooperating app processes obey the locks; this does not defeat an external
  /// process that replaces filesystem entries concurrently and ignores them.
  static Future<bool> directChild(
    Directory parent,
    FileSystemEntity entity,
    FileSystemEntityType type,
  ) async {
    try {
      if (await FileSystemEntity.type(entity.path, followLinks: false) !=
          type) {
        return false;
      }
      final root = Directory(await parent.resolveSymbolicLinks());
      final name = entity.uri.pathSegments.where((p) => p.isNotEmpty).last;
      final expected = '${root.path}${Platform.pathSeparator}$name';
      return key(await entity.resolveSymbolicLinks()) == key(expected) &&
          key(entity.absolute.parent.path) == key(root.path);
    } on FileSystemException {
      return false;
    }
  }

  static Future<void> removeFile(Directory parent, File file) async {
    if (await directChild(parent, file, FileSystemEntityType.file)) {
      await file.delete();
    }
  }
}
