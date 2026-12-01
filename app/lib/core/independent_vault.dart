import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'deniable_store.dart';
import 'diary_entry.dart';
import 'holiday_ics.dart';
import 'record_encoding.dart';
import 'record_snapshot.dart';
import 'record_version.dart';
import 'received_records.dart';
import 'memo_task.dart';
import 'recovery_cards.dart';
import 'recovery_card.dart';
import 'recovery_policy.dart';
import 'session_scope.dart';
import 'space_metadata.dart';
import 'vault_exception.dart';
import 'visible_package.dart';

/// Serializes application operations around one explicitly owned session.
/// Storage, document decoding, trust verification and recovery are collaborators.
class IndependentVault {
  IndependentVault(
    this.store, {
    required RecoveryPolicy? recoveryPolicy,
    RecoveryPolicyStore? policyStore,
    this.encodeRecords = encodeRecordBatch,
    // Keep the existing public named argument while the stored choice is private.
    // ignore: prefer_initializing_formals
  }) : _recoveryPolicy = recoveryPolicy,
       _policies =
           policyStore ??
           RecoveryPolicyStore(
             File('${store.file.parent.path}/recovery-policy.json'),
           );

  final DeniableStore store;
  RecoveryPolicy? _recoveryPolicy;
  final RecoveryPolicyStore _policies;
  RecoveryPolicy get recoveryPolicy =>
      _recoveryPolicy ?? RecoveryPolicy.unavailable;
  bool get recoveryPolicyConfigured => _recoveryPolicy != null;
  bool _creationPending = false;
  bool get creationSetupPending => isFree && _creationPending;
  final RecordBatchEncoder encodeRecords;
  RecoveryCards get _recovery => RecoveryCards(store, recoveryPolicy);
  final _scope = SessionScope<SpaceSession>((session) => session.dispose());
  final _random = Random.secure();
  SpacePreferences _preferences = SpacePreferences();
  RecordSnapshot? _snapshot;
  bool _exists = false;

  SpaceSession? get session => _scope.current;
  File get file => store.file;
  bool get exists => _exists;
  bool get unlocked => session != null;
  bool get isFree => session?.slot == 0;
  String get spaceName => session?.name ?? '当前空间';
  int get idleMinutes => session?.idleMinutes ?? 5;
  bool get darkAppearance => _preferences.darkAppearance;
  List<int> get ownHolidayCalendarIds => _preferences.calendars;
  List<int> get holidayCalendarIds => ownHolidayCalendarIds;
  List<ImportedHoliday> get holidayDefinitions => _preferences.holidays;
  String get shareCode =>
      session?.shareCode ?? (throw VaultException('请先解锁当前空间'));
  List<String> get integrityWarnings => _snapshot?.warnings ?? const [];
  ReceivedRecords get receivedRecords {
    final active = session;
    return ReceivedRecords(
      active == null ? const {} : store.recordReceipts(active),
      integrityWarnings,
    );
  }

  String newId() =>
      base64UrlEncode(List.generate(16, (_) => _random.nextInt(256)))
          .replaceAll('=', '');
  IndependentVault reopen() => IndependentVault(
    store,
    recoveryPolicy: _recoveryPolicy,
    policyStore: _policies,
    encodeRecords: encodeRecords,
  );
  Future<void> load() async {
    _exists = await file.exists();
  }

  void _clearView() {
    _creationPending = false;
    _preferences = SpacePreferences();
    _snapshot = null;
  }

  void lock() {
    _scope.clear();
    _clearView();
  }

  Future<void> _open(String password) async {
    _clearView();
    var pending = false;
    final active = await _scope.replace((ensureCurrent) async {
      final opened = await store.open(password, ensureCurrent: ensureCurrent);
      if (opened == null) throw VaultException('密码错误或档案损坏');
      try {
        pending = opened.slot == 0 && await store.needsCreationSetup(opened);
        ensureCurrent();
        return opened;
      } catch (_) {
        opened.dispose();
        rethrow;
      }
    });
    if (!identical(active, session)) throw VaultException('会话已经关闭');
    try {
      _preferences = store.preferences(active);
      _creationPending = pending;
    } catch (_) {
      lock();
      rethrow;
    }
  }

