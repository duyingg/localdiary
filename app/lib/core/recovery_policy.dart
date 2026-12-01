import 'dart:convert';
import 'dart:io';

import 'vault_exception.dart';
import 'archive_file.dart';
import 'file_guard.dart';
import 'staging_files.dart';

enum RecoveryPolicy { unavailable, available }

/// One choice for this installation, shared by every space in the archive.
/// This file is an application rule, not a cryptographic erasure mechanism.
class RecoveryPolicyStore {
  final File file;
  final ArchiveFileIO fileIO;
  const RecoveryPolicyStore(this.file, {this.fileIO = const ArchiveFileIO()});

  Future<RecoveryPolicy?> read() => FileGuard.protect(file, (normalized) async {
    await StagingFiles.recover(normalized);
    return _read(normalized);
  });

  static Future<RecoveryPolicy?> _read(File file) async {
    if (!await file.exists()) return null;
    try {
      final bytes = <int>[];
      await for (final chunk in file.openRead(0, 4097)) {
        bytes.addAll(chunk);
        if (bytes.length > 4096) throw const FormatException();
      }
      final json = jsonDecode(utf8.decode(bytes));
      if (json is! Map || json['format'] != 'recovery-policy-v1') {
        throw const FormatException();
      }
      return switch (json['mode']) {
        'unavailable' => RecoveryPolicy.unavailable,
        'available' => RecoveryPolicy.available,
        _ => throw const FormatException(),
      };
    } catch (_) {
      throw VaultException('找回策略文件损坏；请先从可信备份恢复，不能静默重选策略');
    }
  }

  Future<RecoveryPolicy> choose(
    RecoveryPolicy mode, {
    void Function()? ensureCurrent,
  }) {
    final encoded = utf8.encode(
      jsonEncode({'format': 'recovery-policy-v1', 'mode': mode.name}),
    );
    return ArchiveFile(file, length: encoded.length, io: fileIO).access((
      tx,
    ) async {
      ensureCurrent?.call();
      final existing = await _read(tx.file);
      ensureCurrent?.call();
      if (existing != null) {
        if (existing != mode) throw VaultException('全程序找回策略已经确定');
        return existing;
      }
      await tx.replaceWith(
        (output) => fileIO.write(output, encoded),
        createOnly: true,
        ensureCurrent: ensureCurrent,
      );
      return mode;
    });
  }
}
