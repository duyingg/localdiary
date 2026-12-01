import 'space_metadata.dart';
import 'vault_exception.dart';

/// One receipt from one immutable metadata snapshot. Keep the receipt itself:
/// an identical-looking receipt established later is a different confirmation.
class ReceivedRecord {
  const ReceivedRecord(this.id, this.receipt);
  final String id;
  final RecordReceipt receipt;
  String get title => receipt.label.isEmpty ? '无标题共享记录' : receipt.label;
}

class ReceivedRecords {
  ReceivedRecords(
    Map<String, RecordReceipt> receipts,
    Iterable<String> warnings,
  ) : records = List.unmodifiable([
        for (final item in receipts.entries)
          ReceivedRecord(item.key, item.value),
      ]),
      warnings = List.unmodifiable(warnings);
  final List<ReceivedRecord> records;
  final List<String> warnings;
}

class ReceiptConflict extends VaultException {
  ReceiptConflict() : super('这份校验历史已经变化，请查看最新记录后重新确认');
}
