import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

/// Native capabilities only. Export ownership and file commits live outside
/// the dialog adapter; a native save can combine picking and writing.
class FileSaveDialogs {
  const FileSaveDialogs();
  bool get selectsDirectory => Platform.isWindows;

  Future<String?> directory(String title) =>
      FilePicker.getDirectoryPath(dialogTitle: title);

  /// Borrows bytes until this Future settles. Retained data must be copied.
  Future<String?> save(String title, String name, Uint8List bytes) async =>
      (await FilePicker.saveFile(
        dialogTitle: title,
        fileName: name,
        bytes: bytes,
      ))?.toString();
}
