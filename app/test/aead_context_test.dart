import 'dart:convert';
import 'dart:typed_data';

import 'package:app/core/archive_crypto.dart';
import 'package:app/core/archive_layout.dart';
import 'package:app/core/backup_codec.dart';
import 'package:app/core/diary_entry.dart';
import 'package:app/core/encoded_data.dart';
import 'package:app/core/record_crypto.dart';
import 'package:app/core/space_context.dart';
import 'package:app/core/space_metadata.dart';
import 'package:app/core/vault_exception.dart';
import 'package:app/core/visible_package.dart';
import 'package:app/core/visible_package_codec.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';

class ObservedSpaceCrypto extends ArchiveCrypto {
  ObservedSpaceCrypto() : super(memoryPower: 12);
  var writes = 0;
  bool failEncrypt = false;
  final borrowedKeys = <List<int>>[];
  final keyCopies = <Uint8List>[];
  @override
  Uint8List bytes(int count) {
    if (count == 12) return Uint8List(count); // Deliberately repeated nonce.
    if (count == 32) return Uint8List.fromList(List.filled(count, ++writes));
    return super.bytes(count);
  }

  @override
  Future<Uint8List> encrypt(
    List<int> plain,
    List<int> keyBytes, {
    List<int> aad = const [],
  }) {
    borrowedKeys.add(keyBytes);
    keyCopies.add(Uint8List.fromList(keyBytes));
    if (failEncrypt) throw StateError('injected failure');
    return super.encrypt(plain, keyBytes, aad: aad);
  }

  @override
  Future<Uint8List> decrypt(
    List<int> encoded,
    List<int> keyBytes, {
    List<int> aad = const [],
  }) {
    borrowedKeys.add(keyBytes);
    return super.decrypt(encoded, keyBytes, aad: aad);
  }
}

class SameSaltCrypto extends ArchiveCrypto {
  SameSaltCrypto() : super(memoryPower: 12);
  int authenticationFailures = 0;
  @override
  Uint8List bytes(int count) =>
      count == 16 ? Uint8List.fromList(List.filled(16, 7)) : super.bytes(count);
  @override
  Future<Uint8List> decrypt(
    List<int> encoded,
    List<int> keyBytes, {
    List<int> aad = const [],
  }) async {
    try {
      return await super.decrypt(encoded, keyBytes, aad: aad);
    } on SecretBoxAuthenticationError {
      authenticationFailures++;
      rethrow;
    }
  }
}

