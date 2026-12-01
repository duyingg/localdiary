import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:app/core/archive_file.dart';
import 'package:app/platform/file_save_dialogs.dart';
import 'package:app/ui/interaction_scope.dart';
import 'package:app/ui/private_file_exporter.dart';
import 'package:flutter_test/flutter_test.dart';

class NativeDialog extends FileSaveDialogs {
  final entered = Completer<void>();
  final completion = Completer<String?>();
  late Uint8List borrowed;
  @override
  bool get selectsDirectory => false;
  @override
  Future<String?> save(String title, String name, Uint8List bytes) {
    borrowed = bytes;
    entered.complete();
    return completion.future;
  }
}

class ObservedIO extends ArchiveFileIO {
  final bool fail;
  ObservedIO({this.fail = false});
  late List<int> borrowed;
  @override
  Future<void> write(RandomAccessFile output, List<int> bytes) async {
    borrowed = bytes;
    if (fail) throw const FileSystemException('write failed');
    await super.write(output, bytes);
  }
}

void main() {
  late Directory directory;
  late InteractionScope scope;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('export_buffers_');
    scope = InteractionScope();
  });
  tearDown(() async {
    scope.dispose();
    final parent = await Directory.systemTemp.resolveSymbolicLinks();
    final actual = await directory.resolveSymbolicLinks();
    expect(Directory(actual).parent.path.toLowerCase(), parent.toLowerCase());
    expect(
      directory.uri.pathSegments.where((p) => p.isNotEmpty).last,
      startsWith('export_buffers_'),
    );
    await directory.delete(recursive: true);
  });

  for (final fromFile in [false, true]) {
    for (final outcome in ['success', 'cancel', 'failure']) {
      test(
        'native file=$fromFile $outcome keeps borrowed bytes until completion then erases',
        () async {
          final original = Uint8List.fromList([1, 2, 3]);
          final source = File('${directory.path}/source');
          if (fromFile) await source.writeAsBytes(original);
          final dialog = NativeDialog();
          final exporter = PrivateFileExporter(dialogs: dialog);
          final result = scope.run<String>(
            isCurrent: () => true,
            action: (lease) {
              Future<String?> picker(Future<String?> Function() request) async {
                try {
                  return await request();
                } finally {
                  lease.ensureCurrent();
                }
              }

              return fromFile
                  ? exporter.saveFile(
                      source,
                      dialogTitle: 'test',
                      fileName: 'data.enc',
                      maxBytes: 3,
                      interaction: lease,
                      duringPicker: picker,
                    )
                  : exporter.saveBytes(
                      dialogTitle: 'test',
                      fileName: 'data.enc',
                      bytes: original,
                      interaction: lease,
                      duringPicker: picker,
                    );
            },
          );
          await dialog.entered.future;
          expect(identical(dialog.borrowed, original), isFalse);
          scope.invalidate();
          expect(dialog.borrowed, [1, 2, 3]);
          if (outcome == 'failure') {
            dialog.completion.completeError(StateError('native failure'));
          } else {
            dialog.completion.complete(
              outcome == 'success' ? 'native-path' : null,
            );
          }
          expect(await result, outcome == 'success' ? 'native-path' : null);
          expect(dialog.borrowed, [0, 0, 0]);
          expect(original, [1, 2, 3]);
          if (fromFile) expect(await source.readAsBytes(), [1, 2, 3]);
        },
      );
    }
  }

  for (final fail in [false, true]) {
    test('Windows write failure=$fail erases only the owned buffer', () async {
      final original = Uint8List.fromList([8, 9, 10]);
      final io = ObservedIO(fail: fail);
      final result = scope.run<String>(
        isCurrent: () => true,
        action: (lease) => PrivateFileExporter(io: io).saveBytes(
          dialogTitle: 'test',
          fileName: 'card.json',
          bytes: original,
          interaction: lease,
          windowsAutoDirectory: directory,
        ),
      );
      if (fail) {
        await expectLater(result, throwsA(isA<FileSystemException>()));
      } else {
        expect(await File((await result)!).readAsBytes(), original);
      }
      expect(io.borrowed, [0, 0, 0]);
      expect(original, [8, 9, 10]);
    }, skip: !Platform.isWindows);
  }
}
