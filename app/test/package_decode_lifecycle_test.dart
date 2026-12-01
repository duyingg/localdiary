import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:app/core/archive_crypto.dart';
import 'package:app/core/deniable_store.dart';
import 'package:app/core/independent_vault.dart';
import 'package:app/core/key_derivation.dart';
import 'package:app/core/package_decoder.dart';
import 'package:app/core/recovery_policy.dart';
import 'package:app/core/record_version.dart';
import 'package:app/core/vault_exception.dart';
import 'package:app/core/visible_package.dart';
import 'package:app/core/visible_package_codec.dart';
import 'package:app/core/visible_package_file.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/commit_fixture.dart' show commitEntry;
import 'support/fault_archive_io.dart';

class _IO extends FaultIO {
  _IO(this.archive);
  final File archive;
  int replacements = 0;
  @override
  Future<void> replace(File staged, File destination) async {
    await super.replace(staged, destination);
    if (await FileSystemEntity.identical(destination.path, archive.path)) {
      replacements++;
    }
  }
}

class _Store extends DeniableStore {
  _Store(super.file, _IO io, PackageDecodeLauncher start)
    : super(
        fileIO: io,
        startPackageDecode: start,
        memoryPower: 12,
        spaceSlots: 4,
        recordSlots: 16,
        spaceBytes: 8192,
        recordBytes: 8192,
      );
  int attempts = 0;
  @override
  Future<List<int>> replaceRecords(
    SpaceSession session,
    List<int> previous,
    List<Map<String, dynamic>> contents, {
    List<String>? recipients,
    String? clearRecoveryDraftId,
    EditTarget? precondition,
  }) {
    attempts++;
    return super.replaceRecords(
      session,
      previous,
      contents,
      recipients: recipients,
      clearRecoveryDraftId: clearRecoveryDraftId,
      precondition: precondition,
    );
  }
}

class _HeldResult implements PackageDecodeJob {
  _HeldResult(this.inner, Completer<void> ready, Future<void> release) {
    result = inner.result.then((value) async {
      ready.complete();
      await release;
      return value;
    });
  }
  final PackageDecodeJob inner;
  @override
  late final Future<VisiblePackage> result;
  @override
  void cancel() => inner.cancel();
}

class _Queue extends KeyDerivationQueue {
  _Queue({super.worker});
  void Function(String)? onSubmit;
  @override
  Future<Uint8List> derive(
    String password,
    List<int> salt, {
    required int memoryPower,
    void Function()? ensureCurrent,
  }) {
    onSubmit?.call(password);
    return super.derive(
      password,
      salt,
      memoryPower: memoryPower,
      ensureCurrent: ensureCurrent,
    );
  }
}

