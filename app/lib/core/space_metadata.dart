import 'dart:convert';
import 'dart:math';

import 'archive_layout.dart';
import 'diary_entry.dart';
import 'encoded_data.dart';
import 'holiday_ics.dart';
import 'record_codec.dart';
import 'record_version.dart';
import 'vault_exception.dart';

class SpacePreferences {
  SpacePreferences({
    this.darkAppearance = false,
    List<int> calendars = const [],
    List<ImportedHoliday> holidays = const [],
  }) : calendars = List.unmodifiable(calendars),
       holidays = List.unmodifiable(holidays) {
    if (calendars.length > 1024 ||
        calendars.toSet().length != calendars.length ||
        calendars.any((v) => v < 0) ||
        holidays.length > 10000) {
      throw VaultException('日历设置格式无效');
    }
    for (final holiday in holidays) {
      if (holiday.title.trim().isEmpty || holiday.title.length > 1000) {
        throw VaultException('节日标题格式无效');
      }
    }
  }
  final bool darkAppearance;
  final List<int> calendars;
  final List<ImportedHoliday> holidays;
  SpacePreferences copyWith({
    bool? darkAppearance,
    List<int>? calendars,
    List<ImportedHoliday>? holidays,
  }) => SpacePreferences(
    darkAppearance: darkAppearance ?? this.darkAppearance,
    calendars: calendars ?? this.calendars,
    holidays: holidays ?? this.holidays,
  );
  factory SpacePreferences.fromJson(Object? value) {
    final json = dataMap(value);
    dataKeys(json, {'darkAppearance', 'calendars', 'holidays'});
    final holidays = dataList(
      json['holidays'],
      max: 10000,
    ).map(ImportedHoliday.fromJson).toList();
    return SpacePreferences(
      darkAppearance: dataBool(json['darkAppearance']),
      calendars: dataList(
        json['calendars'],
        max: 1024,
      ).map((v) => dataInt(v, max: 0x7fffffffffffffff)).toList(),
      holidays: holidays,
    );
  }
  Map<String, dynamic> toJson() => {
    'darkAppearance': darkAppearance,
    'calendars': calendars.toList(),
    'holidays': holidays.map((h) => h.toJson()).toList(),
  };
}

class RecordReceipt {
  RecordReceipt({
    required this.author,
    required this.version,
    required this.hash,
    required this.label,
  }) {
    decodeFixed(author, 32);
    decodeFixed(hash, 32);
    dataInt(version, min: 1);
    dataString(label, max: 120);
  }
  final String author;
  final int version;
  final String hash;
  final String label;
  factory RecordReceipt.fromJson(Object? value) {
    final json = dataMap(value);
    dataKeys(json, {'author', 'version', 'hash', 'label'});
    return RecordReceipt(
      author: dataString(json['author']),
      version: dataInt(json['version'], min: 1),
      hash: dataString(json['hash']),
      label: dataString(json['label'], max: 120),
    );
  }
  bool accepts(RecordReceipt next) =>
      author == next.author &&
      (next.version > version ||
          (next.version == version && next.hash == hash));
  Map<String, dynamic> toJson() => {
    'author': author,
    'version': version,
    'hash': hash,
    'label': label,
  };
}

