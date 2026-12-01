import 'dart:io';

import 'package:app/platform/application_directories.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('non-Windows delegates to the platform support directory without D-drive probes', () async {
    final expected = Directory('injected-support');
    final adapter = ApplicationDirectories(
      windows: false,
      supportDirectory: () async => expected,
      dataDriveAvailable: () => throw StateError('must not probe D drive'),
    );
    expect(identical(await adapter.dataDirectory(), expected), isTrue);
  });

  test('missing Windows data drive fails before creating or falling back to another directory', () async {
    final adapter = ApplicationDirectories(
      windows: true,
      dataDriveAvailable: () async => false,
      supportDirectory: () =>
          throw StateError('must not use support directory'),
    );
    await expectLater(
      adapter.dataDirectory(),
      throwsA(isA<FileSystemException>()),
    );
  });

  test('Windows uses an isolated archive-data directory beside the provided executable', () async {
    if (!Platform.isWindows) return;
    final parent = Directory(await Directory.systemTemp.resolveSymbolicLinks());
    final root = await parent.createTemp('application_paths_');
    try {
      final adapter = ApplicationDirectories(
        windows: true,
        executableDirectory: root,
        dataDriveAvailable: () async => true,
        supportDirectory: () =>
            throw StateError('must not use support directory'),
      );
      final result = await adapter.dataDirectory();
      expect(result.path, '${root.path}${Platform.pathSeparator}archive-data');
      expect(await result.exists(), isTrue);
    } finally {
      final actual = Directory(await root.resolveSymbolicLinks());
      expect(await actual.parent.resolveSymbolicLinks(), parent.path);
      expect(
        actual.uri.pathSegments.where((p) => p.isNotEmpty).last,
        startsWith('application_paths_'),
      );
      await actual.delete(recursive: true);
    }
  });
}
