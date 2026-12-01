import 'dart:io';
import 'dart:typed_data';

import 'package:app/core/archive_backup.dart';
import 'package:app/core/archive_crypto.dart';
import 'package:app/core/archive_file.dart';
import 'package:app/core/archive_layout.dart';
import 'package:app/core/backup_codec.dart';
import 'package:app/core/deniable_store.dart';
import 'package:app/core/key_derivation.dart';
import 'package:app/core/vault_exception.dart';
import 'package:app/core/visible_package.dart';
import 'package:app/core/visible_package_codec.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory directory;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('credential_security_');
  });
  tearDown(() async {
    await directory.delete(recursive: true);
  });

  DeniableStore store({KeyDerivationQueue? queue}) => DeniableStore(
    File('${directory.path}/diary.spaces'),
    memoryPower: 12,
    spaceSlots: 4,
    recordSlots: 16,
    spaceBytes: 8192,
    recordBytes: 8192,
    derivations: queue,
  );

  const valid = 'synthetic-password-\ufffd';
  final malformed = 'synthetic-password-${String.fromCharCode(0xd800)}';
  final invalid = throwsA(isA<VaultException>());

  test(
    'malformed creation input produces neither cards nor an archive',
    () async {
      var cardsSaved = false;
      await expectLater(
        store().initialize(
          creationPassword: 'synthetic-creation-credential-v5',
          initialPassword: malformed,
        ),
        invalid,
      );
      expect(cardsSaved, isFalse);
      expect(await File('${directory.path}/diary.spaces').exists(), isFalse);
    },
  );

  test(
    'invalid redemption and password changes preserve archive and reservation',
    () async {
      var calls = 0;
      final archive = store(
        queue: KeyDerivationQueue(
          worker: (input) {
            calls++;
            return deriveKeyInBackground(input);
          },
        ),
      );

      await archive.initialize(
        creationPassword: 'synthetic-creation-credential-v5',
        initialPassword: valid,
      );
      final file = File('${directory.path}/diary.spaces');
      final before = await file.readAsBytes();
      final session = (await archive.open(valid))!;
      try {
        final priorCalls = calls;
        for (final bad in [malformed, 'x' * 1025, '\u0344' * 513]) {
          await expectLater(archive.open(bad), invalid);
          await expectLater(archive.changePassword(session, bad), invalid);
          await expectLater(
            archive.createSpace(
              'synthetic-creation-credential-v5',
              bad,
              'new space',
            ),
            invalid,
          );
          expect(await file.readAsBytes(), before);
        }
        expect(calls, priorCalls);
        await archive.createSpace(
          'synthetic-creation-credential-v5',
          'another-valid-password',
          'new space',
        );
        final added = await archive.open('another-valid-password');
        expect(added, isNotNull);
        added?.dispose();
        await archive.changePassword(session, 'changed-valid-password');
        expect(await archive.open(valid), isNull);
        final changed = await archive.open('changed-valid-password');
        expect(changed, isNotNull);
        changed?.dispose();
      } finally {
        session.dispose();
      }
    },
  );

  test(
    'NFC-equivalent and public passwords still open real archives',
    () async {
      final archive = store();
      const original = 'private-cafe\u0301-密码😀';
      await archive.initialize(
        creationPassword: 'synthetic-creation-credential-v5',
        initialPassword: original,
      );
      for (final value in [original, 'private-café-密码😀', '']) {
        final session = await archive.open(value);
        expect(session, isNotNull);
        expect(session!.slot == 0, value.isEmpty);
        session.dispose();
      }
      expect(await archive.open('private-café-密码😀 '), isNull);
      expect(await archive.open('Private-café-密码😀'), isNull);
    },
  );

  test(
    'transfer codecs reject invalid passwords before reads, writes or KDF',
    () async {
      var calls = 0;
      final crypto = ArchiveCrypto(
        memoryPower: 12,
        derivations: KeyDerivationQueue(
          worker: (_) async {
            calls++;
            throw StateError('unexpected KDF');
          },
        ),
      );
      final layout = ArchiveLayout(
        spaceSlots: 4,
        recordSlots: 16,
        spaceBytes: 8192,
        recordBytes: 8192,
      );
      final backup = BackupCodec(layout, crypto);
      final visible = VisiblePackageCodec(crypto, maxEntryBytes: 8192);
      Future<Uint8List> read(int offset, int count) async {
        calls++;
        throw StateError('unexpected read');
      }

      Future<void> write(Uint8List bytes) async {
        calls++;
      }

      for (final bad in [malformed, 'x' * 1025, '\u0344' * 513]) {
        await expectLater(
          backup.encode(password: bad, read: read, write: write),
          invalid,
        );
        await expectLater(
          backup.decode(
            password: bad,
            fileBytes: backup.encodedBytes,
            read: read,
            write: write,
          ),
          invalid,
        );
        await expectLater(
          visible.encode(
            package: VisiblePackage([]),
            password: bad,
            write: write,
            maxEntries: 4,
          ),
          invalid,
        );
        await expectLater(
          visible.inspect(password: bad, fileBytes: 124, read: read),
          invalid,
        );
      }
      expect(calls, 0);
    },
  );

  test(
    'restore validates both credentials before opening even a missing backup',
    () async {
      final layout = ArchiveLayout(
        spaceSlots: 4,
        recordSlots: 16,
        spaceBytes: 8192,
        recordBytes: 8192,
      );
      var validated = false;
      final backup = ArchiveBackup(
        ArchiveFile(
          File('${directory.path}/target.spaces'),
          length: layout.totalBytes,
        ),
        BackupCodec(layout, ArchiveCrypto(memoryPower: 12)),
        validate: (_, _, _) async => validated = true,
      );
      final missing = File('${directory.path}/missing.backup');
      await expectLater(backup.restore(missing, malformed, valid), invalid);
      await expectLater(backup.restore(missing, valid, malformed), invalid);
      await expectLater(backup.restore(missing, valid, 'x' * 1025), invalid);
      expect(validated, isFalse);
      expect(await File('${directory.path}/target.spaces').exists(), isFalse);
      expect(
        directory.listSync().whereType<File>().where(
          (file) => !file.path.endsWith('.lock'),
        ),
        isEmpty,
      );
    },
  );

  test(
    'a valid replacement character remains a usable private password',
    () async {
      final archive = store();
      await archive.initialize(
        creationPassword: 'synthetic-creation-credential-v5',
        initialPassword: valid,
      );
      final opened = await archive.open(valid);
      try {
        expect(opened, isNotNull);
        expect(opened!.slot, isNot(0));
      } finally {
        opened?.dispose();
      }
    },
  );

  test(
    'malformed UTF16 cannot unlock a valid replacement-character password',
    () async {
      final archive = store();
      await archive.initialize(
        creationPassword: 'synthetic-creation-credential-v5',
        initialPassword: valid,
      );
      SpaceSession? unexpected;
      try {
        await expectLater(
          () async => unexpected = await archive.open(malformed),
          throwsA(isA<VaultException>()),
        );
      } finally {
        unexpected?.dispose();
      }
    },
  );

  test(
    'oversized creation password is rejected before card output and KDF',
    () async {
      var cardsSaved = false, workerStarted = false;
      final archive = store(
        queue: KeyDerivationQueue(
          worker: (_) async {
            workerStarted = true;
            throw StateError('unexpected KDF');
          },
        ),
      );
      await expectLater(
        archive.initialize(
          creationPassword: 'synthetic-creation-credential-v5',
          initialPassword: 'x' * 1025,
        ),
        throwsA(isA<VaultException>()),
      );
      expect(cardsSaved, isFalse);
      expect(workerStarted, isFalse);
      expect(await File('${directory.path}/diary.spaces').exists(), isFalse);
    },
  );
}
