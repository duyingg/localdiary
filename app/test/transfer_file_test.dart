import 'dart:io';

import 'package:app/core/archive_file.dart';
import 'package:app/core/transfer_file.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final fail in [false, true]) {
    test(
      'temporary encrypted export and lock sidecar are removed: failure=$fail',
      () async {
        final root = await Directory.systemTemp.createTemp('transfer_scope_');
        late Directory transfer;
        try {
          final operation = withTransferFile(root, (file) async {
            transfer = file.parent;
            final archive = ArchiveFile(file, length: 4);
            await archive.access(
              (tx) => tx.replaceWith(
                (out) => out.writeFrom([1, 2, 3, 4]),
                createOnly: true,
              ),
            );
            expect(await File('${file.path}.lock').exists(), isTrue);
            if (fail) {
              throw const FileSystemException('injected export failure');
            }
            return await file.readAsBytes();
          });
          if (fail) {
            await expectLater(operation, throwsA(isA<FileSystemException>()));
          } else {
            expect(await operation, [1, 2, 3, 4]);
          }
          expect(await transfer.exists(), isFalse);
          expect(await root.exists(), isTrue);
        } finally {
          await root.delete(recursive: true);
        }
      },
    );
  }
}
