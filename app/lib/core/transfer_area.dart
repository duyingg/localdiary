import 'dart:io';

import 'file_guard.dart';
import 'staging_files.dart';

class TransferFileIO {
  const TransferFileIO();
  Future<void> deleteFile(File file) => file.delete().then((_) {});
  Future<void> deleteDirectory(Directory directory) =>
      directory.delete().then((_) {});
}

/// Short metadata operations share a root lock; every live transfer retains its
/// own OS lock while its callback runs. Recovery never waits on a live transfer.
/// As with ArchiveFile, app file I/O is coordinated in one isolate per process.
class TransferArea {
  TransferArea(this.root, {this.io = const TransferFileIO()});
  final Directory root;
  final TransferFileIO io;
  static const coordinator = '.sengmao-transfer-v1';
  static const coordinatorLock = '$coordinator.lock';
  static const ownerLock = 'owner.lock';
  static final _name = RegExp(
    r'^sengmao-transfer-v1-([1-9][0-9]{0,9})-[A-Za-z0-9_-]{16}$',
  );

  Future<Directory> _root() async {
    await root.create(recursive: true);
    return Directory(await root.resolveSymbolicLinks());
  }

  File _coordinator(Directory root) =>
      File('${root.path}${Platform.pathSeparator}$coordinator');
  static String _basename(FileSystemEntity entity) =>
      entity.uri.pathSegments.where((p) => p.isNotEmpty).last;

  Future<T> withFile<T>(Future<T> Function(File) action) async {
    final actual = await _root();
    final lease = await FileGuard.protect(_coordinator(actual), (_) async {
      await _recover(actual);
      return _create(actual);
    });
    try {
      return await action(
        File('${lease.directory.path}${Platform.pathSeparator}payload'),
      );
    } finally {
      // Even cleanup failure after a successful archive replacement is not a
      // failed restore. The lease is closed regardless of deletion outcome.
      try {
        await FileGuard.protect(_coordinator(actual), (_) async {
          try {
            final safe = await _deleteContents(actual, lease.directory);
            if (await lease.close() && safe) {
              await _finish(actual, lease.directory);
            }
          } finally {
            await lease.close();
          }
        });
      } on FileSystemException {
        /* recover after restart */
      } finally {
        await lease.close();
      }
    }
  }

  Future<int> recover() async {
    try {
      final actual = await _root();
      return await FileGuard.protect(
        _coordinator(actual),
        (_) => _recover(actual),
      );
    } on FileSystemException {
      return 0;
    }
  }

  Future<_TransferLease> _create(Directory root) async {
    final directory = Directory(
      '${root.path}${Platform.pathSeparator}sengmao-transfer-v1-$pid-${StagingFiles.token()}',
    );
    // The root lock covers the directory/owner-file creation gap. The random
    // name is never adopted if an entity with that name already exists.
    if (await FileSystemEntity.type(directory.path, followLinks: false) !=
        FileSystemEntityType.notFound) {
      throw FileSystemException('传输目录已存在', directory.path);
    }
    await directory.create();
    RandomAccessFile? handle;
    try {
      final owner = File(
        '${directory.path}${Platform.pathSeparator}$ownerLock',
      );
      await owner.create(exclusive: true);
      handle = await owner.open(mode: FileMode.append);
      await handle.lock(FileLock.blockingExclusive);
      return _TransferLease(directory, handle);
    } catch (_) {
      try {
        await handle?.close();
      } on FileSystemException {
        /* best effort */
      }
      try {
        if (await _deleteContents(root, directory)) {
          await _finish(root, directory);
        }
      } on FileSystemException {
        /* recover after restart */
      }
      rethrow;
    }
  }

  Future<int> _recover(Directory root) async {
    var removed = 0;
    try {
      await for (final entry in root.list(followLinks: false)) {
        final match = _name.firstMatch(_basename(entry));
        if (match == null || int.parse(match.group(1)!) == pid) continue;
        final directory = Directory(entry.path);
        if (!await FileGuard.directChild(
          root,
          directory,
          FileSystemEntityType.directory,
        )) {
          continue;
        }
        // Check the complete directory before creating a missing owner lock.
        // A directory killed during creation can contain no files yet.
        if (await _contents(root, directory) == null) continue;
        RandomAccessFile? owner;
        var closed = false;
        try {
          owner = await File(
            '${directory.path}${Platform.pathSeparator}$ownerLock',
          ).open(mode: FileMode.append);
          await owner.lock(FileLock.exclusive); // Busy = keep; never wait.
          if (!await _deleteContents(root, directory)) continue;
          await owner.close();
          closed = true;
          if (await _finish(root, directory)) removed++;
        } on FileSystemException {
          /* active, denied or changed: keep */
        } finally {
          if (!closed) {
            try {
              await owner?.close();
            } on FileSystemException {
              /* best effort */
            }
          }
        }
      }
    } on FileSystemException {
      /* retry at a later startup or transfer */
    }
    return removed;
  }

  Future<List<File>?> _contents(Directory root, Directory directory) async {
    if (!await FileGuard.directChild(
      root,
      directory,
      FileSystemEntityType.directory,
    )) {
      return null;
    }
    final payload = File('${directory.path}${Platform.pathSeparator}payload');
    final files = <File>[];
    await for (final entry in directory.list(followLinks: false)) {
      if (files.length >= 64) return null;
      final name = _basename(entry);
      if (name != ownerLock &&
          name != 'payload' &&
          name != 'payload.lock' &&
          StagingFiles.owner(payload, name) == null) {
        return null;
      }
      if (!await FileGuard.directChild(
        directory,
        entry,
        FileSystemEntityType.file,
      )) {
        return null;
      }
      files.add(File(entry.path));
    }
    return files;
  }

  Future<bool> _deleteContents(Directory root, Directory directory) async {
    final files = await _contents(root, directory);
    if (files == null) return false;
    for (final file in files) {
      if (_basename(file) == ownerLock) continue;
      if (!await FileGuard.directChild(
        directory,
        file,
        FileSystemEntityType.file,
      )) {
        return false;
      }
      await io.deleteFile(file);
    }
    return true;
  }

  Future<bool> _finish(Directory root, Directory directory) async {
    if (!await FileGuard.directChild(
      root,
      directory,
      FileSystemEntityType.directory,
    )) {
      return false;
    }
    final owner = File('${directory.path}${Platform.pathSeparator}$ownerLock');
    if (await FileGuard.directChild(
      directory,
      owner,
      FileSystemEntityType.file,
    )) {
      await io.deleteFile(owner);
    }
    // A new unknown entry prevents this non-recursive removal.
    await io.deleteDirectory(directory);
    return true;
  }
}

class _TransferLease {
  _TransferLease(this.directory, this.handle);
  final Directory directory;
  final RandomAccessFile handle;
  bool closed = false;
  Future<bool> close() async {
    if (closed) return true;
    try {
      await handle.close();
      closed = true;
      return true;
    } on FileSystemException {
      return false;
    }
  }
}
