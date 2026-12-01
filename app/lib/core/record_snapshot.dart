import 'physical_record.dart';
import 'diary_entry.dart';
import 'record_codec.dart';
import 'vault_exception.dart';
import 'space_metadata.dart';
import 'record_version.dart';

/// Domain state from a verified read or an acknowledged local write. No copy
/// of encoded chunks is retained just to remember their physical positions.
class RecordDocument {
  RecordDocument(
    this.decoded,
    List<int> indices, {
    required this.author,
    required this.authorVerified,
  }) : indices = List.unmodifiable(indices);
  final DecodedRecord decoded;
  final List<int> indices;
  final String author;
  final bool authorVerified;
  DiaryEntry get entry => decoded.entry;
  int get version => decoded.version;
  RecordVersion get stamp => RecordVersion(
    id: entry.id,
    revision: decoded.revision,
    number: decoded.version,
    hash: decoded.storedHash,
  );
  RecordDocument verifyAuthor() =>
      RecordDocument(decoded, indices, author: author, authorVerified: true);
  RecordReceipt get receipt => RecordReceipt(
    author: author,
    version: version,
    hash: decoded.hash,
    label: entry.title.length > 120
        ? entry.title.substring(0, 120)
        : entry.title,
  );
}

/// Immutable domain view. Reads publish after receipt updates; local changes
/// publish after their commit. Both require a still-current session lease.
class RecordSnapshot {
  RecordSnapshot(
    Map<String, RecordDocument> documents,
    List<String> warnings,
    Map<String, RecordReceipt> receiptUpdates,
  ) : documents = Map.unmodifiable(documents),
      warnings = List.unmodifiable(warnings),
      receiptUpdates = Map.unmodifiable(receiptUpdates);
  final Map<String, RecordDocument> documents;
  final List<String> warnings;
  final Map<String, RecordReceipt> receiptUpdates;

  RecordSnapshot changed(Map<String, RecordDocument?> changes) {
    final next = {...documents};
    for (final change in changes.entries) {
      final document = change.value;
      if (document == null) {
        next.remove(change.key);
      } else {
        next[change.key] = document;
      }
    }
    return RecordSnapshot(next, warnings, const {});
  }

  List<DiaryEntry> select({String query = '', bool trash = false}) {
    final needle = query.toLowerCase();
    return documents.values
        .map((d) => d.entry)
        .where(
          (e) =>
              e.deleted == trash &&
              (needle.isEmpty ||
                  '${e.title} ${e.body} ${e.tags}'.toLowerCase().contains(
                    needle,
                  )),
        )
        .toList()
      ..sort((a, b) => b.date.compareTo(a.date));
  }
}

class RecordSnapshotVerifier {
  const RecordSnapshotVerifier(this.codec);
  final RecordCodec codec;

  Future<RecordSnapshot> verify(
    List<DeniableRecord> physical, {
    required bool Function(int) canManage,
    required Map<String, RecordReceipt> receipts,
    Future<void> Function()? checkpoint,
  }) async {
    final groups = <String, List<DeniableRecord>>{};
    final documents = <String, RecordDocument>{};
    final warnings = <String>[];
    final updates = <String, RecordReceipt>{};
    for (final block in physical) {
      try {
        final id = codec.documentId(block.content);
        groups.putIfAbsent(id, () => []).add(block);
      } on VaultException {
        if (canManage(block.index)) rethrow;
        warnings.add('一篇共享记录格式无效，已隐藏。');
      }
    }
    for (final group in groups.entries) {
      // Cancellation is outside the per-document validation catch: it must
      // never be downgraded to a warning about an invalid shared document.
      await checkpoint?.call();
      var blocks = group.value;
      final owned = blocks.where((b) => canManage(b.index)).toList();
      if (owned.isNotEmpty && owned.length != blocks.length) {
        blocks = owned;
        warnings.add('一篇共享记录与自有记录身份冲突，已隐藏共享副本。');
      }
      try {
        if (blocks.first.authorCode == null ||
            blocks.map((b) => b.authorCode).toSet().length != 1) {
          throw VaultException('记录分块的来源身份不一致');
        }
        final decoded = await codec.decode(
          blocks.map((b) => b.content).toList(),
        );
        final document = RecordDocument(
          decoded,
          blocks.map((b) => b.index).toList(),
          author: blocks.first.authorCode!,
          authorVerified: blocks.every((b) => b.authorVerified),
        );
        final prior = receipts[group.key];
        if (prior != null) {
          if (prior.author != document.author) {
            throw VaultException('来源与此前核对的身份不符');
          }
          if (!prior.accepts(document.receipt)) {
            throw VaultException('版本倒退或同一版本内容发生变化');
          }
          if (decoded.version > prior.version) {
            updates[group.key] = document.receipt;
          }
        }
        documents[group.key] = document;
      } on VaultException catch (e) {
        if (owned.isNotEmpty) rethrow;
        warnings.add('一篇共享记录未通过校验，已隐藏：$e');
      }
    }
    for (final item in receipts.entries) {
      if (!groups.containsKey(item.key)) {
        final label = item.value.label;
        warnings.add('此前核对的“$label”已不可读，可能被撤销、删除或损坏。');
      }
    }
    await checkpoint?.call();
    return RecordSnapshot(documents, warnings, updates);
  }
}
