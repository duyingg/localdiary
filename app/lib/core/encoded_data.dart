import 'dart:convert';
import 'dart:typed_data';

import 'vault_exception.dart';

String encodeBytes(List<int> bytes) => base64UrlEncode(bytes);

Uint8List decodeFixed(Object? value, int length) {
  if (value is! String || value.length != ((length + 2) ~/ 3) * 4) {
    throw VaultException('二进制字段格式无效');
  }
  try {
    final bytes = base64Url.decode(value);
    if (bytes.length != length || encodeBytes(bytes) != value) {
      throw const FormatException();
    }
    return bytes;
  } on FormatException {
    throw VaultException('二进制字段格式无效');
  }
}

Map<String, dynamic> dataMap(Object? value) {
  if (value is! Map<String, dynamic>) throw VaultException('对象字段格式无效');
  return value;
}

void dataKeys(Map<String, dynamic> value, Set<String> keys) {
  if (value.length != keys.length || !keys.containsAll(value.keys)) {
    throw VaultException('对象字段缺失或格式不受支持');
  }
}

String dataString(Object? value, {int min = 0, int max = 256}) {
  if (value is! String || value.length < min || value.length > max) {
    throw VaultException('文本字段格式无效');
  }
  return value;
}

int dataInt(Object? value, {int min = 0, int max = 0x7fffffff}) {
  if (value is! int || value < min || value > max) {
    throw VaultException('数值字段格式无效');
  }
  return value;
}

bool dataBool(Object? value) {
  if (value is! bool) throw VaultException('布尔字段格式无效');
  return value;
}

List<dynamic> dataList(Object? value, {required int max}) {
  if (value is! List || value.length > max) throw VaultException('列表字段格式无效');
  return value;
}

// Accept the ISO dates emitted by the app, without DateTime.parse's overflow
// normalization (for example, February 31 silently becoming a March date).
String dataDate(Object? value) {
  final text = dataString(value, min: 10, max: 32);
  final match = RegExp(
    r'^(\d{4})-(\d{2})-(\d{2})(?:T(\d{2}):(\d{2}):(\d{2})(?:\.\d{1,6})?(Z|[+-]\d{2}:\d{2})?)?$',
  ).firstMatch(text);
  if (match == null) throw VaultException('日期格式无效');
  final year = int.parse(match[1]!);
  final month = int.parse(match[2]!);
  final day = int.parse(match[3]!);
  if (year < 1 ||
      month < 1 ||
      month > 12 ||
      day < 1 ||
      day > DateTime.utc(year, month + 1, 0).day ||
      int.parse(match[4] ?? '0') > 23 ||
      int.parse(match[5] ?? '0') > 59 ||
      int.parse(match[6] ?? '0') > 59) {
    throw VaultException('日期字段无效');
  }
  final zone = match[7];
  if (zone != null &&
      zone != 'Z' &&
      (int.parse(zone.substring(1, 3)) > 23 ||
          int.parse(zone.substring(4)) > 59)) {
    throw VaultException('日期时区无效');
  }
  return text;
}

bool sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var difference = 0;
  for (var i = 0; i < a.length; i++) {
    difference |= a[i] ^ b[i];
  }
  return difference == 0;
}

/// Owns a writable copy. Exports are copies with their own cleanup obligation.
/// This does not promise erasure of VM, JSON string, or operating-system copies.
class SecretBytes {
  SecretBytes(List<int> bytes) : _bytes = Uint8List.fromList(bytes);
  final Uint8List _bytes;
  bool _closed = false;
  Uint8List copyBytes() {
    if (_closed) throw VaultException('密钥已经释放');
    return Uint8List.fromList(_bytes);
  }

  SecretBytes clone() {
    if (_closed) throw VaultException('密钥已经释放');
    return SecretBytes(_bytes);
  }

  String encode() {
    if (_closed) throw VaultException('密钥已经释放');
    return encodeBytes(_bytes);
  }

  void dispose() {
    _bytes.fillRange(0, _bytes.length, 0);
    _closed = true;
  }
}
