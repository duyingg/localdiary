import 'dart:io';

import 'package:app/core/bounded_file.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('bounded imports accept exact limit and reject an extra byte', () async {
    final dir = await Directory.systemTemp.createTemp('bounded_import_');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/package');
    await file.writeAsBytes([1, 2, 3]);
    expect(await readBoundedFile(file, maxBytes: 3), [1, 2, 3]);
    await file.writeAsBytes([1, 2, 3, 4]);
    await expectLater(
      readBoundedFile(file, maxBytes: 3),
      throwsFormatException,
    );
    await file.writeAsBytes([]);
    expect(await readBoundedFile(file, maxBytes: 0), isEmpty);
  });
}