  Future<bool> unlock(String password) async {
    await _open(password);
    return true;
  }

  Future<void> enterFree() => _open('');

  Future<void> configureCreationPassword(String password) =>
      _scope.commit((lease) async {
        await store.configureCreationPassword(lease.session, password);
        if (lease.isCurrent) _creationPending = false;
      });

  Future<void> chooseRecoveryPolicy(RecoveryPolicy choice) =>
      _scope.commit((lease) async {
        if (_recoveryPolicy != null) throw VaultException('找回方式已经确定');
        final chosen = await _policies.choose(
          choice,
          ensureCurrent: lease.ensureCurrent,
        );
        // This installation-wide choice survives an acknowledged write even if
        // the initiating session closes before its UI resumes.
        _recoveryPolicy = chosen;
      });

  Future<String> get myAuthorCode =>
      _scope.run((lease) => store.authorCode(lease.session));
  String? authorCodeFor(String id) => _snapshot?.documents[id]?.author;
  bool canManage(String id) {
    final active = session;
    final document = _snapshot?.documents[id];
    return active != null &&
        document != null &&
        document.indices.every(active.canManage);
  }

  List<String> recipients(String id) {
    final document = _snapshot?.documents[id];
    return document == null || session == null
        ? []
        : session!.recipients(document.indices.first);
  }

  bool isAuthorVerified(String id) {
    if (canManage(id)) return true;
    final active = session;
    final document = _snapshot?.documents[id];
    if (active == null || document == null) return false;
    final receipt = store.recordReceipts(active)[id];
    return receipt != null &&
        receipt.author == document.author &&
        document.authorVerified;
  }

  Future<RecordSnapshot> _read(SessionLease<SpaceSession> lease) async {
    try {
      return await _readVerified(lease);
    } catch (_) {
      // Failed validation must not leave an earlier permission snapshot usable.
      // A cancelled old operation must also never clear a newer session's data.
      lease.ensureCurrent();
      _snapshot = null;
      rethrow;
    }
  }

  Future<RecordSnapshot> _readVerified(SessionLease<SpaceSession> lease) async {
    final active = lease.session;
    final next = await store.readSnapshot(active);
    lease.ensureCurrent();
    if (next.receiptUpdates.isNotEmpty) {
      await store.rememberRecords(active, next.receiptUpdates);
    }
    lease.ensureCurrent();
    _snapshot = next;
    return next;
  }

  Future<RecordSnapshot> _ensureRead(SessionLease<SpaceSession> lease) async {
    lease.ensureCurrent();
    return _snapshot ?? await _read(lease);
  }

  Future<List<DiaryEntry>> listEntries({
    String query = '',
    bool trash = false,
  }) => _scope.run(
    (lease) async => (await _read(lease)).select(query: query, trash: trash),
  );
  Future<({List<DiaryEntry> visible, List<DiaryEntry> trash})>
  listEntrySnapshot() => _scope.run((lease) async {
    final snapshot = await _read(lease);
    return (visible: snapshot.select(), trash: snapshot.select(trash: true));
  });

  Future<void> _settings(
    SessionLease<SpaceSession> lease,
    SpacePreferences next,
  ) async {
    await store.setPreferences(lease.session, next);
    if (lease.isCurrent) _preferences = next;
  }

  Future<void> renameSpace(String name) => _scope.commit((lease) async {
    final value = name.trim();
    if (value != lease.session.name) await store.rename(lease.session, value);
  });
  Future<void> setIdleMinutes(int minutes) => _scope.commit((lease) async {
    if (minutes != lease.session.idleMinutes) {
      await store.setIdleMinutes(lease.session, minutes);
    }
  });
  Future<void> setDarkAppearance(bool dark) => _scope.commit((lease) async {
    if (dark != _preferences.darkAppearance) {
      await _settings(lease, _preferences.copyWith(darkAppearance: dark));
    }
  });
  Future<void> setHolidayCalendarIds(List<int> ids) {
    final selected = ids.where((id) => id >= 0).toSet().toList()..sort();
    return _scope.commit(
      (lease) => _settings(lease, _preferences.copyWith(calendars: selected)),
    );
  }

