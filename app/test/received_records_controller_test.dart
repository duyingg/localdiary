import 'dart:async';
import 'dart:convert';

import 'package:app/core/received_records.dart';
import 'package:app/core/space_metadata.dart';
import 'package:app/ui/received_records_controller.dart';
import 'package:flutter_test/flutter_test.dart';

ReceivedRecords history([int version = 1]) => ReceivedRecords({
  'record': RecordReceipt(
    author: base64UrlEncode(List.filled(32, 1)),
    version: version,
    hash: base64UrlEncode(List.filled(32, version)),
    label: '共享记录',
  ),
}, const []);

void main() {
  test(
    'capture precedes confirmation and repeated clicks cannot join it',
    () async {
      final confirmation = Completer<bool>();
      final events = <String>[];
      final controller = ReceivedRecordsController(
        data: history(),
        isCurrent: () => true,
        prepareForget: (_) {
          events.add('capture');
          return () async {
            events.add('write');
          };
        },
        confirmForget: (_) {
          events.add('confirm');
          return confirmation.future;
        },
        read: ({required afterCommit}) async {
          expect(afterCommit, isTrue);
          events.add('read');
          return ReceivedRecords({}, []);
        },
      );
      addTearDown(controller.dispose);
      final first = controller.forget(controller.data.records.single);
      await controller.forget(controller.data.records.single);
      await controller.refresh();
      expect(events, ['capture', 'confirm']);
      confirmation.complete(true);
      await first;
      expect(events, ['capture', 'confirm', 'write', 'read']);
      expect(controller.busy, isFalse);
    },
  );

  for (final departure in ['cancel', 'session', 'dispose']) {
    test(
      '$departure during confirmation never executes the captured write',
      () async {
        final confirmation = Completer<bool>();
        var current = true, writes = 0, reads = 0;
        final controller = ReceivedRecordsController(
          data: history(),
          isCurrent: () => current,
          prepareForget: (_) => () async {
            writes++;
          },
          confirmForget: (_) => confirmation.future,
          read: ({required afterCommit}) async {
            reads++;
            return history();
          },
        );
        final pending = controller.forget(controller.data.records.single);
        if (departure == 'session') current = false;
        if (departure == 'dispose') controller.dispose();
        confirmation.complete(departure != 'cancel');
        await pending;
        expect(writes, 0);
        expect(reads, 0);
        if (departure != 'dispose') controller.dispose();
      },
    );
  }

  test(
    'post-commit read failure hides stale commands and retry only reads',
    () async {
      var writes = 0, reads = 0;
      final controller = ReceivedRecordsController(
        data: history(),
        isCurrent: () => true,
        prepareForget: (_) => () async {
          writes++;
        },
        confirmForget: (_) async => true,
        read: ({required afterCommit}) async {
          expect(afterCommit, isTrue);
          if (++reads == 1) throw StateError('read failed');
          return ReceivedRecords({}, []);
        },
      );
      addTearDown(controller.dispose);
      final old = controller.data.records.single;
      await controller.forget(old);
      expect(controller.message, contains('校验历史已忘记'));
      expect(controller.readFailed, isTrue);
      await controller.forget(old);
      expect(writes, 1);
      await controller.refresh();
      expect(writes, 1);
      expect(reads, 2);
      expect(controller.data.records, isEmpty);
      expect(controller.readFailed, isFalse);
      expect(controller.message, isNot(contains('失败')));
    },
  );

  test(
    'conflict refreshes current receipts and requires a fresh confirmation',
    () async {
      var captures = 0, writes = 0;
      final controller = ReceivedRecordsController(
        data: history(),
        isCurrent: () => true,
        prepareForget: (_) {
          captures++;
          return () async {
            writes++;
            throw ReceiptConflict();
          };
        },
        confirmForget: (_) async => true,
        read: ({required afterCommit}) async {
          expect(afterCommit, isFalse);
          return history(2);
        },
      );
      addTearDown(controller.dispose);
      await controller.forget(controller.data.records.single);
      expect(controller.message, contains('已经变化'));
      expect(controller.data.records.single.receipt.version, 2);
      expect(writes, 1);
      await controller.refresh();
      expect(captures, 1);
    },
  );

  test(
    'late committed completion after dispose publishes no read or notification',
    () async {
      final committed = Completer<void>();
      var reads = 0;
      final controller = ReceivedRecordsController(
        data: history(),
        isCurrent: () => true,
        prepareForget: (_) =>
            () => committed.future,
        confirmForget: (_) async => true,
        read: ({required afterCommit}) async {
          reads++;
          return history();
        },
      );
      final pending = controller.forget(controller.data.records.single);
      await Future<void>.delayed(Duration.zero);
      controller.dispose();
      committed.complete();
      await pending;
      expect(reads, 0);
    },
  );
}
