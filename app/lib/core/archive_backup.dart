import 'dart:io';
import 'dart:typed_data';

import 'archive_file.dart';
import 'backup_codec.dart';
import 'credential_input.dart';
import 'transfer_file.dart';
import 'vault_exception.dart';

/// Coordinates encrypted streams and a detached validation candidate. A restore
/// acknowledges only the file replacement; opening a UI session is independent.
class ArchiveBackup {
  ArchiveBackup(this.archive, this.codec, {required this.validate});
  final ArchiveFile archive;
  final BackupCodec codec;
  final Future<void> Function(File, String, void Function()?) validate;

  Future<void> export(
    File destination,
    String password, {
    void Function()? ensureCurrent,
  }) => archive.access((source) async {
    ensureCurrent?.call();
    CredentialInput.password(password, creating: true);
    if (await destination.exists()) throw VaultException('备份文件已存在');
    await ArchiveFile(
      destination,
      length: codec.encodedBytes,
      io: archive.io,
    ).access(
      (target) => target.replaceWith(
        (output) => codec.encode(
          password: password,
          read: source.read,
          write: (bytes) => archive.io.write(output, bytes),
          ensureCurrent: ensureCurrent,
        ),
        createOnly: true,
        ensureCurrent: ensureCurrent,
      ),
    );
  });

  Future<void> restore(
    File source,
    String password,
    String spacePassword, {
    void Function()? ensureCurrent,
  }) => archive.access((target) async {
    ensureCurrent?.call();
    CredentialInput.password(password);
    CredentialInput.password(spacePassword);
    await withTransferFile(archive.file.parent, (candidate) async {
      final input = await source.open();
      RandomAccessFile? output;
      try {
        final length = await input.length();
        output = await candidate.open(mode: FileMode.writeOnly);
        await codec.decode(
          password: password,
          fileBytes: length,
          read: (offset, count) async {
            await input.setPosition(offset);
            final bytes = Uint8List(count);
            var filled = 0;
            while (filled < count) {
              final n = await input.readInto(bytes, filled);
              if (n == 0) throw VaultException('备份分块不完整');
              filled += n;
            }
            return bytes;
          },
          write: (bytes) => archive.io.write(output!, bytes),
          ensureCurrent: ensureCurrent,
        );
        if (await input.length() != length) throw VaultException('读取期间备份长度改变');
        await archive.io.flush(output);
      } finally {
        try {
          await output?.close();
        } finally {
          await input.close();
        }
      }
      ensureCurrent?.call();
      await validate(candidate, spacePassword, ensureCurrent);
      ensureCurrent?.call();
      await target.replaceFrom(candidate, ensureCurrent: ensureCurrent);
    });
  });
}