  Future<List<ImportedHoliday>> importedHolidays() =>
      _scope.run((_) async => _preferences.holidays);
  Future<int> importHolidays(List<ImportedHoliday> holidays) {
    final incoming = List<ImportedHoliday>.of(holidays);
    return _scope.commit((lease) async {
      final prior = _preferences.holidays.toSet();
      final all = {...prior, ...incoming};
      final added = all.length - prior.length;
      if (added == 0) return 0;
      await _settings(lease, _preferences.copyWith(holidays: all.toList()));
      return added;
    });
  }

  Future<void> clearImportedHolidays() => _scope.commit(
    (lease) => _settings(lease, _preferences.copyWith(holidays: [])),
  );

  Future<RecordDocument> _put(
    SessionLease<SpaceSession> lease,
    DiaryEntry entry, {
    String? checkpointId,
    List<String>? recipients,
  }) async {
    final snapshot = await _ensureRead(lease);
    final prior = snapshot.documents[entry.id];
    final version = (prior?.version ?? 0) + 1;
    final author = await store.authorCode(lease.session);
    final keepsSelf =
        recipients == null || recipients.contains(lease.session.shareCode);
    final encoded = await encodeRecords(
      RecordEncodingRequest(
        records: [RecordEncoding(entry, revision: newId(), version: version)],
        recordBytes: store.recordBytes,
        maxBlocks: store.layout.recordsPerSpace,
        capacity: min(
          store.layout.recordsPerSpace,
          lease.session.remainingRecordCapacity + (prior?.indices.length ?? 0),
        ),
      ),
    );
    lease.ensureCurrent();
    final indices = await store.replaceRecords(
      lease.session,
      prior?.indices ?? [],
      encoded.contents,
      clearRecoveryDraftId: checkpointId,
      recipients: recipients,
      precondition: prior == null
          ? EditTarget.fresh(entry.id)
          : EditTarget.existing(prior.stamp),
    );
    final committed = RecordDocument(
      encoded.documents.single,
      indices,
      author: author,
      authorVerified: true,
    );
    if (lease.isCurrent) {
      _snapshot = snapshot.changed({entry.id: keepsSelf ? committed : null});
    }
    return committed;
  }

  /// A whole-record application command. Interactive edits use VaultEdit.
  Future<void> putEntry(DiaryEntry entry) {
    return _scope.commit((lease) async {
      final prior = (await _ensureRead(lease)).documents[entry.id];
      if (prior?.entry.deleted == true && !entry.deleted) throw EditConflict();
      await _put(lease, entry);
    });
  }

  EditTarget targetFor(DiaryEntry original) {
    final current = _snapshot?.documents[original.id];
    if (current == null ||
        current.entry.deleted ||
        !canManage(original.id) ||
        !current.entry.sameContent(original)) {
      throw EditConflict();
    }
    return EditTarget.existing(current.stamp);
  }

  VaultEdit edit(EditTarget target, {String? checkpointId}) => VaultEdit._(
    this,
    session ?? (throw VaultException('请先登录空间')),
    target,
    checkpointId,
  );

  /// Capture before opening a confirmation or sharing form. A command never
  /// adopts a newer record, even if its ID or displayed content is reused.
  VaultRecordCommand commandFor(DiaryEntry displayed) {
    final current = _snapshot?.documents[displayed.id];
    if (current == null ||
        !canManage(displayed.id) ||
        !current.entry.sameContent(displayed)) {
      throw RecordConflict();
    }
    return VaultRecordCommand._(
      this,
      session!,
      current.stamp,
      displayed.deleted,
    );
  }