class RecoveryDraft {
  RecoveryDraft({required this.entry, required this.base}) {
    if (base != null && base!.id != entry.id) throw VaultException('草稿版本身份不匹配');
    RecordCodec.validateEntry(entry);
  }
  final DiaryEntry entry;
  final RecordVersion? base;
  bool get persisted => base != null;
  EditTarget get target =>
      base == null ? EditTarget.fresh(entry.id) : EditTarget.existing(base!);
  String get id => entry.id;
  factory RecoveryDraft.fromJson(Object? value) {
    final json = dataMap(value);
    dataKeys(json, {'id', 'entry', 'base'});
    try {
      final entry = DiaryEntry.fromJson(dataMap(json['entry']));
      if (entry.id != json['id']) throw VaultException('草稿身份不匹配');
      return RecoveryDraft(
        entry: entry,
        base: json['base'] == null
            ? null
            : RecordVersion.fromJson(json['base']),
      );
    } on TypeError {
      throw VaultException('草稿记录字段无效');
    }
  }
  void validateCapacity(int spaceBytes) {
    final bytes = utf8.encode(jsonEncode(toJson()));
    try {
      if (bytes.length > min(24 * 1024, spaceBytes ~/ 2)) {
        throw VaultException('草稿超过加密暂存容量，只能在本次运行内保留');
      }
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'entry': entry.toJson(),
    'base': base?.toJson(),
  };
}

class ManagedRecord {
  ManagedRecord(List<String> codes, List<int> seed)
    : codes = List.unmodifiable(codes),
      signingSeed = SecretBytes(seed) {
    try {
      if (seed.length != 32 ||
          codes.isEmpty ||
          codes.length > 8 ||
          codes.toSet().length != codes.length) {
        throw VaultException('记录管理信息无效');
      }
      for (final code in codes) {
        decodeFixed(code, 32);
      }
    } catch (_) {
      signingSeed.dispose();
      rethrow;
    }
  }
  final List<String> codes;
  final SecretBytes signingSeed;
  factory ManagedRecord.fromJson(Object? value) {
    final json = dataMap(value);
    dataKeys(json, {'codes', 'signingSeed'});
    final seed = decodeFixed(json['signingSeed'], 32);
    try {
      return ManagedRecord(
        dataList(json['codes'], max: 8).map((v) => dataString(v)).toList(),
        seed,
      );
    } finally {
      seed.fillRange(0, seed.length, 0);
    }
  }
  ManagedRecord clone() {
    final bytes = signingSeed.copyBytes();
    try {
      return ManagedRecord(codes, bytes);
    } finally {
      bytes.fillRange(0, bytes.length, 0);
    }
  }

  Map<String, dynamic> toJson() => {
    'codes': codes.toList(),
    'signingSeed': signingSeed.encode(),
  };
  void dispose() => signingSeed.dispose();
}

/// A fully validated space state, including owned secret buffers. Candidates
/// own deep key copies so disposal/failed commit cannot corrupt the old state.
class SpaceMetadata {
  SpaceMetadata._({
    required this.layout,
    required this.slot,
    required this.name,
    required this.idleMinutes,
    required this.privateKey,
    this.recoveryKey,
    Map<String, SecretBytes> previousKeys = const {},
    required this.publicKey,
    required this.identity,
    required List<int> recordPool,
    required Map<int, ManagedRecord> managed,
    required List<String> trustedAuthors,
    required Map<String, RecordReceipt> receipts,
    required this.preferences,
    required this.draft,
  }) : previousKeys = Map.unmodifiable(previousKeys),
       recordPool = List.unmodifiable(recordPool),
       managed = Map.unmodifiable(managed),
       trustedAuthors = List.unmodifiable(trustedAuthors),
       receipts = Map.unmodifiable(receipts) {
    try {
      _validate();
    } catch (_) {
      dispose();
      rethrow;
    }
  }
  static const marker = 'sengmao-space-v5';
  final ArchiveLayout layout;
  final int slot;
  final String name;
  final int idleMinutes;
  final SecretBytes privateKey;
  final SecretBytes? recoveryKey;
  // Receive-only history. Never used for new envelopes or author signatures.
  final Map<String, SecretBytes> previousKeys;
  static const maxPreviousKeys = 16;
  final String publicKey;
  final String identity;
  final List<int> recordPool;
  final Map<int, ManagedRecord> managed;
  final List<String> trustedAuthors;
  final Map<String, RecordReceipt> receipts;
  final SpacePreferences preferences;
  final RecoveryDraft? draft;

  factory SpaceMetadata.create(
    ArchiveLayout layout,
    int slot,
    String name,
    List<int> privateKey,
    String publicKey,
  ) => SpaceMetadata._(
    layout: layout,
    slot: slot,
    name: name.trim(),
    idleMinutes: 5,
    privateKey: SecretBytes(privateKey),
    publicKey: publicKey,
    identity: publicKey,
    recordPool: List.generate(
      layout.recordsPerSpace,
      (i) => slot * layout.recordsPerSpace + i,
    ),
    managed: {},
    trustedAuthors: [],
    receipts: {},
    preferences: SpacePreferences(),
    draft: null,
  );

