import 'dart:io';

import 'package:app/core/archive_crypto.dart';
import 'package:app/core/archive_file.dart';
import 'package:app/core/transfer_area.dart';
import 'package:app/core/transfer_file.dart';
import 'package:app/core/vault_exception.dart';
import 'package:app/core/visible_package.dart';
import 'package:app/core/visible_package_codec.dart';
import 'package:app/core/visible_package_file.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/commit_fixture.dart';

const secret = 'package-file-password-123456789';

class PackageFaultIO extends ArchiveFileIO {
  String? failure;
  Future<void> Function()? afterFlush, afterReplace;
  @override
  Future<void> write(RandomAccessFile output, List<int> bytes) async {
    await super.write(output, bytes);
    if (failure == 'write') throw const FileSystemException('write failure');
  }

  @override
  Future<void> flush(RandomAccessFile output) async {
    await super.flush(output);
    if (failure == 'flush') throw const FileSystemException('flush failure');
    await afterFlush?.call();
  }

  @override
  Future<void> copy(File source, File destination) async {
    await super.copy(source, destination);
    if (failure == 'copy') throw const FileSystemException('copy failure');
  }

  @override
  Future<void> replace(File staged, File destination) async {
    if (failure == 'replace') throw const FileSystemException('rename failure');
    await super.replace(staged, destination);
    await afterReplace?.call();
  }
}

void main() {
  late CommitFixture f;
  setUp(() async => f = await CommitFixture.create());
  tearDown(() => f.dispose());
  Future<void> clean() async {
    final root = Directory('${f.directory.path}/.runtime-temp');
    if (await root.exists()) {
      expect(await root.list().map((e) => e.uri.pathSegments.last).toList(), [
        TransferArea.coordinatorLock,
      ]);
    }
    expect(
      await f.directory.list().where((e) => e.path.endsWith('.tmp')).isEmpty,
      isTrue,
    );
  }

  VisiblePackageFile files({PackageFaultIO? io}) => VisiblePackageFile(
    VisiblePackageCodec(ArchiveCrypto(memoryPower: 12), maxEntryBytes: 100000),
    dataDirectory: f.directory,
    io: io ?? const ArchiveFileIO(),
  );
  final package = VisiblePackage([commitEntry('export', id: 'export')]);

  test('export into a caller transfer keeps preparation at the archive root and cleans both leases', () async {
    await withTransferFile(f.directory, (output) async {
      await f.store.writeVisiblePackage(output, package, secret);
      expect(
        await Directory('${output.parent.path}/.runtime-temp').exists(),
        isFalse,
      );
      expect(
        (await f.store.readVisiblePackage(
          output,
          secret,
          maxEntries: 4,
        )).entries.single.body,
        'export',
      );
    });
    await clean();
  });

  test('existing destination is preserved and empty authenticated packages do not write an archive', () async {
    final existing = File('${f.directory.path}/keep')
      ..writeAsStringSync('sentinel');
    await expectLater(
      files().write(existing, package, secret, maxEntries: 4),
      throwsA(isA<VaultException>()),
    );
    expect(await existing.readAsString(), 'sentinel');
    final empty = File('${f.directory.path}/empty.odpkg');
    await f.store.writeVisiblePackage(empty, VisiblePackage([]), secret);
    final before = await f.store.file.readAsBytes();
    final writes = f.io.replacements;
    expect(await f.vault.importVisiblePackage(empty, secret), 0);
    expect(await f.store.file.readAsBytes(), before);
    expect(f.io.replacements, writes);
    await clean();
  });

  for (final stage in ['write', 'flush', 'copy', 'replace']) {
    test(
      '$stage failure cleans encrypted preparation and permits retry',
      () async {
        final target = File('${f.directory.path}/output.odpkg');
        final io = PackageFaultIO()..failure = stage;
        await expectLater(
          files(io: io).write(target, package, secret, maxEntries: 4),
          throwsA(isA<FileSystemException>()),
        );
        expect(await target.exists(), isFalse);
        await clean();
        io.failure = null;
        await files(io: io).write(target, package, secret, maxEntries: 4);
        expect(
          (await files().read(
            target,
            secret,
            maxEntries: 4,
          )).entries.single.body,
          'export',
        );
        await clean();
      },
    );
  }

  test('cancellation before publication rejects; cancellation after rename preserves acknowledgement', () async {
    var current = true;
    void check() {
      if (!current) throw InteractionCancelled();
    }

    final target = File('${f.directory.path}/output.odpkg');
    final io = PackageFaultIO()..afterFlush = () async => current = false;
    await expectLater(
      files(io: io)
          .write(target, package, secret, maxEntries: 4, ensureCurrent: check),
      throwsA(isA<InteractionCancelled>()),
    );
    expect(await target.exists(), isFalse);
    await clean();
    current = true;
    io.afterFlush = null;
    io.afterReplace = () async => current = false;
    await files(io: io)
        .write(target, package, secret, maxEntries: 4, ensureCurrent: check);
    expect(
      (await files().read(target, secret, maxEntries: 4)).entries.single.body,
      'export',
    );
    await clean();
  });

  test('wrong password, final authentication failure and capacity rejection never partially import', () async {
    final target = File('${f.directory.path}/input.odpkg');
    await f.store.writeVisiblePackage(
      target,
      VisiblePackage([
        commitEntry('first', id: 'first'),
        commitEntry('second', id: 'second'),
      ]),
      secret,
    );
    final valid = await target.readAsBytes();
    final over = File('${f.directory.path}/too-many.odpkg');
    await f.store.writeVisiblePackage(
      over,
      VisiblePackage([
        for (var i = 0; i < 4; i++) commitEntry('record $i', id: 'id$i'),
      ]),
      secret,
    );
    final before = await f.store.file.readAsBytes();
    final writes = f.io.replacements;
    await expectLater(
      f.vault.importVisiblePackage(target, 'wrong-password'),
      throwsA(isA<VaultException>()),
    );
    valid[valid.length - 1] ^= 1;
    await target.writeAsBytes(valid);
    await expectLater(
      f.vault.importVisiblePackage(target, secret),
      throwsA(isA<VaultException>()),
    );
    await expectLater(
      f.vault.importVisiblePackage(over, secret),
      throwsA(isA<VaultException>()),
    );
    expect(await f.store.file.readAsBytes(), before);
    expect(f.io.replacements, writes);
    expect((await f.vault.listEntries()).single.body, 'original');
    await clean();
  });

  test(
    'new framed package keeps acknowledged atomic import count through locking',
    () async {
      final target = File('${f.directory.path}/input.odpkg');
      await f.store.writeVisiblePackage(
        target,
        VisiblePackage([
          commitEntry('first', id: 'first'),
          commitEntry('second', id: 'second'),
        ]),
        secret,
      );
      final writes = f.io.replacements;
      f.io.afterReplace = () async => f.vault.lock();
      expect(await f.vault.importVisiblePackage(target, secret), 2);
      expect(f.io.replacements, writes + 1);
      await f.vault.unlock(CommitFixture.password);
      expect(
        (await f.vault.listEntries()).map((e) => e.body),
        containsAll(['original', 'first', 'second']),
      );
      await clean();
    },
  );
}
