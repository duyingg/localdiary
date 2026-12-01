import 'dart:async';

import 'package:app/core/diary_entry.dart';
import 'package:app/ui/trash_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/commit_fixture.dart' show commitEntry;

DiaryEntry trashEntry(String id, {String body = 'original'}) =>
    DiaryEntry.fromJson({
      ...commitEntry(body, id: id).toJson(),
      'deleted': true,
      'title': id,
    });

void main() {
  late TrashController state;
  setUp(() {
    state = TrashController();
    state.update(
      [trashEntry('a'), trashEntry('b'), trashEntry('shared')],
      {'a', 'b'},
    );
  });
  tearDown(() => state.dispose());
  test(
    'select all excludes shared records and prunes revoked or removed targets',
    () {
      state.toggleSelection();
      state.toggleAll();
      expect(state.selected, {'a', 'b'});
      state.toggle('shared');
      expect(state.allSelected, isTrue);
      expect(() => state.selected.clear(), throwsUnsupportedError);
      state.update([trashEntry('a'), trashEntry('shared')], {'a'});
      expect(state.selected, {'a'});
      state.update([trashEntry('shared')], {});
      expect(state.selected, isEmpty);
      expect(state.selecting, isFalse);
    },
  );
  test(
    'one pending request freezes selection and coalesces repeated buttons',
    () async {
      state.toggleSelection();
      state.toggleAll();
      final gate = Completer<TrashResult>();
      late TrashRequest request;
      var calls = 0;
      final first = state.execute(TrashOperation.restore, (r) {
        calls++;
        request = r;
        return gate.future;
      });
      state.toggle('a');
      state.toggleAll();
      state.toggleSelection();
      final second = state.execute(TrashOperation.purge, (_) async {
        calls++;
        return TrashResult();
      });
      expect(identical(first, second), isTrue);
      expect(calls, 1);
      expect(state.selected, {'a', 'b'});
      expect(request.operation, TrashOperation.restore);
      expect(() => request.entries.clear(), throwsUnsupportedError);
      state.update([trashEntry('a', body: 'new'), trashEntry('b')], {'a', 'b'});
      expect(request.entries.first.body, 'original');
      gate.complete(TrashResult(completed: ['a']));
      await first;
      expect(state.selected, {'b'});
      expect(state.busy, isFalse);
    },
  );
  test('partial success removes completed IDs and retry gets only remaining records', () async {
    state.toggleSelection();
    state.toggleAll();
    final first = await state.execute(
      TrashOperation.restore,
      (_) async =>
          TrashResult(completed: ['a'], error: StateError('disk failed')),
    );
    expect(first.error, isNotNull);
    expect(state.report!.message, contains('已完成 1/2'));
    expect(state.selected, {'b'});
    await state.execute(TrashOperation.restore, (r) async {
      expect(r.entries.single.id, 'b');
      return TrashResult(completed: ['b']);
    });
    expect(state.selected, isEmpty);
    expect(state.selecting, isFalse);
    expect(state.report!.message, '已恢复 1 条记录');
  });
  test('cancel and an unexpected adapter failure retain selection for explicit retry', () async {
    state.toggleSelection();
    state.toggle('a');
    await state.execute(
      TrashOperation.purge,
      (_) async => TrashResult(cancelled: true),
    );
    expect(state.selected, {'a'});
    final result = await state.execute(
      TrashOperation.purge,
      (_) async => throw StateError('failure'),
    );
    expect(result.error, isA<StateError>());
    expect(state.selected, {'a'});
    expect(state.busy, isFalse);
  });
  test('single stale or shared rows cannot start an action', () async {
    var calls = 0;
    for (final entry in [trashEntry('a', body: 'old'), trashEntry('shared')]) {
      final result = await state.execute(TrashOperation.restore, (_) async {
        calls++;
        return TrashResult();
      }, single: entry);
      expect(result.cancelled, isTrue);
    }
    expect(calls, 0);
  });
  test(
    'disposing a pending page cancels its request without late notifications',
    () async {
      final temporary = TrashController()..update([trashEntry('a')], {'a'});
      final gate = Completer<TrashResult>();
      late TrashRequest request;
      final future = temporary.execute(TrashOperation.purge, (r) {
        request = r;
        return gate.future;
      }, single: trashEntry('a'));
      temporary.dispose();
      expect(request.isCurrent, isFalse);
      gate.complete(TrashResult(completed: ['a']));
      expect((await future).completed, ['a']);
    },
  );
}
