import 'dart:io';

class RuntimePaths {
  /// Application resources and user archives always use separate directories.
  static Future<Directory> windowsDataDirectoryFor(Directory executable) async {
    final root = executable.path.toLowerCase().startsWith('d:')
        ? executable
        : Directory(r'D:\SengmaoArchive');
    final target = Directory('${root.path}/archive-data');
    await target.create(recursive: true);
    return _verifiedD(target);
  }

  static Future<Directory> _verifiedD(Directory directory) async {
    final resolved = Directory(await directory.resolveSymbolicLinks());
    if (!resolved.absolute.path.toLowerCase().startsWith('d:\\')) {
      throw FileSystemException('数据目录经链接解析后不在 D 盘', directory.path);
    }
    return resolved;
  }

  static Future<Directory> tempRoot(Directory data) async {
    final root =
        Platform.isWindows && !data.absolute.path.toLowerCase().startsWith('d:')
        ? Directory(r'D:\SengmaoArchive\cache')
        : Directory('${data.path}/.runtime-temp');
    await root.create(recursive: true);
    return Platform.isWindows
        ? await _verifiedD(root)
        : Directory(await root.resolveSymbolicLinks());
  }

  static Future<Directory> createTemp(Directory data, String prefix) async =>
      (await tempRoot(data)).createTemp(prefix);
}