  /// Applies a checkbox intent to the latest local snapshot in the session
  /// queue, preserving other tasks and fields changed by earlier commands.
  /// A changed checklist structure is rejected instead of guessing its row.
  Future<void> setTodo(TodoItem item, bool completed) =>
      _scope.commit((lease) async {
        final current = (await _ensureRead(lease))
            .documents[item.entry.id]
            ?.entry;
        if (current == null || current.deleted || current.type != '备忘录') {
          throw VaultException('待办已删除或改变，请重新读取');
        }
        if (!canManage(current.id)) throw VaultException('共享待办只能阅读');
        final updated = item.applyTo(current, completed);
        if (!identical(updated, current)) await _put(lease, updated);
      });
  Future<void> _deleted(String id, bool value, {String? checkpointId}) =>
      _scope.commit((lease) async {
        final current = (await _ensureRead(lease)).documents[id];
        if (current == null) throw VaultException('记录不存在');
        await _put(
          lease,
          current.entry.copyWith(deleted: value),
          checkpointId: checkpointId,
        );
      });
  Future<void> deleteEntry(String id, {String? checkpointId}) =>
      _deleted(id, true, checkpointId: checkpointId ?? id);
  Future<void> restoreEntry(String id) => _deleted(id, false);
  Future<void> purgeEntry(String id) => _scope.commit((lease) async {
    final current = (await _ensureRead(lease)).documents[id];
    if (current == null) throw VaultException('记录不存在');
    await _purge(lease, current);
  });
  Future<void> _purge(
    SessionLease<SpaceSession> lease,
    RecordDocument current,
  ) async {
    await store.replaceRecords(
      lease.session,
      current.indices,
      [],
      clearRecoveryDraftId: current.entry.id,
      precondition: EditTarget.existing(current.stamp),
    );
    if (lease.isCurrent) {
      _snapshot = _snapshot?.changed({current.entry.id: null});
    }
  }

  Future<void> setAccess(String id, List<String> otherCodes, bool includeSelf) {
    final codes = List<String>.of(otherCodes);
    return _scope.commit((lease) async {
      final current = (await _ensureRead(lease)).documents[id];
      if (current == null) throw VaultException('记录不存在');
      await _put(
        lease,
        current.entry,
        recipients: {
          if (includeSelf) lease.session.shareCode,
          ...codes,
        }.toList(),
      );
    });
  }

  /// The displayed instance establishes which snapshot the user is looking at.
  /// A later command uses its full version, not a new lookup by display ID.
  VaultAuthorVerification verificationFor(DiaryEntry displayed) {
    final active = session;
    final document = _snapshot?.documents[displayed.id];
    if (active == null ||
        document == null ||
        !identical(document.entry, displayed) ||
        canManage(displayed.id)) {
      throw RecordConflict();
    }
    return VaultAuthorVerification._(
      this,
      active,
      document,
      store.recordReceipts(active)[displayed.id],
    );
  }

  VaultReceiptCommand forgetReceiptFor(ReceivedRecord displayed) {
    final active = session;
    if (active == null) throw VaultException('请先解锁当前空间');
    if (!identical(
      store.recordReceipts(active)[displayed.id],
      displayed.receipt,
    )) {
      throw ReceiptConflict();
    }
    return VaultReceiptCommand._(this, active, displayed);
  }

  Future<void> checkpointDraft(RecoveryDraft draft) =>
      _scope.commit((lease) => store.saveRecoveryDraft(lease.session, draft));

  Future<
    ({
      DiaryEntry entry,
      bool persisted,
      String checkpointId,
      bool conflict,
      EditTarget target,
    })?
  >
  pendingRecoveryDraft() => _scope.run((lease) async {
    final snapshot = await _read(lease);
    final draft = store.recoveryDraft(lease.session);
    return draft == null ? null : _resolveDraft(draft, snapshot);
  });

  Future<
    ({
      DiaryEntry entry,
      bool persisted,
      String checkpointId,
      bool conflict,
      EditTarget target,
    })
  >
  resolveRecoveryDraft(RecoveryDraft draft) => _scope.run(
    (lease) async => _resolveDraft(draft, await _ensureRead(lease)),
  );

  ({
    DiaryEntry entry,
    bool persisted,
    String checkpointId,
    bool conflict,
    EditTarget target,
  })
  _resolveDraft(RecoveryDraft draft, RecordSnapshot snapshot) {
    final current = snapshot.documents[draft.id];
    final conflict = draft.base == null
        ? current != null
        : !draft.base!.matches(current?.stamp) ||
              !canManage(draft.id) ||
              current!.entry.deleted;
    final entry = !conflict
        ? draft.entry
        : draft.entry.copyWith(
            id: newId(),
            title: '${draft.entry.title}（恢复草稿）',
            deleted: false,
          );
    if (conflict) entry.validate();
    final target = conflict ? EditTarget.fresh(entry.id) : draft.target;
    return (
      entry: entry,
      persisted: target.persisted,
      checkpointId: draft.id,
      conflict: conflict,
      target: target,
    );
  }

