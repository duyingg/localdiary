import 'dart:typed_data';

import 'package:app/core/archive_crypto.dart';
import 'package:app/core/archive_layout.dart';
import 'package:app/core/backup_codec.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

class ObservedCrypto extends ArchiveCrypto {
  ObservedCrypto() : super(memoryPower: 12);
  final keys = <Uint8List>[];
  final plains = <Uint8List>[];
  void Function()? afterDerive;
  @override
  Future<Uint8List> derive(
    String password,
    List<int> salt, {
    void Function()? ensureCurrent,
  }) async {
    final key = await super.derive(
      password,
      salt,
      ensureCurrent: ensureCurrent,
    );
    keys.add(key);
    afterDerive?.call();
    return key;
  }

  @override
  Future<Uint8List> decrypt(
    List<int> encoded,
    List<int> keyBytes, {
    List<int> aad = const [],
  }) async {
    final plain = await super.decrypt(encoded, keyBytes, aad: aad);
    plains.add(plain);
    return plain;
  }
}

void main() {
  const password = 'backup-codec-password-123456789';
  final layout = ArchiveLayout(
    spaceSlots: 4,
    recordSlots: 32,
    spaceBytes: 16384,
    recordBytes: 16384,
  );
  final raw = Uint8List.fromList(
    List.generate(layout.totalBytes, (i) => (i * 31 + i ~/ 256) % 256),
  );
  late Uint8List backup;
  Future<Uint8List> encode(
    BackupCodec codec, {
    void Function()? ensureCurrent,
  }) async {
    final out = BytesBuilder();
    await codec.encode(
      password: password,
      read: (offset, count) async => raw.sublist(offset, offset + count),
      write: (bytes) async => out.add(bytes),
      ensureCurrent: ensureCurrent,
    );
    return out.takeBytes();
  }

  Future<Uint8List> decode(
    BackupCodec codec,
    Uint8List encoded, {
    String secret = password,
    void Function()? ensureCurrent,
    Future<void> Function(Uint8List)? write,
  }) async {
    final out = BytesBuilder();
    await codec.decode(
      password: secret,
      fileBytes: encoded.length,
      read: (offset, count) async => encoded.sublist(offset, offset + count),
      write: write ?? (bytes) async => out.add(bytes),
      ensureCurrent: ensureCurrent,
    );
    return out.takeBytes();
  }

  setUpAll(
    () async => backup = await encode(
      BackupCodec(layout, ArchiveCrypto(memoryPower: 12)),
    ),
  );

  test('three authenticated chunks round trip with bounded reads and cleared owned buffers', () async {
    final crypto = ObservedCrypto();
    final codec = BackupCodec(layout, crypto);
    final reads = <int>[];
    final plainBuffers = <Uint8List>[];
    final out = BytesBuilder();
    await codec.encode(
      password: password,
      read: (offset, count) async {
        reads.add(count);
        final part = raw.sublist(offset, offset + count);
        plainBuffers.add(part);
        return part;
      },
      write: (bytes) async => out.add(bytes),
    );
    expect(reads.length, 3);
    expect(reads.every((n) => n <= BackupCodec.chunkBytes), isTrue);
    expect(plainBuffers.every((p) => p.every((n) => n == 0)), isTrue);
    final encoded = out.takeBytes();
    expect(encoded.length, codec.encodedBytes);
    expect(await decode(codec, encoded), raw);
    expect(crypto.keys.length, 2);
    expect(crypto.keys.every((k) => k.every((n) => n == 0)), isTrue);
    expect(crypto.plains.every((p) => p.every((n) => n == 0)), isTrue);
  });

  test(
    'length, magic, parameters and reserved bytes reject before KDF',
    () async {
      final crypto = ObservedCrypto();
      final codec = BackupCodec(layout, crypto);
      final invalid = <Uint8List>[
        backup.sublist(0, backup.length - 1),
        Uint8List.fromList([...backup, 0]),
        Uint8List(layout.totalBytes + 44),
      ];
      for (final offset in [0, 24, 32, 36, 40, 44, 48, 52, 56, 63]) {
        final damaged = Uint8List.fromList(backup)..[offset] ^= 1;
        invalid.add(damaged);
      }
      for (final encoded in invalid) {
        await expectLater(
          decode(codec, encoded),
          throwsA(isA<VaultException>()),
        );
      }
      expect(crypto.keys, isEmpty);
    },
  );

  test('wrong password and header salt changes fail authentication', () async {
    final codec = BackupCodec(layout, ArchiveCrypto(memoryPower: 12));
    await expectLater(
      decode(codec, backup, secret: 'wrong-password'),
      throwsA(isA<VaultException>()),
    );
    final changed = Uint8List.fromList(backup)..[8] ^= 1;
    await expectLater(decode(codec, changed), throwsA(isA<VaultException>()));
  });

  test(
    'reordered, duplicated, mixed, and last damaged chunks are rejected',
    () async {
      final codec = BackupCodec(layout, ArchiveCrypto(memoryPower: 12));
      const start = BackupCodec.headerBytes;
      const block = BackupCodec.chunkBytes + ArchiveCrypto.overhead;
      final reordered = Uint8List.fromList(backup)
        ..setRange(start, start + block, backup, start + block)
        ..setRange(start + block, start + 2 * block, backup, start);
      final duplicated = Uint8List.fromList(backup)
        ..setRange(start + block, start + 2 * block, backup, start);
      final another = await encode(codec);
      final mixed = Uint8List.fromList(backup)
        ..setRange(start + block, start + 2 * block, another, start + block);
      final damaged = Uint8List.fromList(backup)..[backup.length - 1] ^= 1;
      for (final encoded in [reordered, duplicated, mixed, damaged]) {
        await expectLater(
          decode(codec, encoded),
          throwsA(isA<VaultException>()),
        );
      }
    },
  );

  test('cancellation after KDF clears key and writes nothing', () async {
    final crypto = ObservedCrypto();
    var current = true;
    crypto.afterDerive = () => current = false;
    var writes = 0;
    await expectLater(
      decode(
        BackupCodec(layout, crypto),
        backup,
        ensureCurrent: () {
          if (!current) throw StateError('cancelled');
        },
        write: (_) async => writes++,
      ),
      throwsStateError,
    );
    expect(writes, 0);
    expect(crypto.keys.single.every((n) => n == 0), isTrue);
  });

  test(
    'failed output clears decrypted chunk and key, stops further chunks',
    () async {
      final crypto = ObservedCrypto();
      await expectLater(
        decode(
          BackupCodec(layout, crypto),
          backup,
          write: (_) async => throw StateError('disk full'),
        ),
        throwsStateError,
      );
      expect(crypto.plains.length, 1);
      expect(crypto.plains.single.every((n) => n == 0), isTrue);
      expect(crypto.keys.single.every((n) => n == 0), isTrue);
    },
  );

  test('password bounds are checked before deriving', () async {
    final crypto = ObservedCrypto();
    final codec = BackupCodec(layout, crypto);
    await expectLater(
      codec.encode(
        password: 'short',
        read: (_, _) async => Uint8List(0),
        write: (_) async {},
      ),
      throwsA(isA<VaultException>()),
    );
    await expectLater(
      decode(codec, backup, secret: 'a' * 1025),
      throwsA(isA<VaultException>()),
    );
    expect(crypto.keys, isEmpty);
  });
}
