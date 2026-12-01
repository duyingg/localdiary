import 'dart:convert';

import 'package:app/core/record_input.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

class _UnexpectedObject {
  bool called = false;
  Object toJson() {
    called = true;
    return 'must not run';
  }
}

List<Map<String, dynamic>> freeze(List<Map<String, dynamic>> input) =>
    snapshotRecordInput(input, maxRecords: 4, recordBytes: 4096);

void main() {
  test(
    'snapshot equals the old JSON roundtrip while freezing nested aliases',
    () {
      final text = 'long immutable text ' * 100;
      final shared = {
        'values': <Object?>[1, 1.5, true, null, '中文 😀'],
      };
      final input = <Map<String, dynamic>>[
        {'text': text, 'first': shared, 'second': shared},
      ];
      final expected = jsonDecode(jsonEncode(input));
      final snapshot = freeze(input);
      expect(snapshot, expected);
      expect(snapshot.single['text'], same(text));
      (shared['values'] as List).add('late mutation');
      input.single.clear();
      input.clear();
      expect(snapshot, expected);
      expect(() => snapshot.clear(), throwsUnsupportedError);
      expect(() => snapshot.single['text'] = 'late', throwsUnsupportedError);
      expect(
        () => ((snapshot.single['first'] as Map)['values'] as List).clear(),
        throwsUnsupportedError,
      );
    },
  );

  test('cycles, non-finite numbers and non-JSON objects are rejected without invoking code', () {
    final object = _UnexpectedObject();
    final cycle = <Object?>[];
    cycle.add(cycle);
    for (final value in [
      double.nan,
      double.infinity,
      object,
      {1: 'bad key'},
      {'set'},
      cycle,
    ]) {
      expect(
        () => freeze([
          {'value': value},
        ]),
        throwsA(isA<VaultException>()),
      );
    }
    expect(object.called, isFalse);
  });

  test('excessive nesting and node counts are bounded before encoding', () {
    Object value = 'leaf';
    for (var i = 0; i < 300; i++) {
      value = [value];
    }
    expect(
      () => freeze([
        {'value': value},
      ]),
      throwsA(isA<VaultException>()),
    );
    expect(
      () => freeze([
        {'value': List.filled(5000, null)},
      ]),
      throwsA(isA<VaultException>()),
    );
  });

  test(
    'over-capacity input is rejected without consuming or changing records',
    () {
      final input = List.generate(5, (i) => <String, dynamic>{'index': i});
      expect(() => freeze(input), throwsA(isA<VaultException>()));
      expect(input.map((v) => v['index']), [0, 1, 2, 3, 4]);
      expect(freeze([]), isEmpty);
    },
  );

  test('oversized strings, combined values and object keys are rejected before serialization', () {
    for (final value in [
      <String, dynamic>{'text': 'x' * 4097},
      <String, dynamic>{'a': 'x' * 1500, 'b': 'y' * 1500, 'c': 'z' * 1500},
      <String, dynamic>{'x' * 4097: null},
    ]) {
      expect(() => freeze([value]), throwsA(isA<VaultException>()));
    }
    final full = 'x' * 4000;
    expect(
      freeze([
        {'text': full},
        {'text': full},
      ]),
      hasLength(2),
    );
  });
}
