import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:app/core/archive_file.dart';
import 'package:app/core/transfer_area.dart';
import 'package:app/core/vault_exception.dart';
import 'package:app/platform/file_save_dialogs.dart';
import 'package:app/ui/home_controller.dart';
import 'package:app/ui/interaction_scope.dart';
import 'package:app/ui/private_file_exporter.dart';
import 'package:app/ui/transfer_workflow.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/commit_fixture.dart';

class Dialogs extends FileSaveDialogs {
  Dialogs({this.native = false, this.choose, this.write});
  final bool native;
  final Future<String?> Function()? choose;
  final Future<String?> Function(Uint8List)? write;
  int selections = 0, saves = 0;
  @override
  bool get selectsDirectory => !native;
  @override
  Future<String?> directory(String title) {
    selections++;
    return choose!();
  }

  @override
  Future<String?> save(String title, String name, Uint8List bytes) {
    saves++;
    return write!(bytes);
  }
}

class ExportIO extends ArchiveFileIO {
  String? fail;
  Future<void> Function()? afterFlush, afterReplace;
  Future<void> Function(File)? afterCopy;
  @override
  Future<void> copy(File source, File destination) async {
    await super.copy(source, destination);
    if (fail == 'copy') throw const FileSystemException('injected copy');
    await afterCopy?.call(source);
  }

  @override
  Future<void> write(RandomAccessFile output, List<int> bytes) async {
    if (fail == 'write') {
      await output.writeFrom(bytes, 0, 1);
      throw const FileSystemException('injected partial write');
    }
    await super.write(output, bytes);
  }

  @override
  Future<void> flush(RandomAccessFile output) async {
    await super.flush(output);
    if (fail == 'flush') throw const FileSystemException('injected flush');
    await afterFlush?.call();
  }

  @override
  Future<void> replace(File staged, File destination) async {
    if (fail == 'replace') throw const FileSystemException('injected rename');
    await super.replace(staged, destination);
    await afterReplace?.call();
  }
}

