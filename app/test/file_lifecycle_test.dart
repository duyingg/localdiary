import 'dart:async';
import 'dart:io';

import 'package:app/core/archive_file.dart';
import 'package:app/core/file_guard.dart';
import 'package:app/core/recovery_policy.dart';
import 'package:app/core/staging_files.dart';
import 'package:app/core/transfer_area.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fault_archive_io.dart';

class DeniedCleanup extends TransferFileIO {
  @override
  Future<void> deleteFile(File file) async =>
      throw const FileSystemException('delete denied');
}

void main() {
  late Directory directory;
  late Directory root;
  late TransferArea area;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('owned_file_lifecycle_');
    root = await Directory('${directory.path}/transfers').create();
    area = TransferArea(root);
  });
  tearDown(() async => directory.delete(recursive: true));

  Future<Directory> abandoned({
    String? name,
    bool payload = true,
    bool lock = true,
  }) async {
    final child = await Directory(
      '${root.path}/${name ?? 'sengmao-transfer-v1-${pid + 1}-${StagingFiles.token()}'}',
    ).create();
    if (payload) {
      await File('${child.path}/payload').writeAsString('encrypted candidate');
    }
    if (lock) await File('${child.path}/owner.lock').create();
    return child;
  }

  test('recovers only exact reserved files and leaves target/other stages untouched', () async {
    final file = File('${directory.path}/records.spaces')
      ..writeAsStringSync('keep');
    final stale = File(
      '${file.path}.sengmao-stage-v1-${pid + 1}-${StagingFiles.token()}.tmp',
    )..writeAsStringSync('partial');
    final current = StagingFiles.next(file)
      ..writeAsStringSync('possibly active');
    final old = File('${file.path}.${StagingFiles.token()}.tmp')
      ..writeAsStringSync('old ambiguous');
    final other = StagingFiles.next(File('${directory.path}/other.spaces'))
      ..writeAsStringSync('other');
    await ArchiveFile(
      file,
      length: 4,
    ).access((tx) async => expect(await tx.read(0, 4), 'keep'.codeUnits));
    expect(await stale.exists(), isFalse);
    for (final retained in [file, current, old, other]) {
      expect(await retained.exists(), isTrue);
    }
  });

  test('current-process live transfer survives parallel recovery and second transfer', () async {
    final entered = Completer<File>();
    final release = Completer<void>();
    final pending = area.withFile((file) async {
      await file.writeAsString('active');
      entered.complete(file);
      await release.future;
      expect(await file.readAsString(), 'active');
      return 'committed';
    });
    final active = await entered.future;
    expect(await area.recover(), 0);
    await area.withFile((file) async => file.writeAsString('second'));
    expect(await active.exists(), isTrue);
    release.complete();
    expect(await pending, 'committed');
    expect(await active.parent.exists(), isFalse);
  });

  test(
    'abandoned candidate includes transaction stages and is recovered once',
    () async {
      final child = await abandoned();
      await File('${child.path}/payload.lock').create();
      await StagingFiles.next(File('${child.path}/payload'))
          .writeAsString('partial transaction');
      expect(await area.recover(), 1);
      expect(await child.exists(), isFalse);
      expect(await area.recover(), 0);
      expect(await root.list().map((e) => e.uri.pathSegments.last).toList(), [
        TransferArea.coordinatorLock,
      ]);
    },
  );

  test('interrupted directory creation and interrupted final cleanup are recoverable', () async {
    final empty = await abandoned(payload: false, lock: false);
    final noOwner = await abandoned(lock: false);
    expect(await area.recover(), 2);
    expect(await empty.exists(), isFalse);
    expect(await noOwner.exists(), isFalse);
  });

  for (final extra in ['notes.txt', 'nested']) {
    test('unknown $extra protects every file in a candidate', () async {
      final child = await abandoned();
      if (extra == 'nested') {
        await Directory('${child.path}/payload.lock').create();
      } else {
        await File('${child.path}/$extra').writeAsString('user file');
      }
      expect(await area.recover(), 0);
      expect(
        await File('${child.path}/payload').readAsString(),
        'encrypted candidate',
      );
      expect(await File('${child.path}/owner.lock').exists(), isTrue);
    });
  }

  test('legacy, malformed and current-PID names are never swept', () async {
    final names = [
      'transfer_old',
      'sengmao-transfer-v1-0-${StagingFiles.token()}',
      'sengmao-transfer-v1-${pid + 1}-short',
      'sengmao-transfer-v1-$pid-${StagingFiles.token()}',
    ];
    final children = <Directory>[];
    for (final name in names) {
      children.add(await abandoned(name: name));
    }
    expect(await area.recover(), 0);
    for (final child in children) {
      expect(await child.exists(), isTrue);
    }
  });

  test('oversized file manifest is retained without partial removal', () async {
    final child = await abandoned();
    for (var i = 0; i < 64; i++) {
      await StagingFiles.next(File('${child.path}/payload'))
          .writeAsString('stale');
    }
    expect(await area.recover(), 0);
    expect(await child.list().length, 66);
  });

  test(
    'cleanup denial preserves both successful result and original action error',
    () async {
      final failing = TransferArea(root, io: DeniedCleanup());
      late File retained;
      expect(
        await failing.withFile((file) async {
          retained = file;
          await file.writeAsString('committed');
          return 17;
        }),
        17,
      );
      expect(await retained.readAsString(), 'committed');
      await expectLater(
        failing.withFile((file) async {
          await file.writeAsString('partial');
          throw StateError('original action error');
        }),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'original action error',
          ),
        ),
      );
      // A release closes the handle, even when deletion fails.
      final owner = await File('${retained.parent.path}/owner.lock')
          .open(mode: FileMode.append);
      await owner.lock(FileLock.exclusive);
      await owner.close();
    },
  );

  test('unexpected files created during an owned action are not recursively deleted', () async {
    late Directory retained;
    expect(
      await area.withFile((file) async {
        retained = file.parent;
        await file.writeAsString('keep with unknown');
        await File('${file.parent.path}/user.txt').writeAsString('user file');
        return true;
      }),
      isTrue,
    );
    expect(
      await File('${retained.path}/payload').readAsString(),
      'keep with unknown',
    );
    expect(await File('${retained.path}/user.txt').readAsString(), 'user file');
  });

  test(
    'stale policy staging is discarded without silently choosing a policy',
    () async {
      final file = File('${directory.path}/policy.json');
      final stale = File(
        '${file.path}.sengmao-stage-v1-${pid + 1}-${StagingFiles.token()}.tmp',
      )..writeAsStringSync('partial');
      expect(await RecoveryPolicyStore(file).read(), isNull);
      expect(await stale.exists(), isFalse);
      expect(await file.exists(), isFalse);
    },
  );

  for (final failure in ['write', 'flush', 'replace']) {
    test(
      'policy $failure failure never publishes a choice and can be retried',
      () async {
        final file = File('${directory.path}/policy.json');
        final io = FaultIO()..fail = failure;
        final policy = RecoveryPolicyStore(file, fileIO: io);
        await expectLater(
          policy.choose(RecoveryPolicy.available),
          throwsA(isA<FileSystemException>()),
        );
        expect(await policy.read(), isNull);
        expect(
          await directory.list().where((e) => e.path.endsWith('.tmp')).toList(),
          isEmpty,
        );
        io.fail = null;
        expect(
          await policy.choose(RecoveryPolicy.available),
          RecoveryPolicy.available,
        );
      },
    );
  }

  test('canonical policy paths share the same choice queue', () async {
    final first = RecoveryPolicyStore(File('${directory.path}/policy.json'));
    final second = RecoveryPolicyStore(File('${directory.path}/./policy.json'));
    final attempts = await Future.wait([
      first
          .choose(RecoveryPolicy.available)
          .then((_) => true, onError: (_) => false),
      second
          .choose(RecoveryPolicy.unavailable)
          .then((_) => true, onError: (_) => false),
    ]);
    expect(attempts.where((v) => v).length, 1);
    expect(await first.read(), await second.read());
  });

  test(
    'linked candidates and linked payloads never delete outside targets',
    () async {
      final outside = await Directory('${directory.path}/outside').create();
      final sentinel = File('${outside.path}/payload')
        ..writeAsStringSync('untouched');
      final candidate = Link(
        '${root.path}/sengmao-transfer-v1-${pid + 1}-${StagingFiles.token()}',
      );
      final child = await abandoned(payload: false);
      final payload = Link('${child.path}/payload');
      try {
        await candidate.create(outside.path);
        await payload.create(outside.path);
        expect(await area.recover(), 0);
        expect(await sentinel.readAsString(), 'untouched');
        expect(await candidate.exists(), isTrue);
        expect(await payload.exists(), isTrue);
        expect(
          await FileGuard.directChild(
            root,
            Directory(candidate.path),
            FileSystemEntityType.directory,
          ),
          isFalse,
        );
      } finally {
        if (await candidate.exists()) await candidate.delete();
        if (await payload.exists()) await payload.delete();
      }
    },
  );
}