  Future<void> changeOwnPassword(String oldPassword, String newPassword) =>
      _scope.commit((lease) async {
        if (lease.session.slot == 0) throw VaultException('免密码日常空间不能设置非空密码');
        final check = await store.open(oldPassword);
        try {
          if (check?.shareCode != lease.session.shareCode) {
            throw VaultException('当前密码错误');
          }
        } finally {
          check?.dispose();
        }
        await store.changePassword(lease.session, newPassword);
        if (lease.isCurrent) _snapshot = null;
      });
  Future<void> createSpace(
    String creationPassword,
    String password,
    String name,
  ) => _scope.commit(
    (lease) => store.createSpace(
      creationPassword,
      password,
      name,
      ensureCurrent: lease.ensureCurrent,
    ),
  );

  Future<void> rotateKeys(String password) => _scope.commit((lease) async {
    final check = await store.open(
      password,
      ensureCurrent: lease.ensureCurrent,
    );
    try {
      lease.ensureCurrent();
      if (check == null ||
          check.slot == 0 ||
          check.shareCode != lease.session.shareCode) {
        throw VaultException('当前空间密码错误');
      }
      await store.rotateKeys(lease.session);
      if (lease.isCurrent) _snapshot = null;
    } finally {
      check?.dispose();
    }
  });

  Future<void> forgetHistoricalKeys() => _scope.commit((lease) async {
    await store.forgetHistoricalKeys(lease.session);
    if (lease.isCurrent) _snapshot = null;
  });
  Future<void> exportBackup(File destination, String password) => _scope.commit(
    (lease) => store.exportEncryptedBackup(
      destination,
      password,
      ensureCurrent: lease.ensureCurrent,
    ),
  );

  Future<void> changeCreationPassword(String previous, String next) =>
      _scope.commit(
        (lease) => store.changeCreationPassword(
          previous,
          next,
          ensureCurrent: lease.ensureCurrent,
        ),
      );
  Future<void> restoreBackup(
    File source,
    String backupPassword,
    String spacePassword,
  ) async {
    _clearView();
    await _scope.replaceByCommit((ensureCurrent) async {
      await store.restoreEncryptedBackup(
        source,
        backupPassword,
        spacePassword,
        ensureCurrent: ensureCurrent,
      );
      _exists = true;
    });
  }

  Future<void> exportVisiblePackage(File destination, String password) =>
      _scope.commit((lease) async {
        final entries = (await _read(lease)).select();
        await store.writeVisiblePackage(
          destination,
          VisiblePackage(entries),
          password,
          ensureCurrent: lease.ensureCurrent,
        );
      });
  Future<int> importVisiblePackage(File source, String password) =>
      _scope.commit((lease) async {
        final package = await store.readVisiblePackage(
          source,
          password,
          maxEntries: lease.session.remainingRecordCapacity,
          ensureCurrent: lease.ensureCurrent,
        );
        lease.ensureCurrent();
        final entries = package.entries;
        if (entries.isEmpty) return 0;
        final author = await store.authorCode(lease.session);
        final encoded = await encodeRecords(
          RecordEncodingRequest(
            records: [
              for (final entry in entries)
                RecordEncoding(
                  entry.copyWith(id: newId()),
                  revision: newId(),
                  version: 1,
                ),
            ],
            recordBytes: store.recordBytes,
            maxBlocks: store.layout.recordsPerSpace,
            capacity: lease.session.remainingRecordCapacity,
            capacityError: '资料包超过当前空间剩余容量',
          ),
        );
        lease.ensureCurrent();
        final indices = await store.replaceRecords(
          lease.session,
          [],
          encoded.contents,
        );
        if (lease.isCurrent && _snapshot != null) {
          var offset = 0;
          final changes = <String, RecordDocument>{};
          for (var i = 0; i < encoded.documents.length; i++) {
            final end = offset + encoded.lengths[i];
            final decoded = encoded.documents[i];
            changes[decoded.entry.id] = RecordDocument(
              decoded,
              indices.sublist(offset, end),
              author: author,
              authorVerified: true,
            );
            offset = end;
          }
          _snapshot = _snapshot!.changed(changes);
        }
        return entries.length;
      });