  void _validate() {
    dataInt(slot, max: layout.spaceSlots - 1);
    if (slot == 0 && recoveryKey != null) throw VaultException('公开空间不能配置恢复授权');
    if (name.trim() != name || name.isEmpty || name.runes.length > 24) {
      throw VaultException('空间名称应为 1～24 个字符');
    }
    dataInt(idleMinutes, min: 1, max: 120);
    decodeFixed(publicKey, 32);
    decodeFixed(identity, 32);
    if (previousKeys.length > maxPreviousKeys ||
        previousKeys.containsKey(publicKey) ||
        (slot == 0 && previousKeys.isNotEmpty)) {
      throw VaultException('历史接收密钥数量或身份无效');
    }
    for (final entry in previousKeys.entries) {
      decodeFixed(entry.key, 32);
      final bytes = entry.value.copyBytes();
      try {
        if (bytes.length != 32) throw VaultException('历史接收密钥长度无效');
      } finally {
        bytes.fillRange(0, bytes.length, 0);
      }
    }
    final key = privateKey.copyBytes();
    try {
      if (key.length != 32) throw VaultException('空间密钥长度无效');
    } finally {
      key.fillRange(0, key.length, 0);
    }
    final used = <int>{};
    final first = slot * layout.recordsPerSpace;
    for (final index in [...recordPool, ...managed.keys]) {
      if (index < first ||
          index >= first + layout.recordsPerSpace ||
          !used.add(index)) {
        throw VaultException('空间记录分配越界、重叠或重复');
      }
    }
    for (final item in managed.values) {
      if (!item.codes.contains(publicKey)) {
        throw VaultException('管理记录必须保留本空间读取权');
      }
    }
    if (trustedAuthors.length > 128 ||
        trustedAuthors.toSet().length != trustedAuthors.length ||
        receipts.length > 128) {
      throw VaultException('来源历史超过容量或重复');
    }
    for (final code in trustedAuthors) {
      decodeFixed(code, 32);
    }
    for (final item in receipts.entries) {
      dataString(item.key, min: 1);
      if (!trustedAuthors.contains(item.value.author)) {
        throw VaultException('接收记录的来源尚未核对');
      }
    }
    if (slot == 0 && (trustedAuthors.isNotEmpty || receipts.isNotEmpty)) {
      throw VaultException('免密码空间不能保存可信来源历史');
    }
    draft?.validateCapacity(layout.spaceBytes);
  }

  factory SpaceMetadata.fromJson(
    Object? value,
    ArchiveLayout layout,
    int slot,
  ) {
    final json = dataMap(value);
    dataKeys(json, {
      'marker',
      'slot',
      'name',
      'idleMinutes',
      'privateKey',
      'publicKey',
      'identity',
      'recordPool',
      'managed',
      'trustedAuthors',
      'recordReceipts',
      'preferences',
      'recoveryDraft',
      'recoveryKey',
      'previousKeys',
    });
    if (json['marker'] != marker) throw VaultException('空间格式不受支持');
    if (dataInt(json['slot'], max: layout.spaceSlots - 1) != slot) {
      throw VaultException('空间位置不匹配');
    }
    final records = <int, ManagedRecord>{};
    SecretBytes? private;
    SecretBytes? recovery;
    final history = <String, SecretBytes>{};
    try {
      final encodedKey = decodeFixed(json['privateKey'], 32);
      try {
        private = SecretBytes(encodedKey);
      } finally {
        encodedKey.fillRange(0, encodedKey.length, 0);
      }
      if (json['recoveryKey'] != null) {
        final decoded = decodeFixed(json['recoveryKey'], 32);
        try {
          recovery = SecretBytes(decoded);
        } finally {
          decoded.fillRange(0, decoded.length, 0);
        }
      }
      final rawManaged = dataMap(json['managed']);
      final rawHistory = dataMap(json['previousKeys']);
      if (rawHistory.length > maxPreviousKeys) {
        throw VaultException('历史接收密钥超过容量');
      }
      for (final entry in rawHistory.entries) {
        final bytes = decodeFixed(entry.value, 32);
        try {
          history[entry.key] = SecretBytes(bytes);
        } finally {
          bytes.fillRange(0, bytes.length, 0);
        }
      }
      if (rawManaged.length > layout.recordsPerSpace) {
        throw VaultException('管理记录超过容量');
      }
      for (final entry in rawManaged.entries) {
        final index = int.tryParse(entry.key);
        if (index == null || index.toString() != entry.key) {
          throw VaultException('记录索引格式无效');
        }
        records[index] = ManagedRecord.fromJson(entry.value);
      }
      final rawReceipts = dataMap(json['recordReceipts']);
      if (rawReceipts.length > 128) throw VaultException('接收记录超过容量');
      return SpaceMetadata._(
        layout: layout,
        slot: slot,
        name: dataString(json['name'], min: 1, max: 48),
        idleMinutes: dataInt(json['idleMinutes'], min: 1, max: 120),
        privateKey: private,
        recoveryKey: recovery,
        previousKeys: history,
        publicKey: dataString(json['publicKey']),
        identity: dataString(json['identity']),
        recordPool: dataList(
          json['recordPool'],
          max: layout.recordsPerSpace,
        ).map((v) => dataInt(v, max: layout.recordSlots - 1)).toList(),
        managed: records,
        trustedAuthors: dataList(
          json['trustedAuthors'],
          max: 128,
        ).map((v) => dataString(v)).toList(),
        receipts: rawReceipts.map(
          (id, value) => MapEntry(id, RecordReceipt.fromJson(value)),
        ),
        preferences: SpacePreferences.fromJson(json['preferences']),
        draft: json['recoveryDraft'] == null
            ? null
            : RecoveryDraft.fromJson(json['recoveryDraft']),
      );
    } catch (_) {
      private?.dispose();
      recovery?.dispose();
      for (final key in history.values) {
        key.dispose();
      }
      for (final record in records.values) {
        record.dispose();
      }
      rethrow;
    }
  }

