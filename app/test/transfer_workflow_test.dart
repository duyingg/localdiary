import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:app/core/transfer_area.dart';
import 'package:app/ui/file_inputs.dart';
import 'package:app/ui/transfer_workflow.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/transfer_fixture.dart';

StreamSelection source() =>
    StreamSelection(() => Stream.value(Uint8List.fromList([1, 2, 3])));

void main() {
  late Directory directory;
  late TransferWorkflow workflow;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('workflow_');
    workflow = TransferWorkflow();
  });
  tearDown(() async {
    workflow.dispose();
    await directory.delete(recursive: true);
  });
  Future<void> clean() async {
    final root = Directory('${directory.path}/.runtime-temp');
    if (await root.exists()) {
      expect(await root.list().map((p) => p.uri.pathSegments.last).toList(), [
        TransferArea.coordinatorLock,
      ]);
    }
  }

  RestoreDialogs dialogs({int? cancel, List<String>? calls}) => (
    select: () async {
      calls?.add('select');
      return cancel == 0 ? null : source();
    },
    backupPassword: () async {
      calls?.add('backup');
      return cancel == 1 ? null : 'backup-secret';
    },
    confirm: () async {
      calls?.add('confirm');
      return cancel != 2;
    },
    spacePassword: () async {
      calls?.add('space');
      return cancel == 3 ? null : 'space-secret';
    },
  );

  test('restore sequences input, credentials and confirmation before reading and applying once', () async {
    final calls = <String>[];
    final result = await workflow.run<int>(
      isCurrent: () => true,
      action: (operation) => operation.restore(
        directory: directory,
        maxBytes: 3,
        dialogs: dialogs(calls: calls),
        apply: (file, credentials) async {
          calls.add('apply');
          expect(credentials, (
            backupPassword: 'backup-secret',
            spacePassword: 'space-secret',
          ));
          expect(await file.readAsBytes(), [1, 2, 3]);
          return 9;
        },
      ),
    );
    expect(result, 9);
    expect(calls, ['select', 'backup', 'confirm', 'space', 'apply']);
    await clean();
  });

  for (var cancel = 0; cancel < 4; cancel++) {
    test(
      'cancelling restore dialog $cancel never stages or applies a candidate',
      () async {
        var writes = 0;
        expect(
          await workflow.run<int>(
            isCurrent: () => true,
            action: (operation) => operation.restore(
              directory: directory,
              maxBytes: 3,
              dialogs: dialogs(cancel: cancel),
              apply: (_, _) async {
                writes++;
                return 1;
              },
            ),
          ),
          isNull,
        );
        expect(writes, 0);
        expect(await directory.list().isEmpty, isTrue);
      },
    );
  }

  test('invalidation detaches a pending picker; its late error cannot affect a new operation', () async {
    final oldPicker = Completer<PlatformFile?>(),
        newPicker = Completer<PlatformFile?>();
    Future<int?> start(Future<PlatformFile?> picker) => workflow.run<int>(
      isCurrent: () => true,
      action: (op) => op.importVisible(
        directory: directory,
        select: () => picker,
        password: () async => 'secret',
        apply: (_, _) async => 1,
      ),
    );
    final old = start(oldPicker.future);
    workflow.invalidate();
    expect(await old, isNull);
    final next = start(newPicker.future);
    oldPicker.completeError(StateError('late old picker'));
    await Future<void>.delayed(Duration.zero);
    expect(workflow.busy, isTrue);
    var repeats = 0;
    expect(
      await workflow.run<int>(
        isCurrent: () => true,
        action: (_) async {
          repeats++;
          return 2;
        },
      ),
      isNull,
    );
    expect(repeats, 0);
    newPicker.complete(source());
    expect(await next, 1);
    await clean();
  });

  test('a changed owner rejects a dialog result even without explicit invalidation', () async {
    var current = true, applied = 0;
    final result = await workflow.run<int>(
      isCurrent: () => current,
      action: (op) => op.importVisible(
        directory: directory,
        select: () async => source(),
        password: () async {
          current = false;
          return 'secret';
        },
        apply: (_, _) async {
          applied++;
          return 1;
        },
      ),
    );
    expect(result, isNull);
    expect(applied, 0);
    expect(await directory.list().isEmpty, isTrue);
  });

  test('stalled source is cancelled promptly and releases staging despite a stalled native cancel callback', () async {
    final listened = Completer<void>(), releaseCancel = Completer<void>();
    var cancellations = 0, applied = 0;
    final stream = StreamController<Uint8List>(
      onListen: listened.complete,
      onCancel: () {
        cancellations++;
        return releaseCancel.future;
      },
    );
    final result = workflow.run<int>(
      isCurrent: () => true,
      action: (op) => op.importVisible(
        directory: directory,
        select: () async => StreamSelection(() => stream.stream),
        password: () async => 'secret',
        apply: (_, _) async {
          applied++;
          return 1;
        },
      ),
    );
    await listened.future;
    workflow.invalidate();
    expect(await result.timeout(const Duration(seconds: 2)), isNull);
    expect(applied, 0);
    expect(cancellations, 1);
    await clean();
    releaseCancel.complete();
    await stream.close();
  });

  test('input timeout closes our output without waiting for a native cancellation callback', () async {
    final releaseCancel = Completer<void>();
    final stream = StreamController<Uint8List>(
      onCancel: () => releaseCancel.future,
    );
    final output = File('${directory.path}/partial');
    await expectLater(
      copyPrivateFile(
        StreamSelection(() => stream.stream),
        output,
        maxBytes: 10,
        inputTimeout: const Duration(milliseconds: 10),
      ),
      throwsA(isA<TimeoutException>()),
    );
    // On Windows this would fail if our writable handle remained open.
    await output.delete();
    releaseCancel.complete();
    await stream.close();
  });

  test('accepted import keeps its candidate alive and returns acknowledgement after invalidation', () async {
    final accepted = Completer<void>(), release = Completer<void>();
    late File candidate;
    final result = workflow.run<int>(
      isCurrent: () => true,
      action: (op) => op.importVisible(
        directory: directory,
        select: () async => source(),
        password: () async => 'secret',
        apply: (file, _) async {
          candidate = file;
          accepted.complete();
          await release.future;
          expect(await file.readAsBytes(), [1, 2, 3]);
          return 2;
        },
      ),
    );
    await accepted.future;
    workflow.invalidate();
    expect(await candidate.exists(), isTrue);
    release.complete();
    expect(await result, 2);
    await clean();
  });

  test('cancelled export waits for an accepted encoder to release the file before cleanup and never saves', () async {
    final accepted = Completer<void>(), release = Completer<void>();
    late File candidate;
    var saved = 0;
    final result = workflow.run<String>(
      isCurrent: () => true,
      action: (op) => op.export(
        directory: directory,
        password: () async => 'secret',
        encode: (file, _) async {
          candidate = file;
          await file.writeAsBytes([1]);
          accepted.complete();
          await release.future;
          await file.writeAsBytes([2]);
        },
        save: (_, _) async {
          saved++;
          return 'saved';
        },
      ),
    );
    await accepted.future;
    workflow.invalidate();
    expect(await candidate.exists(), isTrue);
    release.complete();
    expect(await result, isNull);
    expect(saved, 0);
    await clean();
  });

  test(
    'a native save acknowledgement survives invalidation after it has written',
    () async {
      expect(
        await workflow.run<String>(
          isCurrent: () => true,
          action: (op) => op.export(
            directory: directory,
            password: () async => 'secret',
            encode: (file, _) async {
              await file.writeAsBytes([1]);
            },
            save: (file, interaction) async {
              interaction.ensureCurrent();
              expect(await file.readAsBytes(), [1]);
              workflow.invalidate();
              return 'acknowledged-path';
            },
          ),
        ),
        'acknowledged-path',
      );
      await clean();
    },
  );

  test(
    'apply errors release staged input and do not retry the command',
    () async {
      var writes = 0;
      await expectLater(
        workflow.run<int>(
          isCurrent: () => true,
          action: (op) => op.importVisible(
            directory: directory,
            select: () async => source(),
            password: () async => 'secret',
            apply: (_, _) async {
              writes++;
              throw StateError('write failed');
            },
          ),
        ),
        throwsStateError,
      );
      expect(writes, 1);
      await clean();
    },
  );
}
