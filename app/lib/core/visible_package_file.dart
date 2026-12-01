import 'dart:io';
import 'dart:typed_data';

import 'archive_file.dart';
import 'package_decoder.dart';
import 'transfer_file.dart';
import 'vault_exception.dart';
import 'visible_package.dart';
import 'visible_package_codec.dart';

/// Variable-sized encrypted output is prepared in an owned transfer area,
/// then published through the same fixed-length transaction as other files.
/// No plaintext is staged on disk; a failed export preserves its destination.
class VisiblePackageFile {
  const VisiblePackageFile(
    this.codec, {
    required this.dataDirectory,
    this.io = const ArchiveFileIO(),
    this.startDecode = PackageDecodeJob.start,
  });
  final VisiblePackageCodec codec;
  final Directory dataDirectory;
  final ArchiveFileIO io;
  final PackageDecodeLauncher startDecode;

  Future<void> write(
    File destination,
    VisiblePackage package,
    String password, {
    required int maxEntries,
    void Function()? ensureCurrent,
  }) async {
    ensureCurrent?.call();
    if (await destination.exists()) throw VaultException('资料包文件已存在');
    // Use the owning archive root, even when destination already belongs to
    // another transfer. Nested runtime directories are deliberately unknown
    // to TransferArea cleanup and must never be created inside its lease.
    await withTransferFile(dataDirectory, (candidate) async {
      final output = await candidate.open(mode: FileMode.writeOnly);
      late int length;
      try {
        length = await codec.encode(
          package: package,
          password: password,
          maxEntries: maxEntries,
          ensureCurrent: ensureCurrent,
          write: (bytes) => io.write(output, bytes),
        );
        if (await output.length() != length) throw VaultException('资料包写入长度无效');
        ensureCurrent?.call();
        await io.flush(output);
      } finally {
        await output.close();
      }
      await ArchiveFile(destination, length: length, io: io).access(
        (tx) => tx.replaceFrom(
          candidate,
          createOnly: true,
          ensureCurrent: ensureCurrent,
        ),
      );
    });
  }

  Future<VisiblePackage> read(
    File source,
    String password, {
    required int maxEntries,
    void Function()? ensureCurrent,
  }) async {
    ensureCurrent?.call();
    final input = await source.open();
    PackageDecodeRequest? request;
    Uint8List? key;
    try {
      final length = await input.length();
      Future<Uint8List> read(int offset, int count) async {
        ensureCurrent?.call();
        await input.setPosition(offset);
        final bytes = Uint8List(count);
        var filled = 0;
        while (filled < count) {
          final n = await input.readInto(bytes, filled);
          ensureCurrent?.call();
          if (n == 0) throw VaultException('资料包读取不完整');
          filled += n;
        }
        return bytes;
      }

      final header = await codec.inspect(
        password: password,
        fileBytes: length,
        read: read,
        ensureCurrent: ensureCurrent,
      );
      key = await codec.crypto.derive(
        password,
        header.salt,
        ensureCurrent: ensureCurrent,
      );
      request = PackageDecodeRequest(
        header: header,
        key: key,
        maxEntryBytes: codec.maxEntryBytes,
        maxEntries: maxEntries,
      );
      final job = startDecode(
        request,
        read: read,
        ensureCurrent: ensureCurrent,
      );
      final result = await job.result;
      ensureCurrent?.call();
      if (await input.length() != length) throw VaultException('读取期间资料包长度改变');
      ensureCurrent?.call();
      return result;
    } finally {
      request?.dispose();
      key?.fillRange(0, key.length, 0);
      await input.close();
    }
  }
}
