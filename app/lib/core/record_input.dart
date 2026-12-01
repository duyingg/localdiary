import 'dart:collection';

import 'vault_exception.dart';

/// Freeze JSON data without serializing large immutable strings twice on the
/// calling isolate. Only JSON values are accepted, never arbitrary toJson code.
List<Map<String, dynamic>> snapshotRecordInput(
  List<Map<String, dynamic>> records, {
  required int maxRecords,
  required int recordBytes,
}) {
  if (records.length > maxRecords) {
    throw VaultException('当前空间容量不足，原记录已保留');
  }
  // Count a lower bound for each record's JSON bytes without scanning strings.
  // Actual UTF-8/escaping and encrypted capacity are still checked by the codec.
  var remaining = recordBytes;
  void charge(int count) {
    remaining -= count;
    if (remaining < 0) throw VaultException('记录结构或内容超过单块容量');
  }

  final active = HashSet<Object>.identity();
  Object? copy(Object? value, int depth) {
    charge(1);
    if (depth > 64) throw VaultException('记录结构超过限制');
    if (value is String) {
      charge(value.length);
      return value;
    }
    if (value == null || value is bool || value is int) {
      return value;
    }
    if (value is double && value.isFinite) return value;
    if (value is! Map && value is! List) {
      throw VaultException('记录必须只包含有效 JSON 字段');
    }
    if (!active.add(value)) throw VaultException('记录包含循环引用');
    try {
      if (value is List) {
        return List<Object?>.unmodifiable([
          for (final item in value) copy(item, depth + 1),
        ]);
      }
      final result = <String, dynamic>{};
      for (final item in (value as Map).entries) {
        if (item.key is! String) throw VaultException('记录对象的键必须是文本');
        charge((item.key as String).length + 1);
        result[item.key as String] = copy(item.value, depth + 1);
      }
      return Map<String, dynamic>.unmodifiable(result);
    } finally {
      active.remove(value);
    }
  }

  final result = <Map<String, dynamic>>[];
  for (final record in records) {
    remaining = recordBytes;
    result.add(copy(record, 0) as Map<String, dynamic>);
  }
  return List.unmodifiable(result);
}