  Future<RecoveryCard> createRecoveryCard(RecoverySetup setup) => _scope.run(
    (lease) => _recovery.create(
      lease.session,
      setup,
      ensureCurrent: lease.ensureCurrent,
    ),
  );
  Future<void> activateRecoveryCard(RecoveryCard card, RecoveryProof proof) =>
      _scope.commit((lease) async {
        await _recovery.activate(
          lease.session,
          card,
          proof,
          ensureCurrent: lease.ensureCurrent,
        );
        if (lease.isCurrent) _snapshot = null;
      });

  Future<void> revokeRecovery() => _scope.commit((lease) async {
    await store.revokeRecovery(lease.session);
    if (lease.isCurrent) _snapshot = null;
  });

  Future<void> recoverWithCard(
    RecoveryCard card,
    RecoveryProof proof,
    String newPassword,
  ) => _scope.commit((lease) async {
    await _recovery.recover(
      card,
      proof,
      newPassword,
      ensureCurrent: lease.ensureCurrent,
    );
    if (lease.isCurrent) _snapshot = null;
  });
}

/// One source confirmation binds the displayed record, login and receipt.
/// Readback may replace objects but cannot silently substitute another version.
class VaultAuthorVerification {
  VaultAuthorVerification._(
    this._vault,
    this._session,
    this._document,
    this._prior,
  );
  final IndependentVault _vault;
  final SpaceSession _session;
  final RecordDocument _document;
  final RecordReceipt? _prior;
  bool _committed = false;
  bool get committed => _committed;
  DiaryEntry get entry => _document.entry;
  String get authorCode => _document.author;
  bool get isCurrent {
    if (!identical(_vault.session, _session)) return false;
    final current = _vault._snapshot?.documents[entry.id];
    return current != null &&
        current.author == authorCode &&
        _document.stamp.matches(current.stamp) &&
        _vault.store
                .recordReceipts(_session)[entry.id]
                ?.accepts(_document.receipt) !=
            false;
  }

  bool get isVerified {
    if (!isCurrent || !_vault.isAuthorVerified(entry.id)) return false;
    final receipt = _vault.store.recordReceipts(_session)[entry.id];
    return receipt?.version == _document.version &&
        receipt?.hash == _document.receipt.hash;
  }

  Future<void> verify(
    String independentlyReceivedCode,
  ) => _vault._scope.commit((lease) async {
    if (!identical(lease.session, _session)) throw VaultException('操作所属会话已经关闭');
    if (_committed ||
        !isCurrent ||
        !identical(_vault.store.recordReceipts(_session)[entry.id], _prior)) {
      throw RecordConflict();
    }
    if (independentlyReceivedCode.trim() != authorCode) {
      throw VaultException('来源验证代码不匹配；请通过独立渠道向来源核对');
    }
    await _vault.store.trustRecord(
      lease.session,
      version: _document.stamp,
      indices: _document.indices,
      receipt: _document.receipt,
      expectedReceipt: _prior,
    );
    _committed = true;
    if (lease.isCurrent) {
      final snapshot = _vault._snapshot;
      _vault._snapshot = snapshot?.changed({
        for (final item in snapshot.documents.entries)
          if (item.value.author == authorCode)
            item.key: item.value.verifyAuthor(),
      });
    }
  });
}

/// A receipt confirmation is bound to the original login and metadata value.
/// Success consumes it, while a failed file replacement permits an explicit
/// retry only if that original receipt is still present.
class VaultReceiptCommand {
  VaultReceiptCommand._(this._vault, this._session, this._displayed);
  final IndependentVault _vault;
  final SpaceSession _session;
  final ReceivedRecord _displayed;
  bool _committed = false;

