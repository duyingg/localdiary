import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:app/core/archive_file.dart';
import 'package:app/core/archive_layout.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fault_archive_io.dart';

void main() {
  late Directory dir;
  late File file;
  late Uint8List original;
  late ArchiveFile archive;
  late FaultIO io;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('archive_transaction_');
    file = File('${dir.path}/test.spaces');
    original = Uint8List.fromList(
      List.generate(1024 * 1024 + 19, (i) => i % 251),
    );
    await file.writeAsBytes(original, flush: true);
    io = FaultIO();
    archive = ArchiveFile(file, length: original.length, io: io);
  });
  tearDown(() async => dir.delete(recursive: true));
  Future<void> replaceOne({void Function()? ensureCurrent}) =>
      archive.access((tx) async {
        tx.patch(300000, [11, 12, 13]);
        await tx.commit(ensureCurrent: ensureCurrent);
      });
  Future<void> expectNoStaging() async {
    expect(
      (await dir.list().toList()).where((f) => f.path.endsWith('.tmp')),
      isEmpty,
    );
  }

  test(
    'native copy preserves every other byte and Dart writes only the patch',
    () async {
      await replaceOne();
      final expected = Uint8List.fromList(original)
        ..setRange(300000, 300003, [11, 12, 13]);
      expect(await file.readAsBytes(), expected);
      expect(io.largestWrite, 3);
      expect(io.writes, 1);
      expect(io.copies, 1);
      await expectNoStaging();
    },
  );
  for (final failure in ['copy', 'write', 'flush', 'replace']) {
    test(
      '$failure failure keeps original and releases queue for retry',
      () async {
        io.fail = failure;
        await expectLater(replaceOne(), throwsA(isA<FileSystemException>()));
        expect(await file.readAsBytes(), original);
        await expectNoStaging();
        io.fail = null;
        await replaceOne();
        expect((await file.readAsBytes())[300000], 11);
      },
    );
  }
  test('cancellation after flush prevents rename', () async {
    var active = true;
    io.onFlush = () async {
      active = false;
    };
    await expectLater(
      replaceOne(
        ensureCurrent: () {
          if (!active) throw VaultException('cancelled');
        },
      ),
      throwsA(isA<VaultException>()),
    );
    expect(await file.readAsBytes(), original);
    await expectNoStaging();
  });
  test(
    'another instance waits for commit and reads one complete new snapshot',
    () async {
      final flushed = Completer<void>();
      final release = Completer<void>();
      io.onFlush = () async {
        flushed.complete();
        await release.future;
      };
      final saving = replaceOne();
      await flushed.future;
      final other = ArchiveFile(
        File('${dir.path}/./test.spaces'),
        length: original.length,
      );
      var entered = false;
      final reading = other.access((tx) async {
        entered = true;
        return tx.read(300000, 3);
      });
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(entered, isFalse);
      release.complete();
      await saving;
      expect(await reading, [11, 12, 13]);
    },
  );
  test(
    'out of range and overlapping patches fail before touching source',
    () async {
      await archive.access((tx) async {
        expect(() => tx.patch(-1, [1]), throwsRangeError);
        expect(() => tx.patch(original.length, [1]), throwsRangeError);
        tx.patch(10, [1, 2]);
        expect(() => tx.patch(11, [3]), throwsArgumentError);
      });
      expect(await file.readAsBytes(), original);
    },
  );
  test(
    'expired transaction cannot read or mutate after lock is released',
    () async {
      late ArchiveTransaction escaped;
      await archive.access((tx) async {
        escaped = tx;
      });
      await expectLater(escaped.read(0, 1), throwsStateError);
      expect(() => escaped.patch(0, [1]), throwsStateError);
    },
  );
  test('invalid length and incomplete replacement preserve original', () async {
    await expectLater(
      ArchiveFile(
        file,
        length: original.length + 1,
      ).access((tx) => tx.read(0, 1)),
      throwsA(isA<VaultException>()),
    );
    await expectLater(
      archive.access(
        (tx) => tx.replaceWith((output) async {
          await output.writeFrom([1]);
        }),
      ),
      throwsA(isA<VaultException>()),
    );
    expect(await file.readAsBytes(), original);
    await expectNoStaging();
  });
  test(
    'create-only refuses overwrite even when producer creates destination',
    () async {
      final newFile = File('${dir.path}/new.spaces');
      await expectLater(
        ArchiveFile(newFile, length: 4).access(
          (tx) => tx.replaceWith((output) async {
            await output.writeFrom([1, 2, 3, 4]);
            await newFile.writeAsBytes([9, 8, 7, 6]);
          }, createOnly: true),
        ),
        throwsA(isA<VaultException>()),
      );
      expect(await newFile.readAsBytes(), [9, 8, 7, 6]);
      await expectNoStaging();
    },
  );
  test('layout validates equal allocation and all slot boundaries', () {
    final layout = ArchiveLayout(
      spaceSlots: 4,
      recordSlots: 8,
      spaceBytes: 4096,
      recordBytes: 8192,
    );
    expect(layout.recordsPerSpace, 2);
    expect(layout.recordOffset(7) + layout.recordBytes, layout.totalBytes);
    expect(() => layout.spaceOffset(4), throwsRangeError);
    expect(() => layout.recordOffset(-1), throwsRangeError);
    expect(
      () => ArchiveLayout(
        spaceSlots: 4,
        recordSlots: 9,
        spaceBytes: 4096,
        recordBytes: 8192,
      ),
      throwsArgumentError,
    );
  });
}