void main() {
  late Directory dir;
  late InteractionScope scope;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('owned_export_');
    scope = InteractionScope();
  });
  tearDown(() async {
    scope.dispose();
    final parent = await Directory.systemTemp.resolveSymbolicLinks();
    final actual = await dir.resolveSymbolicLinks();
    expect(Directory(actual).parent.path.toLowerCase(), parent.toLowerCase());
    expect(
      dir.uri.pathSegments.where((p) => p.isNotEmpty).last,
      startsWith('owned_export_'),
    );
    await dir.delete(recursive: true);
  });

  Future<String?> bytes({
    Dialogs? dialogs,
    ExportIO? io,
    Uint8List? input,
    Directory? separateFrom,
    Directory? auto,
    String name = 'card.json',
    ExportPicker? picker,
  }) => scope.run<String>(
    isCurrent: () => true,
    action: (lease) =>
        PrivateFileExporter(
          dialogs: dialogs ?? Dialogs(choose: () async => dir.path),
          io: io ?? const ArchiveFileIO(),
        ).saveBytes(
          dialogTitle: 'test',
          fileName: name,
          bytes: input ?? Uint8List.fromList([1, 2, 3]),
          interaction: lease,
          duringPicker: picker,
          separateFrom: separateFrom,
          windowsAutoDirectory: auto,
        ),
  );

  Future<void> noExport() async {
    final files = await dir.list().toList();
    expect(
      files.whereType<File>().where(
        (f) =>
            !f.path.endsWith('.lock') &&
            !f.path.endsWith('/source') &&
            !f.path.endsWith(r'\source'),
      ),
      isEmpty,
    );
  }

  group('Windows staged export', () {
    test('small card rejects expiry after directory selection before writing; retry succeeds', () async {
      final dialogs = Dialogs(
        choose: () async {
          scope.invalidate();
          return dir.path;
        },
      );
      expect(await bytes(dialogs: dialogs), isNull);
      expect(await dir.list().isEmpty, isTrue);
      final path = await bytes();
      expect(await File(path!).readAsBytes(), [1, 2, 3]);
    });

    test('file copy starts after the picker lease ends and leaves source unchanged', () async {
      final source = File('${dir.path}/source');
      final content = Uint8List.fromList(List.generate(600000, (i) => i % 251));
      await source.writeAsBytes(content);
      var pickerFinished = false;
      final io = ExportIO()
        ..afterCopy = (_) async {
          expect(pickerFinished, isTrue);
        };
      final saved = await scope.run<String>(
        isCurrent: () => true,
        action: (lease) =>
            PrivateFileExporter(
              dialogs: Dialogs(choose: () async => dir.path),
              io: io,
            ).saveFile(
              source,
              dialogTitle: 'test',
              fileName: 'backup.enc',
              maxBytes: content.length,
              interaction: lease,
              duringPicker: (request) async {
                try {
                  return await request();
                } finally {
                  pickerFinished = true;
                }
              },
            ),
      );
      expect(await File(saved!).readAsBytes(), content);
      expect(await source.readAsBytes(), content);
    });

    test(
      'cancelled selection and a directory outside D produce no export',
      () async {
        expect(await bytes(dialogs: Dialogs(choose: () async => null)), isNull);
        await expectLater(
          bytes(dialogs: Dialogs(choose: () async => r'C:\Windows')),
          throwsA(isA<VaultException>()),
        );
        expect(await dir.list().isEmpty, isTrue);
      },
    );

    test('byte input is frozen before an asynchronous picker', () async {
      final picked = Completer<String?>();
      final input = Uint8List.fromList([1, 2, 3]);
      final result = bytes(
        input: input,
        dialogs: Dialogs(choose: () => picked.future),
      );
      input.fillRange(0, input.length, 9);
      picked.complete(dir.path);
      expect(await File((await result)!).readAsBytes(), [1, 2, 3]);
      expect(input, [9, 9, 9]);
    });

    for (final failure in ['write', 'flush', 'replace']) {
      test(
        '$failure failure removes partial card and permits a separate retry',
        () async {
          final io = ExportIO()..fail = failure;
          await expectLater(bytes(io: io), throwsA(isA<FileSystemException>()));
          await noExport();
          io.fail = null;
          final path = await bytes(io: io);
          expect(await File(path!).readAsBytes(), [1, 2, 3]);
        },
      );
    }

    for (final mode in ['bytes', 'file']) {
      test('$mode cancellation before rename produces no final file', () async {
        final io = ExportIO()..afterFlush = () async => scope.invalidate();
        String? saved;
        if (mode == 'bytes') {
          saved = await bytes(io: io);
        } else {
          final source = File('${dir.path}/source')
            ..writeAsBytesSync([1, 2, 3]);
          saved = await scope.run<String>(
            isCurrent: () => true,
            action: (lease) =>
                PrivateFileExporter(
                  io: io,
                  dialogs: Dialogs(choose: () async => dir.path),
                ).saveFile(
                  source,
                  dialogTitle: 'test',
                  fileName: 'backup.enc',
                  maxBytes: 3,
                  interaction: lease,
                ),
          );
          expect(await source.readAsBytes(), [1, 2, 3]);
        }
        expect(saved, isNull);
        await noExport();
      });
    }

    test(
      'acknowledged rename remains success after owner cancellation',
      () async {
        final io = ExportIO()..afterReplace = () async => scope.invalidate();
        final path = await bytes(io: io);
        expect(await File(path!).readAsBytes(), [1, 2, 3]);
      },
    );

    test('file growth during selection rejects the staged copy', () async {
      final source = File('${dir.path}/source')..writeAsBytesSync([1, 2, 3]);
      await expectLater(
        scope.run<String>(
          isCurrent: () => true,
          action: (lease) =>
              PrivateFileExporter(
                dialogs: Dialogs(
                  choose: () async {
                    await source.writeAsBytes([1, 2, 3, 4]);
                    return dir.path;
                  },
                ),
              ).saveFile(
                source,
                dialogTitle: 'test',
                fileName: 'backup.enc',
                maxBytes: 10,
                interaction: lease,
              ),
        ),
        throwsA(isA<VaultException>()),
      );
      await noExport();
    });

    test('automatic card output bypasses dialog but respects separate archive directory', () async {
      final archive = await Directory('${dir.path}/archive').create();
      final nested = await Directory('${archive.path}/nested').create();
      final sibling = Directory('${dir.path}/cards');
      final dialogs = Dialogs(
        choose: () => throw StateError('unexpected picker'),
      );
      for (final target in [archive, nested]) {
        await expectLater(
          bytes(dialogs: dialogs, separateFrom: archive, auto: target),
          throwsA(isA<VaultException>()),
        );
        expect(await target.list().where((f) => f is File).isEmpty, isTrue);
      }
      final saved = await bytes(
        dialogs: dialogs,
        separateFrom: archive,
        auto: sibling,
      );
      expect(await File(saved!).readAsBytes(), [1, 2, 3]);
      expect(dialogs.selections, 0);
    });

    for (final lateError in [false, true]) {
      test(
        'cancelled directory selection releases picker and staging before late error=$lateError',
        () async {
          final selected = Completer<String?>(), entered = Completer<void>();
          final nextSelected = Completer<String?>(),
              nextEntered = Completer<void>();
          final workflow = TransferWorkflow();
          addTearDown(workflow.dispose);
          var pickerActive = false;
          Future<String?> start(
            Completer<String?> pending,
            Completer<void> started,
          ) => workflow.run<String>(
            isCurrent: () => true,
            action: (operation) => operation.export(
              directory: dir,
              password: () async => 'password',
              encode: (file, _) async {
                await file.writeAsBytes([1, 2, 3]);
              },
              save: (file, lease) =>
                  PrivateFileExporter(
                    dialogs: Dialogs(
                      choose: () {
                        started.complete();
                        return pending.future;
                      },
                    ),
                  ).saveFile(
                    file,
                    dialogTitle: 'test',
                    fileName: 'backup.enc',
                    maxBytes: 3,
                    interaction: lease,
                    duringPicker: (request) async {
                      pickerActive = true;
                      try {
                        return await request();
                      } finally {
                        pickerActive = false;
                      }
                    },
                  ),
            ),
          );
          final old = start(selected, entered);
          await entered.future;
          workflow.invalidate();
          expect(await old.timeout(const Duration(seconds: 2)), isNull);
          expect(pickerActive, isFalse);
          final temp = Directory('${dir.path}/.runtime-temp');
          expect(
            await temp.list().map((f) => f.uri.pathSegments.last).toList(),
            [TransferArea.coordinatorLock],
          );
          final next = start(nextSelected, nextEntered);
          await nextEntered.future;
          if (lateError) {
            selected.completeError(StateError('late picker'));
          } else {
            selected.complete(dir.path);
          }
          await Future<void>.delayed(Duration.zero);
          expect(workflow.busy, isTrue);
          expect(pickerActive, isTrue);
          nextSelected.complete(dir.path);
          expect(await File((await next)!).readAsBytes(), [1, 2, 3]);
          expect(pickerActive, isFalse);
        },
      );
    }

    test(
      'cancelling only the export releases HomeController picker immunity',
      () async {
        final f = await CommitFixture.create();
        final controller = HomeController(f.vault, startTimer: false);
        addTearDown(() async {
          controller.dispose();
          await f.dispose();
        });
        await controller.start();
        await controller.login(CommitFixture.password);
        final pending = Completer<String?>(), entered = Completer<void>();
        final result = bytes(
          dialogs: Dialogs(
            choose: () {
              entered.complete();
              return pending.future;
            },
          ),
          picker: controller.duringPicker,
        );
        await entered.future;
        await controller.background();
        expect(f.vault.isFree, isFalse);
        scope.invalidate();
        expect(await result, isNull);
        await controller.background();
        expect(f.vault.isFree, isTrue);
        pending.complete(dir.path);
        await Future<void>.delayed(Duration.zero);
        await noExport();
      },
    );
  }, skip: !Platform.isWindows);

  test(
    'invalid names and empty content reject before opening any dialog',
    () async {
      final dialogs = Dialogs(
        native: true,
        write: (_) => throw StateError('unexpected save'),
      );
      for (final name in [
        '',
        '../escape',
        r'a\b',
        'bad:name',
        'trailing.',
        'space ',
      ]) {
        await expectLater(
          bytes(dialogs: dialogs, name: name),
          throwsArgumentError,
        );
      }
      await expectLater(
        bytes(dialogs: dialogs, input: Uint8List(0)),
        throwsA(isA<VaultException>()),
      );
      expect(dialogs.saves, 0);
    },
  );

  test(
    'native save is not submitted after cancellation during preparation',
    () async {
      final dialogs = Dialogs(native: true, write: (_) async => 'unexpected');
      final result = bytes(dialogs: dialogs);
      scope.invalidate();
      expect(await result, isNull);
      expect(dialogs.saves, 0);
    },
  );

  for (final outcome in ['acknowledged', 'cancelled', 'failed']) {
    test(
      'native $outcome result retains staging until completion after cancellation',
      () async {
        final submitted = Completer<void>(), saved = Completer<String?>();
        final workflow = TransferWorkflow();
        addTearDown(workflow.dispose);
        late File candidate;
        late Uint8List submittedBytes;
        final dialogs = Dialogs(
          native: true,
          write: (value) {
            submittedBytes = value;
            submitted.complete();
            return saved.future;
          },
        );
        final result = workflow.run<String>(
          isCurrent: () => true,
          action: (operation) => operation.export(
            directory: dir,
            password: () async => 'password',
            encode: (file, _) async {
              candidate = file;
              await file.writeAsBytes([1, 2, 3]);
            },
            save: (file, lease) =>
                PrivateFileExporter(dialogs: dialogs).saveFile(
                  file,
                  dialogTitle: 'test',
                  fileName: 'backup.enc',
                  maxBytes: 3,
                  interaction: lease,
                  duringPicker: (request) async {
                    try {
                      return await request();
                    } finally {
                      lease.ensureCurrent();
                    }
                  },
                ),
          ),
        );
        await submitted.future;
        workflow.invalidate();
        var finished = false;
        final observed = result.then((value) {
          finished = true;
          return value;
        });
        await Future<void>.delayed(Duration.zero);
        expect(finished, isFalse);
        expect(await candidate.readAsBytes(), [1, 2, 3]);
        expect(submittedBytes, [1, 2, 3]);
        if (outcome == 'failed') {
          saved.completeError(StateError('native write failed'));
        } else {
          saved.complete(outcome == 'acknowledged' ? 'native-path' : null);
        }
        expect(
          await observed,
          outcome == 'acknowledged' ? 'native-path' : null,
        );
        expect(await candidate.exists(), isFalse);
        expect(dialogs.saves, 1);
      },
    );
  }

  test(
    'current native save failure propagates once without implicit retry',
    () async {
      final dialogs = Dialogs(
        native: true,
        write: (_) async => throw StateError('failed'),
      );
      await expectLater(bytes(dialogs: dialogs), throwsStateError);
      expect(dialogs.saves, 1);
    },
  );
}
