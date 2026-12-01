import 'diary_entry.dart';
import 'encoded_data.dart';
import 'vault_exception.dart';

/// Payload inside an authenticated, encrypted transfer package. Parse every
/// entry before the importer starts its transaction.
class VisiblePackage {
  VisiblePackage(List<DiaryEntry> entries)
    : entries = List.unmodifiable(entries) {
    final ids = <String>{};
    for (final entry in entries) {
      entry.validate();
      if (entry.deleted || !ids.add(entry.id)) {
        throw VaultException('资料包包含已删除记录或重复身份');
      }
    }
  }
  final List<DiaryEntry> entries;

  factory VisiblePackage.fromJson(Object? value, {required int maxEntries}) {
    final json = dataMap(value);
    dataKeys(json, {'kind', 'entries'});
    if (json['kind'] != 'visible-records-v1') throw VaultException('资料包格式不受支持');
    return VisiblePackage(
      dataList(
        json['entries'],
        max: maxEntries,
      ).map(DiaryEntry.fromJson).toList(),
    );
  }

  Map<String, dynamic> toJson() => {
    'kind': 'visible-records-v1',
    'entries': entries.map((entry) => entry.toJson()).toList(),
  };
}