void main() {
  final layout = ArchiveLayout(
    spaceSlots: 4,
    recordSlots: 16,
    spaceBytes: 8192,
    recordBytes: 8192,
  );
  final archiveId = Uint8List.fromList(List.filled(16, 7));
  final master = Uint8List.fromList(List.filled(32, 9));
  SpaceContext context({
    int slot = 1,
    bool reservation = false,
    int memoryPower = 12,
    ArchiveLayout? capacity,
    List<int>? id,
  }) => SpaceContext(
    archiveId: id ?? archiveId,
    layout: capacity ?? layout,
    slot: slot,
    memoryPower: memoryPower,
    reservation: reservation,
  );
  final payload = <String, dynamic>{'text': 'synthetic private content'};

  test(
    'space context freezes its archive identity and authentication bytes',
    () {
      final id = Uint8List.fromList(archiveId);
      final captured = context(id: id);
      final expected = Uint8List.fromList(captured.aad);
      id[0] ^= 1;
      expect(captured.archiveId, archiveId);
      expect(captured.aad, expected);
      expect(() => captured.aad[0] = 0, throwsUnsupportedError);
      expect(() => captured.archiveId[0] = 0, throwsUnsupportedError);
      for (final bad in [-1, 4, 0x100000001]) {
        expect(() => context(slot: bad), throwsArgumentError);
      }
      expect(() => context(slot: 0, reservation: true), throwsArgumentError);
      expect(() => context(id: List.filled(16, 256)), throwsArgumentError);
      expect(() => context(id: List.filled(15, 7)), throwsArgumentError);
    },
  );

  final mismatches = <String, SpaceContext Function()>{
    'slot': () => context(slot: 2),
    'archive': () => context(id: List.filled(16, 8)),
    'purpose': () => context(reservation: true),
    'KDF parameters': () => context(memoryPower: 13),
    'space count': () => context(
      capacity: ArchiveLayout(
        spaceSlots: 8,
        recordSlots: 16,
        spaceBytes: 8192,
        recordBytes: 8192,
      ),
    ),
    'record count': () => context(
      capacity: ArchiveLayout(
        spaceSlots: 4,
        recordSlots: 32,
        spaceBytes: 8192,
        recordBytes: 8192,
      ),
    ),
    'record size': () => context(
      capacity: ArchiveLayout(
        spaceSlots: 4,
        recordSlots: 16,
        spaceBytes: 8192,
        recordBytes: 16384,
      ),
    ),
  };
  for (final mismatch in mismatches.entries) {
    test(
      'same master key cannot authenticate a different ${mismatch.key}',
      () async {
        final crypto = ArchiveCrypto(memoryPower: 12);
        final box = await crypto.sealSpace(payload, master, context());
        expect(box.length, layout.spaceBytes);
        expect(await crypto.openSpace(box, master, context()), payload);
        await expectLater(
          crypto.openSpace(box, master, mismatch.value()),
          throwsA(isA<SecretBoxAuthenticationError>()),
        );
        expect(master, List.filled(32, 9));
      },
    );
  }

  test('slot framing, write salt and ciphertext alterations reject', () async {
    final crypto = ArchiveCrypto(memoryPower: 12);
    final box = await crypto.sealSpace(payload, master, context());
    for (final offset in [16, 47, 48, 60, box.length - 1]) {
      final damaged = Uint8List.fromList(box)..[offset] ^= 1;
      await expectLater(
        crypto.openSpace(damaged, master, context()),
        throwsA(isA<SecretBoxAuthenticationError>()),
      );
    }
    await expectLater(
      crypto.openSpace(box.sublist(1), master, context()),
      throwsA(isA<VaultException>()),
    );
    final old = Uint8List.fromList([
      ...await crypto.tag(master),
      ...await crypto.sealFixed(
        utf8.encode(jsonEncode(payload)),
        master,
        layout.spaceBytes - ArchiveCrypto.tagBytes,
      ),
    ]);
    // Same master and length; the old unbound framing is not a fallback.
    await expectLater(
      crypto.openSpace(old, master, context()),
      throwsA(isA<SecretBoxAuthenticationError>()),
    );
  });

  test(
    'fresh write salts separate GCM keys even with an injected repeated nonce',
    () async {
      final crypto = ObservedSpaceCrypto();
      try {
        final first = await crypto.sealSpace(payload, master, context());
        final second = await crypto.sealSpace(payload, master, context());
        expect(crypto.keyCopies, hasLength(4));
        expect(crypto.keyCopies[0], isNot(crypto.keyCopies[2]));
        expect(crypto.keyCopies[1], isNot(crypto.keyCopies[3]));
        expect(first.sublist(16, 48), List.filled(32, 2));
        expect(second.sublist(16, 48), List.filled(32, 4));
        expect(first.sublist(48, 60), List.filled(12, 0));
        expect(second.sublist(48, 60), List.filled(12, 0));
        expect(await crypto.openSpace(first, master, context()), payload);
        expect(await crypto.openSpace(second, master, context()), payload);
        crypto.failEncrypt = true;
        await expectLater(
          crypto.sealSpace(payload, master, context()),
          throwsStateError,
        );
        expect(
          crypto.borrowedKeys.every((key) => key.every((byte) => byte == 0)),
          isTrue,
        );
        expect(master, List.filled(32, 9));
      } finally {
        for (final key in crypto.keyCopies) {
          key.fillRange(0, key.length, 0);
        }
      }
    },
  );

  test('empty metadata cannot hide a wrong or missing physical slot', () {
    final original = SpaceMetadata.create(
      layout,
      1,
      'private',
      List.filled(32, 1),
      encodeBytes(List.filled(32, 2)),
    );
    final empty = original.copyWith(recordPool: [], managed: {});
    try {
      for (final json in [empty.toJson(), empty.toJson()..remove('slot')]) {
        expect(
          () => SpaceMetadata.fromJson(json, layout, 2),
          throwsA(isA<VaultException>()),
        );
      }
      final valid = SpaceMetadata.fromJson(empty.toJson(), layout, 1);
      valid.dispose();
    } finally {
      empty.dispose();
      original.dispose();
    }
  });

  test('record signatures reject same-key body and envelope splices and wrong positions', () async {
    final crypto = ArchiveCrypto(memoryPower: 12);
    final records = RecordCrypto(crypto, recordBytes: 8192);
    final pair = await crypto.exchange.newKeyPair();
    final private = Uint8List.fromList(await pair.extractPrivateKeyBytes());
    final code = encodeBytes((await pair.extractPublicKey()).bytes);
    final seed = crypto.bytes(32);
    try {
      final first = await records.seal(
        {'body': 'first'},
        master,
        [code],
        2,
        seed,
        private,
      );
      final second = await records.seal(
        {'body': 'second'},
        master,
        [code],
        2,
        seed,
        private,
      );
      final mixed = Uint8List.fromList([
        ...first.sublist(0, RecordCrypto.envelopeArea),
        ...second.sublist(RecordCrypto.envelopeArea),
      ]);
      final reordered = Uint8List.fromList(first)
        ..setRange(0, 92, first, 92)
        ..setRange(92, 184, first, 0);
      // These bodies authenticate under the same actual key. Rejection must
      // come from the signed envelope/position binding, not a different key.
      final plain = await crypto.openFixed(
        mixed.sublist(RecordCrypto.envelopeArea),
        master,
      );
      plain.fillRange(0, plain.length, 0);
      expect((await records.open(first, pair, 2))!.content['body'], 'first');
      for (final bad in [mixed, reordered]) {
        expect(await records.open(bad, pair, 2), isNull);
      }
      expect(await records.open(first, pair, 3), isNull);
      for (final badIndex in [-1, 0x100000002]) {
        await expectLater(
          records.open(first, pair, badIndex),
          throwsA(isA<VaultException>()),
        );
        await expectLater(
          records.seal({}, master, [code], badIndex, seed, private),
          throwsA(isA<VaultException>()),
        );
      }
    } finally {
      pair.destroy();
      private.fillRange(0, private.length, 0);
      seed.fillRange(0, seed.length, 0);
    }
  });

  test(
    'package purpose is authenticated even with the same password and salt',
    () async {
      final crypto = ArchiveCrypto(memoryPower: 12);
      final box = await crypto.sealPackage(
        payload,
        'synthetic-package-password',
        'diary-recovery-v5',
      );
      expect(
        await crypto.openPackage(
          box,
          'synthetic-package-password',
          'diary-recovery-v5',
        ),
        payload,
      );
      await expectLater(
        crypto.openPackage(
          box,
          'synthetic-package-password',
          'sengmao-visible-package-v4',
        ),
        throwsA(isA<VaultException>()),
      );
    },
  );

  test('backup and visible package chunks cannot cross protocols with identical KDF inputs', () async {
    final crypto = SameSaltCrypto();
    final largeLayout = ArchiveLayout(
      spaceSlots: 4,
      recordSlots: 64,
      spaceBytes: 8192,
      recordBytes: 8192,
    );
    final backup = BackupCodec(largeLayout, crypto);
    final visible = VisiblePackageCodec(crypto, maxEntryBytes: 512 * 1024);
    const password = 'same-salt-test-password';
    final backupOut = BytesBuilder(copy: true),
        visibleOut = BytesBuilder(copy: true);
    await backup.encode(
      password: password,
      read: (_, count) async => Uint8List(count),
      write: (bytes) async => backupOut.add(bytes),
    );
    await visible.encode(
      package: VisiblePackage([
        DiaryEntry(
          id: 'context-record',
          type: '日记',
          title: 'test',
          body: 'x' * 300000,
          tags: '',
          date: '2026-11-16',
          pinned: false,
        ),
      ]),
      password: password,
      write: (bytes) async => visibleOut.add(bytes),
      maxEntries: 4,
    );
    final backupBytes = backupOut.takeBytes(),
        visibleBytes = visibleOut.takeBytes();
    expect(backupBytes.sublist(8, 24), visibleBytes.sublist(8, 24));
    const chunk = 256 * 1024 + ArchiveCrypto.overhead;
    final mixedBackup = Uint8List.fromList(backupBytes)
      ..setRange(64, 64 + chunk, visibleBytes, 64);
    final mixedVisible = Uint8List.fromList(visibleBytes)
      ..setRange(64, 64 + chunk, backupBytes, 64);
    var writes = 0;
    await expectLater(
      backup.decode(
        password: password,
        fileBytes: mixedBackup.length,
        read: (offset, count) async =>
            Uint8List.sublistView(mixedBackup, offset, offset + count),
        write: (_) async {
          writes++;
        },
      ),
      throwsA(isA<VaultException>()),
    );
    await expectLater(
      visible.decode(
        password: password,
        fileBytes: mixedVisible.length,
        maxEntries: 4,
        read: (offset, count) async =>
            Uint8List.sublistView(mixedVisible, offset, offset + count),
      ),
      throwsA(isA<VaultException>()),
    );
    expect(writes, 0);
    expect(
      crypto.authenticationFailures,
      2,
    ); // AEAD fails before schema parsing.
  });
}
