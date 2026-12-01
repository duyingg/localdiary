import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:app/core/archive_crypto.dart';
import 'package:app/core/diary_entry.dart';
import 'package:app/core/package_decoder.dart';
import 'package:app/core/vault_exception.dart';
import 'package:app/core/visible_package_codec.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;

import 'support/visible_package_fixture.dart';

const secret = 'synthetic-package-decoder-password';
DiaryEntry entry(
  String id, {
  String body = '正文',
  List<DiaryImage> images = const [],
}) => DiaryEntry(
  id: id,
  type: '日记',
  title: id,
  body: body,
  tags: '',
  date: '2026-11-16',
  pinned: false,
  images: images,
);

void main() {
  final crypto = ArchiveCrypto(memoryPower: 12);
  final codec = VisiblePackageCodec(crypto, maxEntryBytes: 2 * 1024 * 1024);
  Future<PackageDecodeRequest> request(
    Uint8List bytes, {
    int maxEntries = 100,
    int maxEntryBytes = 2 * 1024 * 1024,
  }) async {
    final header = await codec.inspect(
      password: secret,
      fileBytes: bytes.length,
      read: (o, n) async => Uint8List.sublistView(bytes, o, o + n),
    );
    return PackageDecodeRequest(
      header: header,
      key: await crypto.derive(secret, header.salt),
      maxEntryBytes: maxEntryBytes,
      maxEntries: maxEntries,
    );
  }

  test('real worker matches direct parser for empty, Unicode multiblock and media packages', () async {
    final image = DiaryImage(
      id: 'image',
      mimeType: 'image/png',
      data: base64Encode(img.encodePng(img.Image(width: 8, height: 8))),
    );
    for (final entries in [
      <DiaryEntry>[],
      [
        entry('long', body: '中文 😀\n' * 50000),
        entry('media', images: [image]),
      ],
    ]) {
      final bytes = await visibleFixture(
        entries.map((e) => e.toJson()).toList(),
        secret,
      );
      final input = await request(bytes);
      var offset = 64, reading = false, reads = 0;
      // This callback deliberately captures an unsendable receive port.
      final local = ReceivePort();
      try {
        final job = PackageDecodeJob.start(
          input,
          read: (o, n) async {
            expect(local.sendPort, isA<SendPort>());
            expect(reading, isFalse);
            expect(o, offset);
            expect(n, inInclusiveRange(1, VisiblePackageCodec.chunkBytes + 28));
            reading = true;
            await Future<void>.delayed(Duration.zero);
            reading = false;
            offset += n;
            reads++;
            return bytes.sublist(o, o + n);
          },
          ensureCurrent: () => expect(local.sendPort, isA<SendPort>()),
        );
        final actual = await job.result;
        final direct = await codec.decode(
          password: secret,
          fileBytes: bytes.length,
          read: (o, n) async => bytes.sublist(o, o + n),
          maxEntries: 100,
        );
        expect(actual.toJson(), direct.toJson());
        expect(
          actual.entries.map((e) => e.toJson()),
          entries.map((e) => e.toJson()),
        );
        expect(offset, bytes.length);
        expect(reads, greaterThanOrEqualTo(2));
        expect(input.key, everyElement(0));
        expect(() => actual.entries.clear(), throwsUnsupportedError);
        job.cancel();
        expect(await job.result, same(actual));
      } finally {
        local.close();
      }
    }
  });

  test(
    'header is frozen from caller buffers and exposes only read-only views',
    () async {
      final bytes = await visibleFixture([], secret);
      final input = await request(bytes);
      final saved = input.header.bytes.toList();
      bytes.fillRange(0, 64, 0);
      expect(input.header.bytes, saved);
      expect(() => input.header.bytes[0] = 0, throwsUnsupportedError);
      expect(() => input.header.salt[0] = 0, throwsUnsupportedError);
      input.dispose();
    },
  );

  test(
    'cancel before worker handshake clears key and performs no source reads',
    () async {
      final input = await request(await visibleFixture([], secret));
      var reads = 0;
      final job = PackageDecodeJob.start(
        input,
        read: (_, _) async {
          reads++;
          throw StateError('cancelled request must not read');
        },
      );
      job.cancel();
      await expectLater(job.result, throwsA(isA<PackageDecodeCancelled>()));
      expect(reads, 0);
      expect(input.key, everyElement(0));
    },
  );

  test('cancellation waits for held host I/O before completing and erasing host key', () async {
    final bytes = await visibleFixture([entry('one').toJson()], secret);
    final input = await request(bytes);
    final ready = Completer<void>(), release = Completer<void>();
    var settled = false, finishedRead = false;
    final job = PackageDecodeJob.start(
      input,
      read: (o, n) async {
        ready.complete();
        await release.future;
        finishedRead = true;
        return bytes.sublist(o, o + n);
      },
    );
    final rejected = expectLater(
      job.result.whenComplete(() => settled = true),
      throwsA(isA<PackageDecodeCancelled>()),
    );
    await ready.future;
    job.cancel();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(settled, isFalse);
    expect(input.key.any((b) => b != 0), isTrue);
    release.complete();
    await rejected;
    expect(finishedRead, isTrue);
    expect(input.key, everyElement(0));
  });

  test(
    'host read exception identity and stack survive without crossing worker',
    () async {
      final input = await request(await visibleFixture([], secret));
      const failure = FileSystemException('injected original host I/O failure');
      final job = PackageDecodeJob.start(input, read: (_, _) => throw failure);
      await expectLater(job.result, throwsA(same(failure)));
      expect(input.key, everyElement(0));
    },
  );

  test(
    'short host read fails the entire job and clears the derived key',
    () async {
      final bytes = await visibleFixture([entry('one').toJson()], secret);
      final input = await request(bytes);
      final job = PackageDecodeJob.start(
        input,
        read: (o, n) async => bytes.sublist(o, o + n - 1),
      );
      await expectLater(job.result, throwsA(isA<VaultException>()));
      expect(input.key, everyElement(0));
    },
  );

  test('expired per-entry checkpoint stops parsing a buffered block before final read', () async {
    final bytes = await visibleFixture([
      entry('one').toJson(),
      entry('two').toJson(),
    ], secret);
    final input = await request(bytes);
    var checks = 0, reads = 0;
    final failure = VaultException('expired local lease');
    final job = PackageDecodeJob.start(
      input,
      ensureCurrent: () {
        // Launch, read-before, read-after, first entry, second entry.
        if (++checks == 5) throw failure;
      },
      read: (o, n) async {
        reads++;
        return bytes.sublist(o, o + n);
      },
    );
    await expectLater(job.result, throwsA(same(failure)));
    expect(reads, 1);
    expect(input.key, everyElement(0));
  });

  test(
    'invalid key fails inside worker and erases its host-owned input',
    () async {
      final valid = await request(await visibleFixture([], secret));
      valid.dispose();
      final input = PackageDecodeRequest(
        header: valid.header,
        key: Uint8List.fromList([7]),
        maxEntryBytes: 1000,
        maxEntries: 1,
      );
      await expectLater(
        PackageDecodeJob.start(
          input,
          read: (_, _) => throw StateError('unexpected read'),
        ).result,
        throwsArgumentError,
      );
      expect(input.key, [0]);
    },
  );

  testWidgets(
    'worker acknowledgement follows host request settlement across UI pumps',
    (tester) async {
      final source = [entry('one').toJson(), entry('two').toJson()];
      final bytes = (await tester.runAsync(
        () => visibleFixture(source, secret),
      ))!;
      final input = (await tester.runAsync(() => request(bytes)))!;
      Object? actual, failure;
      var done = false;
      final job = PackageDecodeJob.start(
        input,
        read: (o, n) async => bytes.sublist(o, o + n),
      );
      unawaited(
        job.result.then<void>(
          (value) {
            actual = value.toJson();
            done = true;
          },
          onError: (Object error, StackTrace trace) {
            failure = error;
            done = true;
          },
        ),
      );
      final elapsed = Stopwatch()..start();
      while (!done && elapsed.elapsed < const Duration(seconds: 5)) {
        // Isolate messages can arrive while the widget microtask queue awaits
        // its next pump; an acknowledgement must already release the host slot.
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      job.cancel();
      expect(failure, isNull);
      expect(done, isTrue);
      expect(actual, {'kind': 'visible-records-v1', 'entries': source});
      expect(input.key, everyElement(0));
    },
  );

  for (final kind in [
    'final tag',
    'later malformed entry',
    'duplicate ID',
    'deleted entry',
    'entry count',
    'entry bytes',
  ]) {
    test('$kind rejects without returning a partial decoded package', () async {
      final first = entry('one').toJson(), last = entry('two').toJson();
      if (kind == 'later malformed entry') last['date'] = 'invalid';
      if (kind == 'duplicate ID') last['id'] = first['id'];
      if (kind == 'deleted entry') last['deleted'] = true;
      final bytes = await visibleFixture([first, last], secret);
      if (kind == 'final tag') bytes[bytes.length - 1] ^= 1;
      final input = await request(
        bytes,
        maxEntries: kind == 'entry count' ? 1 : 100,
        maxEntryBytes: kind == 'entry bytes' ? 10 : 2 * 1024 * 1024,
      );
      await expectLater(
        PackageDecodeJob.start(
          input,
          read: (o, n) async => bytes.sublist(o, o + n),
        ).result,
        throwsA(isA<VaultException>()),
      );
      expect(input.key, everyElement(0));
    });
  }
}
