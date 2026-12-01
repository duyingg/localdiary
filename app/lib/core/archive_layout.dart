/// Physical capacity only. No account count or allocation history is stored.
class ArchiveLayout {
  ArchiveLayout({
    required this.spaceSlots,
    required this.recordSlots,
    required this.spaceBytes,
    required this.recordBytes,
  }) {
    if (spaceSlots < 4 ||
        recordSlots < 8 ||
        spaceBytes < 4096 ||
        recordBytes < 4096 ||
        recordSlots % spaceSlots != 0) {
      throw ArgumentError('档案容量参数无效，记录必须等额分配到各空间');
    }
  }
  static const saltBytes = 16;
  final int spaceSlots;
  final int recordSlots;
  final int spaceBytes;
  final int recordBytes;
  int get tableBytes => saltBytes + spaceSlots * spaceBytes;
  int get totalBytes => tableBytes + recordSlots * recordBytes;
  int get recordsPerSpace => recordSlots ~/ spaceSlots;
  int spaceOffset(int index) {
    if (index < 0 || index >= spaceSlots) {
      throw RangeError.index(index, this, 'index', null, spaceSlots);
    }
    return saltBytes + index * spaceBytes;
  }

  int recordOffset(int index) {
    if (index < 0 || index >= recordSlots) {
      throw RangeError.index(index, this, 'index', null, recordSlots);
    }
    return tableBytes + index * recordBytes;
  }
}
