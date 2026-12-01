import 'dart:io';

import 'package:app/core/transfer_area.dart';

import 'dart:typed_data';

import 'package:app/core/transfer_file.dart';
import 'package:app/core/vault_exception.dart';
import 'package:app/ui/file_inputs.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/transfer_fixture.dart';

void main() {
  late Directory dir;
  setUp(
    () async =>
        dir = await Directory.systemTemp.createTemp('bounded_transfer_'),
  );
  tearDown(() async => dir.delete(recursive: true));

  test(
    'unknown-size selection streams exact content without readAsBytes',
    () async {
      final selected = StreamSelection(() async* {
        yield Uint8List(200000)..fillRange(0, 200000, 7);
        yield Uint8List.fromList([1, 2, 3]);
      });
      await withTransferFile(dir, (file) async {
        await copyPrivateFile(selected, file, maxBytes: 200003);
        expect(await file.length(), 200003);
        final bytes = await file.readAsBytes();
        expect(bytes.take(200000).every((n) => n == 7), isTrue);
        expect(bytes.sublist(200000), [1, 2, 3]);
      });
      expect(
        await Directory('${dir.path}/.runtime-temp')
            .list()
            .map((e) => e.uri.pathSegments.last)
            .toList(),
        [TransferArea.coordinatorLock],
      );
    },
  );

  test(
    'declared size rejects before stream/open; growing stream is bounded',
    () async {
      var read = false;
      final oversized = StreamSelection(() async* {
        read = true;
      }, size: 101);
      final output = File('${dir.path}/output');
      await expectLater(
        copyPrivateFile(oversized, output, maxBytes: 100),
        throwsA(isA<VaultException>()),
      );
      expect(read, isFalse);
      expect(await output.exists(), isFalse);
      final growing = StreamSelection(() async* {
        yield Uint8List(70);
        yield Uint8List(40);
      });
      await expectLater(
        copyPrivateFile(growing, output, maxBytes: 100),
        throwsA(isA<VaultException>()),
      );
      expect(await output.length(), 70);
    },
  );

  test(
    'selection cancellation stops writes and scope cleans partial files',
    () async {
      var current = true;
      final selected = StreamSelection(() async* {
        yield Uint8List(50);
        current = false;
        yield Uint8List(50);
      });
      await expectLater(
        withTransferFile(
          dir,
          (file) => copyPrivateFile(
            selected,
            file,
            maxBytes: 100,
            ensureCurrent: () {
              if (!current) throw StateError('cancelled');
            },
          ),
        ),
        throwsStateError,
      );
      expect(
        await Directory('${dir.path}/.runtime-temp')
            .list()
            .map((e) => e.uri.pathSegments.last)
            .toList(),
        [TransferArea.coordinatorLock],
      );
    },
  );
}
