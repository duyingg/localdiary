import 'dart:io';

import 'package:app/core/runtime_paths.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'Windows archive directory is isolated and never imports obsolete data',
    () async {
      if (!Platform.isWindows) return;
      final root = await Directory('${Directory.current.path}/.project-cache')
          .createTemp('runtime_paths_');
      addTearDown(() => root.delete(recursive: true));
      final legacy = Directory('${root.path}/data');
      await legacy.create();
      await File('${legacy.path}/app.so').writeAsString('program asset');
      await File('${legacy.path}/diary.spaces').writeAsString('archive');
      await File('${legacy.path}/recovery-policy.json').writeAsString('policy');

      final target = await RuntimePaths.windowsDataDirectoryFor(root);
      expect(target.path, endsWith('archive-data'));
      expect(await File('${target.path}/diary.spaces').exists(), isFalse);
      expect(
        await File('${target.path}/recovery-policy.json').exists(),
        isFalse,
      );
      expect(await File('${target.path}/app.so').exists(), isFalse);
      expect(
        await File('${legacy.path}/app.so').readAsString(),
        'program asset',
      );
      expect(
        await File('${legacy.path}/diary.spaces').readAsString(),
        'archive',
      );

      await File('${legacy.path}/diary.spaces').writeAsString('older archive');
      final reopened = await RuntimePaths.windowsDataDirectoryFor(root);
      expect(reopened.path, target.path);
      expect(await File('${target.path}/diary.spaces').exists(), isFalse);
    },
  );
}
