import 'dart:async';

import 'package:app/core/session_scope.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'idle queue can be created outside and used inside real async zone',
    (tester) async {
      final scope = SessionScope<String>((_) {});
      await tester.runAsync(() async {
        await scope.replace((_) async => 'session');
        expect(await scope.run((lease) async => lease.session), 'session');
      });
      await tester.pump();
      await tester.runAsync(() async {
        expect(await scope.run((lease) async => lease.session), 'session');
      });
      scope.clear();
    },
  );

  test(
    'serializes reads and writes and recovers queue after failure',
    () async {
      final scope = SessionScope<String>((_) {});
      await scope.replace((_) async => 'private');
      final gate = Completer<void>();
      final started = Completer<void>();
      final events = <String>[];
      final first = scope.run((lease) async {
        events.add(lease.session);
        started.complete();
        await gate.future;
        throw StateError('save failed');
      });
      final failure = expectLater(first, throwsStateError);
      final next = scope.run((lease) async {
        events.add('next');
        return lease.session;
      });
      await started.future;
      expect(events, ['private']);
      gate.complete();
      await failure;
      expect(await next, 'private');
      expect(events, ['private', 'next']);
    },
  );
  test(
    'lock invalidates in-flight results and queued actions immediately',
    () async {
      final disposed = <String>[];
      final scope = SessionScope<String>(disposed.add);
      await scope.replace((_) async => 'old');
      final started = Completer<void>();
      final gate = Completer<void>();
      final first = scope.run((_) async {
        started.complete();
        await gate.future;
        return 'secret';
      });
      var queuedRan = false;
      final queued = scope.run((_) async {
        queuedRan = true;
      });
      final checks = [
        expectLater(first, throwsA(isA<VaultException>())),
        expectLater(queued, throwsA(isA<VaultException>())),
      ];
      await started.future;
      scope.clear();
      expect(scope.current, isNull);
      expect(disposed, ['old']);
      final opening = scope.replace((_) async => 'new');
      gate.complete();
      await Future.wait(checks);
      await opening;
      expect(queuedRan, isFalse);
      expect(await scope.run((l) async => l.session), 'new');
    },
  );
  test(
    'lock cancels late login and disposes the returned resource exactly once',
    () async {
      final disposed = <String>[];
      final scope = SessionScope<String>(disposed.add);
      final gate = Completer<String>();
      final started = Completer<void>();
      final opening = scope.replace((_) {
        started.complete();
        return gate.future;
      });
      final check = expectLater(opening, throwsA(isA<VaultException>()));
      await started.future;
      scope.clear();
      gate.complete('late');
      await check;
      expect(scope.current, isNull);
      expect(disposed, ['late']);
    },
  );
  test(
    'actions submitted while locked cannot acquire a future session',
    () async {
      final scope = SessionScope<String>((_) {});
      final failed = scope.run((l) async => l.session);
      final check = expectLater(failed, throwsA(isA<VaultException>()));
      await scope.replace((_) async => 'new');
      await check;
      expect(scope.current, 'new');
    },
  );
}