void main() {
  const owner = 'synthetic-decode-owner-password',
      secret = 'synthetic-decode-package-password';
  late Directory directory;
  late _Store store;
  late _IO io;
  late IndependentVault vault;
  PackageDecodeLauncher? intercept;
  final keys = <Uint8List>[];
  setUp(() async {
    intercept = null;
    keys.clear();
    directory = await Directory.systemTemp.createTemp(
      'package_decode_lifecycle_',
    );
    io = _IO(File('${directory.path}/test.spaces'));
    store = _Store(io.archive, io, (request, {required read, ensureCurrent}) {
      keys.add(request.key);
      return (intercept ?? PackageDecodeJob.start)(
        request,
        read: read,
        ensureCurrent: ensureCurrent,
      );
    });
    await store.initialize(
      creationPassword: 'synthetic-creation-credential-v5',
      initialPassword: owner,
    );
    vault = IndependentVault(store, recoveryPolicy: RecoveryPolicy.available);
    await vault.unlock(owner);
    await vault.putEntry(commitEntry('original'));
    io.replacements = store.attempts = 0;
  });
  tearDown(() async {
    vault.lock();
    final actual = Directory(await directory.resolveSymbolicLinks());
    if (await actual.parent.resolveSymbolicLinks() !=
            await Directory.systemTemp.resolveSymbolicLinks() ||
        !actual.uri.pathSegments
            .where((s) => s.isNotEmpty)
            .last
            .startsWith('package_decode_lifecycle_')) {
      throw StateError('refusing cleanup outside owned temporary directory');
    }
    await actual.delete(recursive: true);
  });
  Future<File> package() async {
    final file = File('${directory.path}/source.package');
    await store.writeVisiblePackage(
      file,
      VisiblePackage([
        commitEntry('one', id: 'source-one'),
        commitEntry('two', id: 'source-two'),
      ]),
      secret,
    );
    io.replacements = 0;
    return file;
  }

  Future<void> unchanged(
    Uint8List archive,
    File source,
    Uint8List original,
  ) async {
    expect(store.attempts, 0);
    expect(io.replacements, 0);
    expect(await store.file.readAsBytes(), archive);
    expect(await source.readAsBytes(), original);
    expect(keys.expand((k) => k), everyElement(0));
    // Windows cannot rename an input whose read handle was left open.
    final moved = await source.rename('${source.path}.closed');
    await moved.rename(source.path);
  }

  test('locked import waits for the pending host read, makes no commit and retries', () async {
    final source = await package();
    final archive = await store.file.readAsBytes(),
        original = await source.readAsBytes();
    final ready = Completer<void>(), release = Completer<void>();
    var settled = false, exited = false;
    intercept = (request, {required read, ensureCurrent}) =>
        PackageDecodeJob.start(
          request,
          ensureCurrent: ensureCurrent,
          read: (o, n) async {
            ready.complete();
            await release.future;
            try {
              return await read(o, n);
            } finally {
              exited = true;
            }
          },
        );
    final rejected = expectLater(
      vault
          .importVisiblePackage(source, secret)
          .whenComplete(() => settled = true),
      throwsA(isA<VaultException>()),
    );
    await ready.future;
    vault.lock();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(settled, isFalse);
    release.complete();
    await rejected;
    expect(exited, isTrue);
    await unchanged(archive, source, original);
    intercept = null;
    await vault.unlock(owner);
    expect(await vault.importVisiblePackage(source, secret), 2);
    expect(store.attempts, 1);
    expect(io.replacements, 1);
    final imported = (await vault.listEntries())
        .where((e) => e.body != 'original')
        .toList();
    expect(imported.map((e) => e.body).toSet(), {'one', 'two'});
    expect(
      imported.any((e) => {'source-one', 'source-two'}.contains(e.id)),
      isFalse,
    );
  });

  test(
    'complete but delayed worker result cannot enter storage after locking',
    () async {
      final source = await package();
      final archive = await store.file.readAsBytes(),
          original = await source.readAsBytes();
      final ready = Completer<void>(), release = Completer<void>();
      intercept = (request, {required read, ensureCurrent}) => _HeldResult(
        PackageDecodeJob.start(
          request,
          read: read,
          ensureCurrent: ensureCurrent,
        ),
        ready,
        release.future,
      );
      final rejected = expectLater(
        vault.importVisiblePackage(source, secret),
        throwsA(isA<VaultException>()),
      );
      await ready.future;
      expect(keys.single, everyElement(0));
      vault.lock();
      release.complete();
      await rejected;
      await unchanged(archive, source, original);
    },
  );

  test('decoder startup failure clears the key, closes input and permits one atomic retry', () async {
    final source = await package();
    final archive = await store.file.readAsBytes(),
        original = await source.readAsBytes();
    intercept = (_, {required read, ensureCurrent}) =>
        throw StateError('injected startup failure');
    await expectLater(
      vault.importVisiblePackage(source, secret),
      throwsStateError,
    );
    await unchanged(archive, source, original);
    intercept = null;
    expect(await vault.importVisiblePackage(source, secret), 2);
    expect(store.attempts, 1);
    expect(io.replacements, 1);
  });

  test('invalid final authentication refuses every entry and preserves archive and source', () async {
    final source = await package();
    final bad = await source.readAsBytes();
    bad[bad.length - 1] ^= 1;
    await source.writeAsBytes(bad, flush: true);
    final archive = await store.file.readAsBytes();
    await expectLater(
      vault.importVisiblePackage(source, secret),
      throwsA(isA<VaultException>()),
    );
    await unchanged(archive, source, bad);
    expect((await vault.listEntries()).single.body, 'original');
  });

  test(
    'malformed file header rejects before key derivation or decoder startup',
    () async {
      final source = await package();
      var computed = 0, launched = 0;
      final queue = _Queue(
        worker: (input) async {
          computed++;
          return deriveKeyInBackground(input);
        },
      );
      final file = VisiblePackageFile(
        VisiblePackageCodec(
          ArchiveCrypto(memoryPower: 12, derivations: queue),
          maxEntryBytes: 10000,
        ),
        dataDirectory: directory,
        startDecode: (request, {required read, ensureCurrent}) {
          launched++;
          return PackageDecodeJob.start(
            request,
            read: read,
            ensureCurrent: ensureCurrent,
          );
        },
      );
      final bad = await source.readAsBytes();
      bad[32] = 1;
      await source.writeAsBytes(bad, flush: true);
      await expectLater(
        file.read(source, secret, maxEntries: 4),
        throwsA(isA<VaultException>()),
      );
      expect(computed, 0);
      expect(launched, 0);
    },
  );

  test('file import uses its original KDF queue and expired queued work never starts', () async {
    final source = await package();
    final occupied = Completer<void>(),
        release = Completer<void>(),
        submitted = Completer<void>();
    final computed = <String>[];
    final queue = _Queue(
      worker: (input) async {
        computed.add(input.password);
        if (input.password == 'blocker') {
          occupied.complete();
          await release.future;
          return Uint8List(32);
        }
        return deriveKeyInBackground(input);
      },
    );
    queue.onSubmit = (p) {
      if (p == secret) submitted.complete();
    };
    final file = VisiblePackageFile(
      VisiblePackageCodec(
        ArchiveCrypto(memoryPower: 12, derivations: queue),
        maxEntryBytes: 10000,
      ),
      dataDirectory: directory,
      startDecode: (_, {required read, ensureCurrent}) =>
          throw StateError('must not start decoder'),
    );
    final blocker = queue.derive('blocker', Uint8List(16), memoryPower: 12);
    await occupied.future;
    var current = true;
    final rejected = expectLater(
      file.read(
        source,
        secret,
        maxEntries: 4,
        ensureCurrent: () {
          if (!current) throw VaultException('expired lease');
        },
      ),
      throwsA(isA<VaultException>()),
    );
    await submitted.future;
    current = false;
    release.complete();
    await blocker;
    await rejected;
    expect(computed, ['blocker']);
    final moved = await source.rename('${source.path}.closed');
    await moved.rename(source.path);
  });
}
