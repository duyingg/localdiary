import 'dart:convert';
import 'dart:typed_data';

import 'archive_layout.dart';

/// Public, immutable AEAD context. No caller-supplied plaintext field chooses
/// where a slot may be opened. Reservations and live spaces have distinct uses.
class SpaceContext {
  SpaceContext({
    required List<int> archiveId,
    required ArchiveLayout layout,
    required int slot,
    required int memoryPower,
    bool reservation = false,
  }) : archiveId = _archiveId(archiveId),
       spaceBytes = layout.spaceBytes {
    final fields = [
      memoryPower,
      slot,
      layout.spaceSlots,
      layout.recordSlots,
      layout.spaceBytes,
      layout.recordBytes,
    ];
    if (memoryPower < 12 ||
        memoryPower > 20 ||
        slot < 0 ||
        slot >= layout.spaceSlots ||
        (reservation && slot == 0) ||
        fields.any((value) => value < 0 || value > 0xffffffff)) {
      throw ArgumentError('空间认证上下文无效');
    }
    final domain = ascii.encode('sengmao-space-context-v5');
    final bytes = Uint8List(domain.length + 1 + 16 + fields.length * 4);
    bytes.setRange(0, domain.length, domain);
    bytes[domain.length] = reservation ? 1 : 0;
    bytes.setRange(domain.length + 1, domain.length + 17, this.archiveId);
    final data = ByteData.sublistView(bytes);
    for (var i = 0; i < fields.length; i++) {
      data.setUint32(domain.length + 17 + i * 4, fields[i]);
    }
    aad = bytes.asUnmodifiableView();
  }

  final Uint8List archiveId;
  final int spaceBytes;
  late final Uint8List aad;

  static Uint8List _archiveId(List<int> value) {
    if (value.length != 16 || value.any((byte) => byte < 0 || byte > 255)) {
      throw ArgumentError('档案标识无效');
    }
    return Uint8List.fromList(value).asUnmodifiableView();
  }
}