  SpaceMetadata copyWith({
    String? name,
    int? idleMinutes,
    List<int>? recordPool,
    Map<int, ManagedRecord>? managed,
    List<String>? trustedAuthors,
    Map<String, RecordReceipt>? receipts,
    SpacePreferences? preferences,
    RecoveryDraft? draft,
    bool clearDraft = false,
    List<int>? recoveryKey,
    bool clearRecovery = false,
    List<int>? replacementPrivateKey,
    String? replacementPublicKey,
    Map<String, SecretBytes>? previousKeys,
  }) {
    final key = replacementPrivateKey == null
        ? privateKey.clone()
        : SecretBytes(replacementPrivateKey);
    SecretBytes? recovery;
    final history = <String, SecretBytes>{};
    final records = <int, ManagedRecord>{};
    try {
      recovery = clearRecovery
          ? null
          : recoveryKey == null
          ? this.recoveryKey?.clone()
          : SecretBytes(recoveryKey);
      for (final entry in (previousKeys ?? this.previousKeys).entries) {
        history[entry.key] = entry.value.clone();
      }
      for (final entry in (managed ?? this.managed).entries) {
        records[entry.key] = entry.value.clone();
      }
      return SpaceMetadata._(
        layout: layout,
        slot: slot,
        name: name ?? this.name,
        idleMinutes: idleMinutes ?? this.idleMinutes,
        privateKey: key,
        recoveryKey: recovery,
        previousKeys: history,
        publicKey: replacementPublicKey ?? publicKey,
        identity: identity,
        recordPool: recordPool ?? this.recordPool,
        managed: records,
        trustedAuthors: trustedAuthors ?? this.trustedAuthors,
        receipts: receipts ?? this.receipts,
        preferences: preferences ?? this.preferences,
        draft: clearDraft ? null : draft ?? this.draft,
      );
    } catch (_) {
      key.dispose();
      recovery?.dispose();
      for (final key in history.values) {
        key.dispose();
      }
      for (final record in records.values) {
        record.dispose();
      }
      rethrow;
    }
  }

  Map<String, dynamic> toJson() => {
    'marker': marker,
    'slot': slot,
    'name': name,
    'idleMinutes': idleMinutes,
    'privateKey': privateKey.encode(),
    'publicKey': publicKey,
    'identity': identity,
    'recordPool': recordPool.toList(),
    'managed': managed.map(
      (index, record) => MapEntry('$index', record.toJson()),
    ),
    'trustedAuthors': trustedAuthors.toList(),
    'recordReceipts': receipts.map(
      (id, receipt) => MapEntry(id, receipt.toJson()),
    ),
    'preferences': preferences.toJson(),
    'recoveryDraft': draft?.toJson(),
    'recoveryKey': recoveryKey?.encode(),
    'previousKeys': previousKeys.map(
      (code, key) => MapEntry(code, key.encode()),
    ),
  };
  void dispose() {
    privateKey.dispose();
    recoveryKey?.dispose();
    for (final key in previousKeys.values) {
      key.dispose();
    }
    for (final record in managed.values) {
      record.dispose();
    }
  }
}
