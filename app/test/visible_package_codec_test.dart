import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:app/core/archive_crypto.dart';
import 'package:app/core/diary_entry.dart';
import 'package:app/core/vault_exception.dart';
import 'package:app/core/visible_package.dart';
import 'package:app/core/visible_package_codec.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/visible_package_fixture.dart';

const secret = 'package-codec-password-123456789';
DiaryEntry packageEntry(String id, String body) => DiaryEntry(
  id: id,
  type: '日记',
  title: '资料 $id',
  body: body,
  tags: 'tag',
  date: '2026-11-13',
  pinned: false,
);

class ObservedCrypto extends ArchiveCrypto {
  ObservedCrypto() : super(memoryPower: 12);
  int derivations = 0, largestPlain = 0;
  final keys = <Uint8List>[], decrypted = <Uint8List>[];
  void Function()? afterEncrypt, afterDecrypt;
  @override
  Future<Uint8List> derive(
    String password,
    List<int> salt, {
    void Function()? ensureCurrent,
  }) async {
    derivations++;
    final key = await super.derive(
      password,
      salt,
      ensureCurrent: ensureCurrent,
    );
    keys.add(key);
    return key;
  }

  @override
  Future<Uint8List> encrypt(
    List<int> plain,
    List<int> keyBytes, {
    List<int> aad = const [],
  }) async {
    largestPlain = max(largestPlain, plain.length);
    final result = await super.encrypt(plain, keyBytes, aad: aad);
    afterEncrypt?.call();
    return result;
  }

  @override
  Future<Uint8List> decrypt(
    List<int> encoded,
    List<int> keyBytes, {
    List<int> aad = const [],
  }) async {
    final plain = await super.decrypt(encoded, keyBytes, aad: aad);
    decrypted.add(plain);
    afterDecrypt?.call();
    return plain;
  }
}

Future<Uint8List> encode(
  VisiblePackageCodec codec,
  List<DiaryEntry> entries, {
  void Function()? check,
  PackageWrite? output,
}) async {
  final bytes = BytesBuilder(copy: false);
  final count = await codec.encode(
    package: VisiblePackage(entries),
    password: secret,
    maxEntries: 100,
    ensureCurrent: check,
    write: (value) async {
      bytes.add(Uint8List.fromList(value));
      await output?.call(value);
    },
  );
  final result = bytes.takeBytes();
  expect(result.length, count);
  return result;
}

Future<VisiblePackage> decode(
  VisiblePackageCodec codec,
  Uint8List bytes, {
  String password = secret,
  int maxEntries = 100,
  void Function()? check,
  void Function(int)? reading,
}) => codec.decode(
  password: password,
  fileBytes: bytes.length,
  maxEntries: maxEntries,
  ensureCurrent: check,
  read: (offset, count) async {
    reading?.call(count);
    return Uint8List.fromList(
      bytes.sublist(offset, min(offset + count, bytes.length)),
    );
  },
);

