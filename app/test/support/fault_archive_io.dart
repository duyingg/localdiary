import 'dart:io';

import 'package:app/core/archive_file.dart';

class FaultIO extends ArchiveFileIO {
  String? fail;
  Future<void> Function()? onFlush;
  int largestWrite = 0;
  int writes = 0;
  int copies = 0;
  @override
  Future<void> copy(File source, File destination) async {
    copies++;
    if (fail == 'copy') {
      await destination.writeAsBytes([1, 2, 3]);
      throw const FileSystemException('partial native copy');
    }
    await super.copy(source, destination);
  }

  @override
  Future<void> write(RandomAccessFile output, List<int> bytes) async {
    writes++;
    if (bytes.length > largestWrite) largestWrite = bytes.length;
    if (fail == 'write') {
      await output.writeFrom(bytes, 0, bytes.length ~/ 2);
      throw const FileSystemException('partial staging write');
    }
    await super.write(output, bytes);
  }

  @override
  Future<void> flush(RandomAccessFile output) async {
    await super.flush(output);
    if (onFlush != null) await onFlush!();
    if (fail == 'flush') throw const FileSystemException('staging flush');
  }

  @override
  Future<void> replace(File staged, File destination) async {
    if (fail == 'replace') throw const FileSystemException('rename denied');
    await super.replace(staged, destination);
  }
}
