/// One authenticated physical block. Domain grouping and version/history
/// checks produce a RecordSnapshot separately from this storage-level value.
class DeniableRecord {
  const DeniableRecord(
    this.index,
    this.content, {
    this.authorCode,
    this.authorVerified = false,
  });
  final int index;
  final Map<String, dynamic> content;
  final String? authorCode;
  final bool authorVerified;
}
