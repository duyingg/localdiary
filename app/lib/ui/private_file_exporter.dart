import 'dart:io';
import 'dart:typed_data';

import '../core/archive_file.dart';
import '../core/bounded_file.dart';
import '../core/vault_exception.dart';
import '../platform/file_save_dialogs.dart';
import 'interaction_scope.dart';

typedef ExportPicker = Future<String?> Function(
  Future<String?> Function() request,
);

/// All exports have one owner and one acknowledgement. Windows chooses a
/// directory before a staged commit; native byte saves own their submitted
/// buffer until completion and cannot be raced against UI cancellation.
class PrivateFileExporter {
  const PrivateFileExporter({
    this.dialogs = const FileSaveDialogs(),
    this.io = const ArchiveFileIO(),
  });
  final FileSaveDialogs dialogs;
  final ArchiveFileIO io;

  Future<String?> saveBytes({
    required String dialogTitle,
    required String fileName,
    required Uint8List bytes,
    required InteractionLease interaction,
    ExportPicker? duringPicker,
    Directory? separateFrom,
    Directory? windowsAutoDirectory,
  }) async {
    // Freeze before any await, including a directory picker or path lookup.
    final frozen = Uint8List.fromList(bytes);
    try {
      return await _save(
        dialogTitle: dialogTitle,
        fileName: fileName,
        length: frozen.length,
        interaction: interaction,
        duringPicker: duringPicker,
        separateFrom: separateFrom,
        windowsAutoDirectory: windowsAutoDirectory,
        bytes: () async => frozen,
        commit: (tx) => tx.replaceWith(
          (output) => io.write(output, frozen),
          createOnly: true,
          ensureCurrent: interaction.ensureCurrent,
        ),
      );
    } finally {
      frozen.fillRange(0, frozen.length, 0);
    }
  }

  Future<String?> saveFile(
    File source, {
    required String dialogTitle,
    required String fileName,
    required int maxBytes,
    required InteractionLease interaction,
    ExportPicker? duringPicker,
  }) async {
    interaction.ensureCurrent();
    final length = await source.length();
    if (length <= 0 || length > maxBytes) {
      throw VaultException('导出文件容量异常');
    }
    return _save(
      dialogTitle: dialogTitle,
      fileName: fileName,
      length: length,
      interaction: interaction,
      duringPicker: duringPicker,
      bytes: () => readBoundedFile(source, maxBytes: maxBytes),
      commit: (tx) => tx.replaceFrom(
        source,
        createOnly: true,
        ensureCurrent: interaction.ensureCurrent,
      ),
    );
  }

  Future<String?> _save({
    required String dialogTitle,
    required String fileName,
    required int length,
    required InteractionLease interaction,
    required Future<Uint8List> Function() bytes,
    required Future<void> Function(ArchiveTransaction) commit,
    ExportPicker? duringPicker,
    Directory? separateFrom,
    Directory? windowsAutoDirectory,
  }) async {
    interaction.ensureCurrent();
    if (length <= 0) throw VaultException('导出文件容量异常');
    if (fileName.isEmpty ||
        fileName.endsWith('.') ||
        fileName.endsWith(' ') ||
        RegExp(r'[<>:"/\\|?*\x00-\x1f]').hasMatch(fileName)) {
      throw ArgumentError.value(fileName, 'fileName');
    }
    final picker = duringPicker ?? (request) => request();
    if (!dialogs.selectsDirectory) {
      final content = await bytes();
      String? acknowledged;
      try {
        if (content.length != length) throw VaultException('导出文件容量已变化');
        interaction.ensureCurrent();
        return await picker(() async {
          interaction.ensureCurrent();
          acknowledged = await dialogs.save(dialogTitle, fileName, content);
          return acknowledged;
        });
      } catch (_) {
        // Picker cleanup may expire the UI after native save acknowledged it.
        // Neither a false cancellation nor a retry may replace this success.
        if (acknowledged != null) return acknowledged;
        rethrow;
      } finally {
        // The native consumer owns this borrowed buffer until its Future
        // settles. Locking must not erase bytes still being written.
        content.fillRange(0, content.length, 0);
      }
    }

    String? chosen = windowsAutoDirectory?.path;
    if (chosen == null) {
      try {
        chosen = await picker(
          // Race only the read-only native selection, INSIDE its UI picker
          // lease, so cancellation also releases that lease immediately.
          () => interaction.wait(
            () => dialogs.directory('$dialogTitle（选择 D 盘目录）'),
          ),
        );
      } catch (_) {
        interaction.ensureCurrent();
        rethrow;
      }
    }
    if (chosen == null) return null;
    interaction.ensureCurrent();
    if (windowsAutoDirectory != null) {
      await windowsAutoDirectory.create(recursive: true);
    }
    final dir = await Directory(chosen).resolveSymbolicLinks();
    if (!dir.toLowerCase().startsWith('d:')) {
      throw VaultException('请选择 D 盘目录，尚未写出文件');
    }
    if (separateFrom != null) {
      final actualRoot = await separateFrom.resolveSymbolicLinks();
      final root = Directory(actualRoot).uri.path.toLowerCase();
      final path = Directory(dir).uri.path.toLowerCase();
      if (path.startsWith(root)) {
        throw VaultException('请将卡片保存在档案目录之外');
      }
    }
    interaction.ensureCurrent();
    final destination = File(
      '$dir/${DateTime.now().microsecondsSinceEpoch}-$fileName',
    );
    await ArchiveFile(destination, length: length, io: io).access(commit);
    // The transaction owns the commit boundary. Never recheck UI ownership
    // after a rename has already been acknowledged by the filesystem.
    return destination.path;
  }
}