void main() {
  late ObservedCrypto crypto;
  late VisiblePackageCodec codec;
  setUp(() {
    crypto = ObservedCrypto();
    codec = VisiblePackageCodec(crypto, maxEntryBytes: 2 * 1024 * 1024);
  });

  test('empty and Unicode records round trip with encrypted counts and bounded blocks', () async {
    for (final entries in [
      <DiaryEntry>[],
      [packageEntry('1', '汉字\n"\\🙂' * 40000), packageEntry('2', 'second')],
    ]) {
      final bytes = await encode(codec, entries);
      expect(ascii.decode(bytes.sublist(0, 8)), 'SMAVP004');
      expect(bytes.sublist(32, 64), everyElement(0));
      var largestRead = 0;
      final result = await decode(
        codec,
        bytes,
        reading: (n) => largestRead = max(largestRead, n),
      );
      expect(result.entries.length, entries.length);
      for (var i = 0; i < entries.length; i++) {
        expect(result.entries[i].sameContent(entries[i]), isTrue);
      }
      expect(
        largestRead,
        lessThanOrEqualTo(
          VisiblePackageCodec.chunkBytes + ArchiveCrypto.overhead,
        ),
      );
      expect(
        crypto.largestPlain,
        lessThanOrEqualTo(VisiblePackageCodec.chunkBytes),
      );
      expect(crypto.keys.expand((v) => v), everyElement(0));
      expect(crypto.decrypted.expand((v) => v), everyElement(0));
      expect(() => result.entries.clear(), throwsUnsupportedError);
    }
  });

  for (final extra in [0, 1, 256 * 1024]) {
    test(
      'exact block boundary plus $extra bytes preserves the final record',
      () async {
        final base = utf8
            .encode(jsonEncode(packageEntry('x', '').toJson()))
            .length;
        final entry = packageEntry(
          'x',
          'a' * (VisiblePackageCodec.chunkBytes - 8 - base + extra),
        );
        final bytes = await encode(codec, [entry]);
        expect(
          (await decode(codec, bytes)).entries.single.sameContent(entry),
          isTrue,
        );
      },
    );
  }

  test('structural bounds reject before KDF; salt and encrypted content remain authenticated', () async {
    final good = await encode(codec, [packageEntry('a', 'body')]);
    for (final index in [0, 24, 28, 32, 63]) {
      final changed = Uint8List.fromList(good)..[index] ^= 1;
      final calls = crypto.derivations;
      await expectLater(decode(codec, changed), throwsA(isA<VaultException>()));
      expect(crypto.derivations, calls);
    }
    for (final index in [8, 64, good.length - 1]) {
      final changed = Uint8List.fromList(good)..[index] ^= 1;
      await expectLater(decode(codec, changed), throwsA(isA<VaultException>()));
    }
    for (final size in [0, 123, VisiblePackageCodec.maxFileBytes + 1]) {
      final calls = crypto.derivations;
      await expectLater(
        codec.decode(
          password: secret,
          fileBytes: size,
          maxEntries: 100,
          read: (_, _) => throw StateError('must not read'),
        ),
        throwsA(isA<VaultException>()),
      );
      expect(crypto.derivations, calls);
    }
  });

  test(
    'truncation, appending, reordering, duplication and cross-file blocks fail',
    () async {
      final good = await encode(codec, [packageEntry('a', 'large' * 140000)]);
      final other = await encode(codec, [packageEntry('a', 'large' * 140000)]);
      const full = VisiblePackageCodec.chunkBytes + ArchiveCrypto.overhead;
      final swapped = Uint8List.fromList(good)
        ..setRange(64, 64 + full, good, 64 + full)
        ..setRange(64 + full, 64 + full * 2, good, 64);
      final duplicate = Uint8List.fromList(good)
        ..setRange(64 + full, 64 + 2 * full, good, 64);
      final spliced = Uint8List.fromList(good)
        ..setRange(64, 64 + full, other, 64);
      final removed = Uint8List.fromList([
        ...good.sublist(0, 64),
        ...good.sublist(64 + full),
      ]);
      for (final bad in [
        good.sublist(0, good.length - 1),
        good.sublist(0, good.length - 28),
        Uint8List.fromList([...good, 0]),
        Uint8List.fromList([...good, ...good.sublist(good.length - 28)]),
        swapped,
        duplicate,
        spliced,
        removed,
      ]) {
        await expectLater(decode(codec, bad), throwsA(isA<VaultException>()));
      }
    },
  );

  test(
    'wrong password and the retired monolithic wire format are not accepted',
    () async {
      final entries = [packageEntry('a', 'content')];
      final good = await encode(codec, entries);
      await expectLater(
        decode(codec, good, password: 'wrong-password'),
        throwsA(isA<VaultException>()),
      );
      final old = await crypto.sealPackage(
        VisiblePackage(entries).toJson(),
        secret,
        'diary-visible-v3',
      );
      final calls = crypto.derivations;
      await expectLater(decode(codec, old), throwsA(isA<VaultException>()));
      expect(crypto.derivations, calls);
    },
  );

  test('authenticated hostile framing and record semantics never return a partial package', () async {
    final valid = packageEntry('a', 'valid').toJson();
    final forged = await visibleFixture([valid], secret);
    expect((await decode(codec, forged)).entries.single.body, 'valid');
    final hostile = <Uint8List>[
      await visibleFixture([valid, valid], secret),
      await visibleFixture([
        valid,
        {...packageEntry('b', 'bad').toJson()}..remove('mood'),
      ], secret),
      await visibleFixture([
        valid,
        {...packageEntry('b', 'bad').toJson(), 'deleted': true},
      ], secret),
      await visibleFixture(
        [],
        secret,
        raw: Uint8List.fromList([0, 0, 0, 0, 1]),
      ),
      await visibleFixture(
        [],
        secret,
        raw: Uint8List.fromList([0, 0, 0, 1, 0, 0, 0, 0]),
      ),
      await visibleFixture(
        [],
        secret,
        raw: Uint8List.fromList([0, 0, 0, 1, 127, 255, 255, 255]),
      ),
      await visibleFixture(
        [],
        secret,
        raw: Uint8List.fromList([0, 0, 0, 1, 0, 0, 0, 10, 1]),
      ),
    ];
    for (final bytes in hostile) {
      await expectLater(decode(codec, bytes), throwsA(isA<VaultException>()));
    }
    await expectLater(
      decode(codec, forged, maxEntries: 0),
      throwsA(isA<VaultException>()),
    );
    await expectLater(
      decode(VisiblePackageCodec(crypto, maxEntryBytes: 8), forged),
      throwsA(isA<VaultException>()),
    );
  });

  test(
    'cancellation and output failure clear owned key and plaintext buffers',
    () async {
      var current = true;
      void check() {
        if (!current) throw InteractionCancelled();
      }

      crypto.afterEncrypt = () => current = false;
      await expectLater(
        encode(codec, [packageEntry('a', 'x' * 300000)], check: check),
        throwsA(isA<InteractionCancelled>()),
      );
      expect(crypto.keys.expand((v) => v), everyElement(0));
      crypto.afterEncrypt = null;
      current = true;
      final good = await encode(codec, [packageEntry('b', 'x' * 300000)]);
      crypto.afterDecrypt = () => current = false;
      await expectLater(
        decode(codec, good, check: check),
        throwsA(isA<InteractionCancelled>()),
      );
      expect(crypto.keys.expand((v) => v), everyElement(0));
      expect(crypto.decrypted.expand((v) => v), everyElement(0));
      crypto.afterDecrypt = null;
      await expectLater(
        encode(codec, [
          packageEntry('c', 'body'),
        ], output: (_) async => throw StateError('write failed')),
        throwsStateError,
      );
      expect(crypto.keys.expand((v) => v), everyElement(0));
    },
  );

  test(
    'export enforces entry count, single-entry size and password bounds',
    () async {
      final package = VisiblePackage([packageEntry('a', 'body')]);
      for (final password in ['short', 'a' * 1025]) {
        final calls = crypto.derivations;
        await expectLater(
          codec.encode(
            package: package,
            password: password,
            maxEntries: 1,
            write: (_) => throw StateError('unexpected output'),
          ),
          throwsA(isA<VaultException>()),
        );
        expect(crypto.derivations, calls);
      }
      await expectLater(
        codec.encode(
          package: package,
          password: secret,
          maxEntries: 0,
          write: (_) => throw StateError('unexpected output'),
        ),
        throwsA(isA<VaultException>()),
      );
      await expectLater(
        encode(VisiblePackageCodec(crypto, maxEntryBytes: 8), package.entries),
        throwsA(isA<VaultException>()),
      );
    },
  );
}
