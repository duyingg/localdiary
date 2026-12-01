import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:app/core/archive_crypto.dart';
import 'package:app/core/archive_layout.dart';
import 'package:app/core/backup_codec.dart';
import 'package:app/core/deniable_store.dart';
import 'package:app/core/independent_vault.dart';
import 'package:app/core/key_derivation.dart';
import 'package:app/core/recovery_policy.dart';
import 'package:app/core/vault_exception.dart';
import 'package:app/core/visible_package.dart';
import 'package:app/core/visible_package_codec.dart';
import 'package:flutter_test/flutter_test.dart';

class ObservedQueue extends KeyDerivationQueue {
  ObservedQueue({required super.worker});
  void Function(String)? submitted;
  @override
  Future<Uint8List> derive(
    String password,
    List<int> salt, {
    required int memoryPower,
    void Function()? ensureCurrent,
  }) {
    final result = super.derive(
      password,
      salt,
      memoryPower: memoryPower,
      ensureCurrent: ensureCurrent,
    );
    submitted?.call(password);
    return result;
  }
}

class Harness {
  final blocker = Completer<Uint8List>();
  final computed = <String>[];
  late final queue = ObservedQueue(
    worker: (input) {
      computed.add(input.password);
      return input.password == 'blocker'
          ? blocker.future
          : deriveKeyInBackground(input);
    },
  );
  Future<Uint8List> occupy() =>
      queue.derive('blocker', Uint8List(16), memoryPower: 12);
  Future<void> submitted(String password) {
    final gate = Completer<void>();
    queue.submitted = (value) {
      if (value == password && !gate.isCompleted) gate.complete();
    };
    return gate.future;
  }

  void release() => blocker.complete(Uint8List(32));
}

void main() {
  const secret = 'lifecycle-password-123456789';
  late Directory directory;
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('kdf_lifecycle_');
  });
  tearDown(() async {
    final parent = await Directory.systemTemp.resolveSymbolicLinks();
    final actual = await directory.resolveSymbolicLinks();
    expect(Directory(actual).parent.path.toLowerCase(), parent.toLowerCase());
    expect(
      directory.uri.pathSegments.where((s) => s.isNotEmpty).last,
      startsWith('kdf_lifecycle_'),
    );
    await directory.delete(recursive: true);
  });
  Future<DeniableStore> store(Harness h) async {
    final result = DeniableStore(
      File('${directory.path}/archive'),
      memoryPower: 12,
      spaceSlots: 4,
      recordSlots: 16,
      spaceBytes: 8192,
      recordBytes: 8192,
      derivations: h.queue,
    );
    await result.initialize(
      creationPassword: 'synthetic-creation-credential-v5',
      initialPassword: secret,
    );
    h.computed.clear();
    return result;
  }

  test(
    'lock skips queued login KDF and permits a subsequent real login',
    () async {
      final h = Harness();
      final storage = await store(h);
      final original = await storage.file.readAsBytes();
      final vault = IndependentVault(
        storage,
        recoveryPolicy: RecoveryPolicy.available,
      );
      addTearDown(vault.lock);
      final occupied = h.occupy();
      final submitted = h.submitted(secret);
      final opening = vault.unlock(secret);
      final rejected = expectLater(opening, throwsA(isA<VaultException>()));
      await submitted;
      vault.lock();
      h.release();
      await occupied;
      await rejected;
      expect(h.computed, ['blocker']);
      expect(vault.session, isNull);
      await vault.unlock(secret);
      expect(vault.unlocked, isTrue);
      expect(h.computed, ['blocker', secret]);
      expect(await storage.file.readAsBytes(), original);
    },
  );

  test(
    'disposed password change skips queued KDF without modifying archive',
    () async {
      final h = Harness();
      final storage = await store(h);
      final session = (await storage.open(secret))!;
      final original = await storage.file.readAsBytes();
      h.computed.clear();
      final occupied = h.occupy();
      const next = 'replacement-password-987654321';
      final submitted = h.submitted(next);
      final changing = storage.changePassword(session, next);
      final rejected = expectLater(changing, throwsA(isA<VaultException>()));
      await submitted;
      session.dispose();
      h.release();
      await occupied;
      await rejected;
      expect(h.computed, ['blocker']);
      expect(await storage.file.readAsBytes(), original);
      final reopened = await storage.open(secret);
      expect(reopened, isNotNull);
      reopened?.dispose();
    },
  );

  for (final kind in [
    'backup encode',
    'backup decode',
    'visible encode',
    'visible decode',
    'recovery seal',
    'recovery open',
  ]) {
    test('$kind skips expired queued KDF before emitting data', () async {
      final h = Harness();
      final crypto = ArchiveCrypto(memoryPower: 12, derivations: h.queue);
      final layout = ArchiveLayout(
        spaceSlots: 4,
        recordSlots: 8,
        spaceBytes: 4096,
        recordBytes: 4096,
      );
      final backup = BackupCodec(layout, crypto);
      final visible = VisiblePackageCodec(crypto, maxEntryBytes: 10000);
      final raw = Uint8List(layout.totalBytes);
      final prepared = BytesBuilder();
      if (kind == 'backup decode') {
        await backup.encode(
          password: secret,
          read: (o, n) async => raw.sublist(o, o + n),
          write: (b) async => prepared.add(b),
        );
      } else if (kind == 'visible decode') {
        await visible.encode(
          package: VisiblePackage([]),
          password: secret,
          maxEntries: 4,
          write: (b) async => prepared.add(b),
        );
      } else if (kind == 'recovery open') {
        prepared.add(
          await crypto.sealPackage(
            {'message': 'private'},
            secret,
            'test-recovery',
          ),
        );
      }
      final input = prepared.takeBytes();
      final emitted = BytesBuilder();
      var current = true;
      void check() {
        if (!current) throw VaultException('expired');
      }

      Future<Uint8List> read(int o, int n) async => input.sublist(o, o + n);
      Future<void> write(Uint8List b) async => emitted.add(b);
      h.computed.clear();
      final occupied = h.occupy();
      final submitted = h.submitted(secret);
      final Future<Object?> work = switch (kind) {
        'backup encode' => backup.encode(
          password: secret,
          read: (o, n) async => raw.sublist(o, o + n),
          write: write,
          ensureCurrent: check,
        ),
        'backup decode' => backup.decode(
          password: secret,
          fileBytes: input.length,
          read: read,
          write: write,
          ensureCurrent: check,
        ),
        'visible encode' => visible.encode(
          package: VisiblePackage([]),
          password: secret,
          maxEntries: 4,
          write: write,
          ensureCurrent: check,
        ),
        'visible decode' => visible.decode(
          password: secret,
          fileBytes: input.length,
          read: read,
          maxEntries: 4,
          ensureCurrent: check,
        ),
        'recovery seal' => crypto.sealPackage(
          {'message': 'private'},
          secret,
          'test-recovery',
          ensureCurrent: check,
        ),
        _ => crypto.openPackage(
          input,
          secret,
          'test-recovery',
          ensureCurrent: check,
        ),
      };
      final rejected = expectLater(work, throwsA(isA<VaultException>()));
      await submitted;
      current = false;
      h.release();
      await occupied;
      await rejected;
      expect(h.computed, ['blocker']);
      expect(emitted.length, 0);
      expect(await crypto.derive(secret, Uint8List(16)), hasLength(32));
    });
  }
}
