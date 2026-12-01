import 'dart:io';
import 'dart:typed_data';

import 'vault_exception.dart';
import 'file_guard.dart';
import 'staging_files.dart';

/// Small I/O boundary for real filesystem failure injection, not a fake vault.
class ArchiveFileIO {
  const ArchiveFileIO();
  Future<void> copy(File source, File destination) async {
    await source.copy(destination.path);
  }

  Future<void> write(RandomAccessFile output, List<int> bytes) async {
    await output.writeFrom(bytes);
  }

  Future<void> flush(RandomAccessFile output) async {
    await output.flush();
  }

  Future<void> replace(File staged, File destination) async {
    await staged.rename(destination.path);
  }
}

/// All cooperating readers/writers hold the same sidecar lock. The original
/// file is never edited in place: a flushed sibling replaces it at commit.
/// This is not a power-loss/directory-fsync guarantee or protection against
/// arbitrary programs that ignore the lock and modify the archive in place.
class ArchiveFile {
  ArchiveFile(
    this.file, {
    required this.length,
    this.io = const ArchiveFileIO(),
  }) {
    if (length <= 0) throw ArgumentError.value(length, 'length');
  }
  final File file;
  final int length;
  final ArchiveFileIO io;
  Future<T> access<T>(Future<T> Function(ArchiveTransaction) action) =>
      FileGuard.protect(file, (normalized) async {
        await StagingFiles.recover(normalized);
        final transaction = ArchiveTransaction._(normalized, length, io);
        try {
          return await action(transaction);
        } finally {
          await transaction._close();
        }
      });
}

/// An access-scoped snapshot with staged non-overlapping encrypted patches.
/// Only reads from the original are exposed; staged state is never published.
class ArchiveTransaction {
  ArchiveTransaction._(this.file, this.length, this._io);
  final File file;
  final int length;
  final ArchiveFileIO _io;
  RandomAccessFile? _source;
  bool _closed = false;
  bool _finished = false;
  final _patches = <int, Uint8List>{};

  void _requireOpen() {
    if (_closed || _finished) throw StateError('文件事务已结束');
  }

  Future<bool> exists() {
    _requireOpen();
    return file.exists();
  }

  Future<RandomAccessFile> _reader() async {
    _requireOpen();
    if (_source != null) return _source!;
    final reader = _source ??= await file.open();
    if (await reader.length() != length) throw VaultException('隐匿档案容量异常');
    return reader;
  }

  Future<Uint8List> read(int offset, int count) async {
    _requireOpen();
    RangeError.checkValidRange(offset, offset + count, length);
    final reader = await _reader();
    await reader.setPosition(offset);
    final result = Uint8List(count);
    var position = 0;
    while (position < count) {
      final read = await reader.readInto(result, position, count);
      if (read == 0) throw VaultException('隐匿档案容量异常');
      position += read;
    }
    return result;
  }

  void patch(int offset, List<int> bytes) {
    _requireOpen();
    if (bytes.isEmpty) throw ArgumentError('空文件补丁');
    RangeError.checkValidRange(offset, offset + bytes.length, length);
    for (final patch in _patches.entries) {
      if (offset < patch.key + patch.value.length &&
          patch.key < offset + bytes.length) {
        throw ArgumentError('文件补丁重叠');
      }
    }
    _patches[offset] = Uint8List.fromList(bytes);
  }

  Future<void> commit({void Function()? ensureCurrent}) async {
    _requireOpen();
    if (_patches.isEmpty) throw StateError('没有待提交的修改');
    await _reader();
    final patches = _patches.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    await _stage(
      (output) async {
        for (final patch in patches) {
          ensureCurrent?.call();
          await output.setPosition(patch.key);
          await _io.write(output, patch.value);
        }
      },
      copySource: file,
      ensureCurrent: ensureCurrent,
    );
  }

  /// Used by streaming initialization and already validated backup restore.
  Future<void> replaceWith(
    Future<void> Function(RandomAccessFile) write, {
    bool createOnly = false,
    void Function()? ensureCurrent,
  }) async {
    _requireOpen();
    if (_patches.isNotEmpty) throw StateError('不能混用全量替换与分块修改');
    await _stage(write, createOnly: createOnly, ensureCurrent: ensureCurrent);
  }

  /// Candidate has already been authenticated and validated by its owner.
  Future<void> replaceFrom(
    File source, {
    bool createOnly = false,
    void Function()? ensureCurrent,
  }) async {
    _requireOpen();
    if (_patches.isNotEmpty) throw StateError('不能混用全量替换与分块修改');
    await _stage(
      (_) async {},
      copySource: source,
      createOnly: createOnly,
      ensureCurrent: ensureCurrent,
    );
  }

  Future<void> _stage(
    Future<void> Function(RandomAccessFile) write, {
    bool createOnly = false,
    File? copySource,
    void Function()? ensureCurrent,
  }) async {
    ensureCurrent?.call();
    if (createOnly && await file.exists()) throw VaultException('档案已存在');
    final staged = StagingFiles.next(file);
    RandomAccessFile? output;
    var committed = false;
    try {
      await staged.create(exclusive: true);
      if (copySource != null) {
        // Native file copy avoids both a full Dart heap buffer and hundreds of
        // asynchronous seek/read/write round trips for unchanged ranges.
        await _io.copy(copySource, staged);
        output = await staged.open(mode: FileMode.append);
      } else {
        output = await staged.open(mode: FileMode.writeOnly);
      }
      await write(output);
      if (await output.length() != length) throw VaultException('提交档案容量异常');
      await _io.flush(output);
      await output.close();
      output = null;
      await _source?.close();
      _source = null;
      if (createOnly && await file.exists()) throw VaultException('档案已存在');
      ensureCurrent?.call();
      // Cancellation is checked immediately before submitting the rename.
      // A rename already submitted to the OS cannot be undone by locking UI.
      await _io.replace(staged, file);
      committed = true;
    } finally {
      _finished = true;
      try {
        await output?.close();
      } on FileSystemException {
        /* best effort */
      }
      if (!committed) {
        await StagingFiles.discard(staged);
      }
    }
  }

  Future<void> _close() async {
    _closed = true;
    _patches.clear();
    try {
      await _source?.close();
    } on FileSystemException {
      /* best effort */
    }
    _source = null;
  }
}
