import 'encoded_data.dart';
import 'record_codec.dart';
import 'vault_exception.dart';

/// Identifies one stored document incarnation, not just its display ID or
/// numeric version. Deleting and reusing an ID cannot recreate this stamp.
class RecordVersion {
  RecordVersion({
    required this.id,
    required this.revision,
    required this.number,
    required this.hash,
  }) {
    RecordCodec.identity(id);
    RecordCodec.identity(revision);
    dataInt(number, min: 1, max: RecordCodec.maxVersion);
    decodeFixed(hash, 32);
  }
  final String id, revision, hash;
  final int number;
  factory RecordVersion.fromJson(Object? value) {
    final json = dataMap(value);
    dataKeys(json, {'id', 'revision', 'number', 'hash'});
    return RecordVersion(
      id: dataString(json['id']),
      revision: dataString(json['revision']),
      number: dataInt(json['number'], min: 1, max: RecordCodec.maxVersion),
      hash: dataString(json['hash']),
    );
  }
  Map<String, dynamic> toJson() => {
    'id': id,
    'revision': revision,
    'number': number,
    'hash': hash,
  };
  bool matches(RecordVersion? other) =>
      other != null &&
      id == other.id &&
      revision == other.revision &&
      number == other.number &&
      hash == other.hash;
  bool matchesChunk(Map<String, dynamic> chunk) =>
      chunk['_diaryChunks'] == 1 &&
      chunk['document'] == id &&
      chunk['revision'] == revision &&
      chunk['version'] == number &&
      chunk['hash'] == hash;
}

/// Null base means insert-only. An existing edit carries the exact version
/// observed before typing; it is never recomputed from a newer snapshot.
class EditTarget {
  EditTarget.fresh(this.id) : base = null {
    RecordCodec.identity(id);
  }
  EditTarget.existing(RecordVersion version) : id = version.id, base = version;
  final String id;
  final RecordVersion? base;
  bool get persisted => base != null;
  void check(
    RecordVersion? current, {
    required bool manageable,
    required bool deleted,
  }) {
    if (base == null
        ? current != null
        : !base!.matches(current) || !manageable || deleted) {
      throw EditConflict();
    }
  }
}

class EditConflict extends VaultException {
  EditConflict() : super('记录已被修改、删除或撤销权限，当前草稿不会覆盖它。请重新登录恢复为副本。');
}

class RecordConflict extends VaultException {
  RecordConflict() : super('记录内容或权限已变化，请重新读取后再操作。');
}
