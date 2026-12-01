import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../core/runtime_paths.dart';

/// Platform discovery belongs at the application edge. Storage receives an
/// explicit directory and never initializes Flutter or platform channels.
class ApplicationDirectories {
  ApplicationDirectories({
    bool? windows,
    Directory? executableDirectory,
    Future<Directory> Function()? supportDirectory,
    Future<bool> Function()? dataDriveAvailable,
  }) : _windows = windows ?? Platform.isWindows,
       _executable =
           executableDirectory ?? File(Platform.resolvedExecutable).parent,
       _supportDirectory = supportDirectory ?? getApplicationSupportDirectory,
       _dataDriveAvailable =
           dataDriveAvailable ?? (() => Directory(r'D:\').exists());

  final bool _windows;
  final Directory _executable;
  final Future<Directory> Function() _supportDirectory;
  final Future<bool> Function() _dataDriveAvailable;

  Future<Directory> dataDirectory() async {
    if (!_windows) return _supportDirectory();
    if (!await _dataDriveAvailable()) {
      throw const FileSystemException('请准备 D 盘后重试；不会自动把数据写到 C 盘');
    }
    return RuntimePaths.windowsDataDirectoryFor(_executable);
  }
}