  Future<void> forget() => _vault._scope.commit((lease) async {
    if (!identical(lease.session, _session)) {
      throw VaultException('操作所属会话已经关闭');
    }
    if (_committed) throw ReceiptConflict();
    await _vault.store.forgetRecordReceipt(
      lease.session,
      _displayed.id,
      expected: _displayed.receipt,
    );
    _committed = true;
    // The next query must rebuild warnings and permissions after unpinning.
    if (lease.isCurrent) _vault._snapshot = null;
  });
}

/// A confirmation applies to exactly one record version in one login. Unlike
/// VaultEdit this expectation never advances; a second action needs a new
/// confirmation. The storage layer checks the physical blocks again.
class VaultRecordCommand {
  VaultRecordCommand._(
    this._vault,
    this._session,
    this._version,
    this._deleted,
  );
  final IndependentVault _vault;
  final SpaceSession _session;
  final RecordVersion _version;
  final bool _deleted;
  String get id => _version.id;

  Future<void> _run(
    bool deleted,
    Future<void> Function(SessionLease<SpaceSession>, RecordDocument) write,
  ) => _vault._scope.commit((lease) async {
    if (!identical(lease.session, _session)) throw VaultException('操作所属会话已经关闭');
    final current = (await _vault._ensureRead(lease)).documents[id];
    if (_deleted != deleted ||
        current == null ||
        current.entry.deleted != deleted ||
        !_vault.canManage(id) ||
        !_version.matches(current.stamp)) {
      throw RecordConflict();
    }
    await write(lease, current);
  });

  Future<void> delete() => _run(false, (lease, current) async {
    await _vault._put(
      lease,
      current.entry.copyWith(deleted: true),
      checkpointId: id,
    );
  });
  Future<void> restore() => _run(true, (lease, current) async {
    await _vault._put(lease, current.entry.copyWith(deleted: false));
  });
  Future<void> purge() => _run(true, _vault._purge);
  Future<void> setAccess(List<String> otherCodes, bool includeSelf) {
    final codes = List<String>.of(otherCodes);
    return _run(false, (lease, current) async {
      await _vault._put(
        lease,
        current.entry,
        recipients: {
          if (includeSelf) lease.session.shareCode,
          ...codes,
        }.toList(),
      );
    });
  }
}

/// A single interactive record capability. The expectation advances inside
/// the session queue only after commit, and survives read failures unchanged.
class VaultEdit {
  VaultEdit._(this._vault, this._session, EditTarget target, this.checkpointId)
    : id = target.id,
      _expected = target.base;
  final IndependentVault _vault;
  final SpaceSession _session;
  final String id;
  final String? checkpointId;
  RecordVersion? _expected;
  bool _released = false;
  EditTarget get target => _expected == null
      ? EditTarget.fresh(id)
      : EditTarget.existing(_expected!);
  void _checkSession(SessionLease<SpaceSession> lease) {
    if (_released || !identical(lease.session, _session)) {
      throw VaultException('编辑会话已经关闭');
    }
  }

  Future<RecordDocument?> _checkRecord(SessionLease<SpaceSession> lease) async {
    _checkSession(lease);
    final current = (await _vault._ensureRead(lease)).documents[id];
    target.check(
      current?.stamp,
      manageable: _vault.canManage(id),
      deleted: current?.entry.deleted ?? false,
    );
    return current;
  }

  Future<void> save(DiaryEntry entry) {
    if (entry.id != id || entry.deleted) throw VaultException('编辑内容身份或状态不正确');
    return _vault._scope.commit((lease) async {
      await _checkRecord(lease);
      final next = await _vault._put(lease, entry, checkpointId: checkpointId);
      _expected = next.stamp;
    });
  }

  Future<void> delete() => _vault._scope.commit((lease) async {
    final current = await _checkRecord(lease);
    if (current == null) throw EditConflict();
    final next = await _vault._put(
      lease,
      current.entry.copyWith(deleted: true),
      checkpointId: checkpointId ?? id,
    );
    _expected = next.stamp;
    _released = true;
  });
  RecoveryDraft capture(DiaryEntry entry) {
    if (entry.id != id) throw VaultException('草稿不属于当前编辑');
    return RecoveryDraft(entry: entry, base: _expected);
  }

  void release() {
    _released = true;
  }
}
