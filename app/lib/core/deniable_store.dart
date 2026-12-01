import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'archive_file.dart';
import 'archive_backup.dart';
import 'backup_codec.dart';
import 'archive_crypto.dart';
import 'credential_input.dart';
import 'encoded_data.dart';
import 'key_derivation.dart';
import 'package_decoder.dart';
import 'record_crypto.dart';
import 'record_write_batch.dart';
import 'record_input.dart';
import 'record_reader.dart';
import 'physical_record.dart';
import 'record_snapshot.dart';
import 'space_metadata.dart';
import 'space_context.dart';
import 'archive_layout.dart';
import 'vault_exception.dart';
import 'record_version.dart';
import 'record_codec.dart';
import 'received_records.dart';
import 'unreadable_records.dart';
import 'visible_package.dart';
import 'visible_package_codec.dart';
import 'visible_package_file.dart';

export 'physical_record.dart' show DeniableRecord;

/// Fixed-capacity independent spaces with a separate creation credential.
/// Multiple snapshots can reveal writes; this is not an ORAM protocol.
class DeniableStore {
  static const envelopeCount = RecordCrypto.envelopeCount;
  static const _tagSize = ArchiveCrypto.tagBytes;

  final File file;
  final int memoryPower;
  final ArchiveLayout layout;
  late final ArchiveFile _archive;
  late final ArchiveBackup _backup;
  late final VisiblePackageFile _packages;
  int get backupBytes => _backup.codec.encodedBytes;
  int get spaceSlots => layout.spaceSlots;
  int get recordSlots => layout.recordSlots;
  int get spaceBytes => layout.spaceBytes;
  int get recordBytes => layout.recordBytes;
  late final ArchiveCrypto _crypto;
  late final RecordCrypto _records;
  final RecordBatchSealer sealRecords;
  final RecordReadLauncher startRead;
  Future<String> authorCode(SpaceSession session) async {
    _requireSession(session);
    return session._authorCode;
  }

  Future<void> _requireTrustableAuthor(
    ArchiveTransaction tx,
    SpaceSession session,
    String code,
  ) async {
    _requireSession(session);
    if (session.slot == 0) {
      throw VaultException('免密码空间的信任列表可被文件持有者修改，不能用于来源身份核对');
    }
    decodeFixed(code, 32);
    final public = await _open(tx, '', session._requireActive);
    try {
      if (public != null && public._authorCode == code) {
        throw VaultException('免密码空间的来源密钥可由文件持有者取得，不能设为可信来源');
      }
    } finally {
      public?.dispose();
    }
  }

  Future<void> trustAuthor(SpaceSession session, String code) =>
      _archive.access((tx) async {
        await _requireFresh(tx, session);
        await _requireTrustableAuthor(tx, session, code);
        if (session._state.trustedAuthors.contains(code)) return;
        await _commitSpace(
          tx,
          session,
          session._state.copyWith(
            trustedAuthors: [...session._state.trustedAuthors, code],
          ),
        );
      });

  /// Verify the displayed physical document and commit identity + receipt under
  /// the same file lock. No full-archive read or receipt advancement precedes it.
  Future<void> trustRecord(
    SpaceSession session, {
    required RecordVersion version,
    required List<int> indices,
    required RecordReceipt receipt,
    required RecordReceipt? expectedReceipt,
  }) {
    final positions = List<int>.unmodifiable(indices);
    return _archive.access((tx) async {
      await _requireFresh(tx, session);
      if (!identical(session._state.receipts[version.id], expectedReceipt)) {
        throw RecordConflict();
      }
      await _requireTrustableAuthor(tx, session, receipt.author);
      if (positions.isEmpty ||
          positions.length > recordSlots ~/ spaceSlots ||
          positions.toSet().length != positions.length ||
          positions.any(
            (index) =>
                index < 0 || index >= recordSlots || session.canManage(index),
          )) {
        throw RecordConflict();
      }
      final pairs = _privatePairs(session);
      try {
        final chunks = <Map<String, dynamic>>[];
        for (final index in positions) {
          session._requireActive();
          final bytes = await tx.read(_recordOffset(index), recordBytes);
          OpenedRecord? opened;
          for (final pair in pairs) {
            opened = await _records.open(bytes, pair.pair, index);
            if (opened != null) break;
          }
          if (opened == null ||
              opened.authorCode != receipt.author ||
              !version.matchesChunk(opened.content)) {
            throw RecordConflict();
          }
          chunks.add(opened.content);
        }
        // Recompute the content hash: a correctly signed chunk header alone
        // does not establish that the stored payload is the displayed payload.
        final decoded = await RecordCodec(
          recordBytes: recordBytes,
          maxBlocks: recordSlots ~/ spaceSlots,
        ).decode(chunks);
        final title = decoded.entry.title;
        if (decoded.entry.id != version.id ||
            decoded.revision != version.revision ||
            decoded.version != version.number ||
            decoded.storedHash != version.hash ||
            receipt.version != decoded.version ||
            receipt.hash != decoded.hash ||
            receipt.label !=
                (title.length > 120 ? title.substring(0, 120) : title)) {
          throw RecordConflict();
        }
      } on VaultException {
        // Do not commit any trust state if blocks were replaced, revoked,
        // incomplete or malformed while confirmation was pending.
        throw RecordConflict();
      } finally {
        for (final pair in pairs) {
          pair.dispose();
        }
      }
      final prior = session._state.receipts[version.id];
      if (prior?.accepts(receipt) == false) throw RecordConflict();
      final trusted = {
        ...session._state.trustedAuthors,
        receipt.author,
      }.toList();
      await _commitSpace(
        tx,
        session,
        session._state.copyWith(
          trustedAuthors: trusted,
          receipts: {...session._state.receipts, version.id: receipt},
        ),
      );
    });
  }

  DeniableStore(
    this.file, {
    this.memoryPower = 16,
    int spaceSlots = 32,
    int recordSlots = 256,
    int spaceBytes = 64 * 1024,
    int recordBytes = 256 * 1024,
    ArchiveFileIO fileIO = const ArchiveFileIO(),
    this.sealRecords = sealRecordBatch,
    this.startRead = RecordReadJob.start,
    PackageDecodeLauncher startPackageDecode = PackageDecodeJob.start,
    KeyDerivationQueue? derivations,
  }) : layout = ArchiveLayout(
         spaceSlots: spaceSlots,
         recordSlots: recordSlots,
         spaceBytes: spaceBytes,
         recordBytes: recordBytes,
       ) {
    _archive = ArchiveFile(file, length: layout.totalBytes, io: fileIO);
    _crypto = ArchiveCrypto(memoryPower: memoryPower, derivations: derivations);
    _records = RecordCrypto(_crypto, recordBytes: recordBytes);
    _packages = VisiblePackageFile(
      VisiblePackageCodec(
        _crypto,
        maxEntryBytes:
            RecordCodec(
              recordBytes: recordBytes,
              maxBlocks: layout.recordsPerSpace,
            ).chunkBytes *
            layout.recordsPerSpace,
      ),
      dataDirectory: file.parent,
      io: fileIO,
      startDecode: startPackageDecode,
    );
    _backup = ArchiveBackup(
      _archive,
      BackupCodec(layout, _crypto),
      validate: _validateBackup,
    );
  }

  /// Production v3 layout: fixed maximum capacity, never an account count.
  factory DeniableStore.independent(File file, {int memoryPower = 16}) =>
      DeniableStore(
        file,
        memoryPower: memoryPower,
        spaceSlots: 16,
        recordSlots: 512,
        recordBytes: 128 * 1024,
      );

  int get totalBytes => layout.totalBytes;
  int _spaceOffset(int index) => layout.spaceOffset(index);
  int _recordOffset(int index) => layout.recordOffset(index);

  Uint8List _bytes(int count) => _crypto.bytes(count);
  String _b64(List<int> bytes) => encodeBytes(bytes);

  Future<void> exportEncryptedBackup(
    File destination,
    String password, {
    void Function()? ensureCurrent,
  }) => _backup.export(destination, password, ensureCurrent: ensureCurrent);

  Future<void> restoreEncryptedBackup(
    File source,
    String backupPassword,
    String spacePassword, {
    void Function()? ensureCurrent,
  }) => _backup.restore(
    source,
    backupPassword,
    spacePassword,
    ensureCurrent: ensureCurrent,
  );

  /// Validate the public and supplied private space without publishing either.
  /// An empty private credential is accepted only for an all-pending daily file.
  /// Unknown-password spaces cannot be checked; application schemas are read by
  /// the application after restore, separately from the storage commit.
  Future<void> _validateBackup(
    File candidate,
    String password,
    void Function()? ensureCurrent,
  ) async {
    final probe = DeniableStore(
      candidate,
      memoryPower: memoryPower,
      spaceSlots: spaceSlots,
      recordSlots: recordSlots,
      spaceBytes: spaceBytes,
      recordBytes: recordBytes,
      derivations: _crypto.derivationQueue,
    );
    for (final credential in {'', password}) {
      ensureCurrent?.call();
      final opened = await probe.open(credential, ensureCurrent: ensureCurrent);
      try {
        ensureCurrent?.call();
        if (opened == null) {
          throw VaultException(
            credential.isEmpty ? '备份中的日常空间无法打开' : '提供的空间密码不能打开这份备份',
          );
        }
        if (password.isEmpty && !await probe.needsCreationSetup(opened)) {
          throw VaultException('这份备份已启用独立空间，请提供其中一个私人空间的密码');
        }
        await probe.listRecords(opened);
        ensureCurrent?.call();
      } finally {
        opened?.dispose();
      }
    }
  }

  Future<SpaceMetadata> _newState(int slot, String name) async {
    final pair = await _crypto.exchange.newKeyPair();
    Uint8List? private;
    try {
      private = Uint8List.fromList(await pair.extractPrivateKeyBytes());
      return SpaceMetadata.create(
        layout,
        slot,
        name,
        private,
        _b64((await pair.extractPublicKey()).bytes),
      );
    } finally {
      private?.fillRange(0, private.length, 0);
      pair.destroy();
    }
  }

  SpaceContext _spaceContext(
    int slot,
    List<int> archiveId, {
    bool reservation = false,
  }) => SpaceContext(
    archiveId: archiveId,
    layout: layout,
    slot: slot,
    memoryPower: memoryPower,
    reservation: reservation,
  );

  Future<Uint8List> _newSpace(
    int slot,
    String name,
    List<int> key,
    List<int> archiveId,
  ) async {
    final state = await _newState(slot, name);
    try {
      return await _crypto.sealSpace(
        state.toJson(),
        key,
        _spaceContext(slot, archiveId),
      );
    } finally {
      state.dispose();
    }
  }

  /// Allocation credentials can authenticate only unused reservations. No
  /// exported bearer cards, account registry or space private keys are retained.
  Future<void> initialize({
    required String creationPassword,
    String? initialPassword,
    String initialName = '私人记录',
    void Function(int completed, int total)? onProgress,
    void Function()? ensureCurrent,
  }) => _initialize(
    creationPassword: creationPassword,
    initialPassword: initialPassword,
    initialName: initialName,
    onProgress: onProgress,
    ensureCurrent: ensureCurrent,
  );

  Future<void> initializeDaily({
    void Function(int completed, int total)? onProgress,
    void Function()? ensureCurrent,
  }) => _initialize(onProgress: onProgress, ensureCurrent: ensureCurrent);

  Future<void> _initialize({
    String? creationPassword,
    String? initialPassword,
    String initialName = '私人记录',
    void Function(int completed, int total)? onProgress,
    void Function()? ensureCurrent,
  }) => _archive.access((tx) async {
    ensureCurrent?.call();
    if (await tx.exists()) throw VaultException('档案已存在');
    if (initialPassword != null) {
      CredentialInput.password(initialPassword, creating: true);
    }
    final creation = creationPassword == null
        ? null
        : CredentialInput.password(creationPassword, creating: true);
    if (creation == null && initialPassword != null) {
      throw VaultException('请先设置创建口令再建立私人空间');
    }
    if (initialPassword != null &&
        creation == CredentialInput.password(initialPassword)) {
      throw VaultException('创建口令必须与私人空间密码不同');
    }
    final salt = _bytes(16);
    final initialSlot = initialPassword == null
        ? null
        : 1 + _crypto.random.nextInt(spaceSlots - 1);
    final creationRoot = creation == null
        ? await _crypto.pendingCreationRoot(salt)
        : await _crypto.creationRoot(
            creation,
            salt,
            ensureCurrent: ensureCurrent,
          );
    try {
      final publicKey = await _crypto.derive(
        '',
        salt,
        ensureCurrent: ensureCurrent,
      );
      Uint8List? initialKey;
      try {
        ensureCurrent?.call();
        if (initialPassword != null) {
          initialKey = await _crypto.derive(
            initialPassword,
            salt,
            ensureCurrent: ensureCurrent,
          );
        }
        ensureCurrent?.call();
        // Construct the fixed archive a slot at a time. Holding the complete
        // 65 MiB buffer during onboarding can terminate low-memory devices.
        await tx.replaceWith(
          (handle) async {
            await handle.writeFrom(salt);
            for (var slot = 0; slot < spaceSlots; slot++) {
              ensureCurrent?.call();
              final Uint8List sealed;
              if (slot == 0) {
                sealed = await _newSpace(0, '日常记录', publicKey, salt);
              } else if (slot == initialSlot) {
                sealed = await _newSpace(slot, initialName, initialKey!, salt);
              } else {
                final context = _spaceContext(slot, salt, reservation: true);
                final slotKey = await _crypto.creationSlotKey(
                  creationRoot,
                  context,
                );
                try {
                  sealed = await _crypto.sealSpace(
                    {
                      'marker': creation == null
                          ? 'sengmao-pending-reservation-v5'
                          : 'sengmao-reservation-v5',
                      'slot': slot,
                    },
                    slotKey,
                    context,
                  );
                } finally {
                  slotKey.fillRange(0, slotKey.length, 0);
                }
              }
              await handle.writeFrom(sealed);
            }
            for (var index = 0; index < recordSlots; index++) {
              ensureCurrent?.call();
              await handle.writeFrom(await _records.empty());
              if ((index + 1) % 8 == 0 || index + 1 == recordSlots) {
                onProgress?.call(index + 1, recordSlots);
                // Keep onboarding responsive while filling the fixed archive.
                await Future<void>.delayed(Duration.zero);
              }
            }
          },
          createOnly: true,
          ensureCurrent: ensureCurrent,
        );
      } finally {
        publicKey.fillRange(0, publicKey.length, 0);
        initialKey?.fillRange(0, initialKey.length, 0);
      }
    } finally {
      creationRoot.fillRange(0, creationRoot.length, 0);
    }
  });

  /// An authenticated reservation is the only location that can be replaced.
  Future<void> createSpace(
    String creationPassword,
    String password,
    String name, {
    void Function()? ensureCurrent,
  }) => _archive.access((tx) async {
    ensureCurrent?.call();
    final creation = CredentialInput.password(creationPassword, creating: true);
    final login = CredentialInput.password(password, creating: true);
    if (creation == login) throw VaultException('创建口令必须与空间密码不同');
    if (name.trim().isEmpty || name.trim().runes.length > 24) {
      throw VaultException('名称需为 1～24 个字符');
    }
    final bytes = await tx.read(0, layout.tableBytes);
    final root = await _crypto.creationRoot(
      creation,
      bytes.sublist(0, 16),
      ensureCurrent: ensureCurrent,
    );
    int? available;
    try {
      for (var slot = 1; slot < spaceSlots; slot++) {
        ensureCurrent?.call();
        if (await _unusedReservation(bytes, root, slot)) {
          available = slot;
          break;
        }
      }
    } finally {
      root.fillRange(0, root.length, 0);
    }
    if (available == null) throw VaultException('创建口令无效、预留位置已用完或档案损坏');
    final slot = available;
    final key = await _crypto.derive(
      password,
      bytes.sublist(0, 16),
      ensureCurrent: ensureCurrent,
    );
    try {
      final tag = await _crypto.tag(key);
      for (var i = 0; i < spaceSlots; i++) {
        final start = _spaceOffset(i);
        if (sameBytes(tag, bytes.sublist(start, start + _tagSize))) {
          // A known candidate password already permits offline verification.
          throw VaultException('无法使用此密码，请改用独立随机密码');
        }
      }
      tx.patch(
        _spaceOffset(slot),
        await _newSpace(slot, name, key, bytes.sublist(0, 16)),
      );
      await tx.commit(ensureCurrent: ensureCurrent);
    } finally {
      key.fillRange(0, key.length, 0);
    }
  });

  Future<bool> _unusedReservation(
    Uint8List table,
    List<int> root,
    int slot, {
    bool pending = false,
  }) async {
    final context = _spaceContext(
      slot,
      table.sublist(0, 16),
      reservation: true,
    );
    final key = await _crypto.creationSlotKey(root, context);
    try {
      final offset = _spaceOffset(slot);
      final locator = await _crypto.tag(key);
      if (!sameBytes(locator, table.sublist(offset, offset + _tagSize))) {
        return false;
      }
      final payload = await _crypto.openSpace(
        table.sublist(offset, offset + spaceBytes),
        key,
        context,
      );
      dataKeys(payload, {'marker', 'slot'});
      if (payload['marker'] !=
              (pending
                  ? 'sengmao-pending-reservation-v5'
                  : 'sengmao-reservation-v5') ||
          payload['slot'] != slot) {
        throw VaultException('预留位置认证失败');
      }
      return true;
    } finally {
      key.fillRange(0, key.length, 0);
    }
  }

  Future<bool> _pendingReservations(Uint8List table) async {
    final root = await _crypto.pendingCreationRoot(table.sublist(0, 16));
    try {
      for (var slot = 1; slot < spaceSlots; slot++) {
        if (!await _unusedReservation(table, root, slot, pending: true)) {
          return false;
        }
      }
      return true;
    } finally {
      root.fillRange(0, root.length, 0);
    }
  }

  Future<bool> needsCreationSetup(SpaceSession session) =>
      _archive.access((tx) async {
        await _requireFresh(tx, session);
        if (session.slot != 0) return false;
        return _pendingReservations(await tx.read(0, layout.tableBytes));
      });

  Future<void> configureCreationPassword(
    SpaceSession session,
    String password,
  ) => _archive.access((tx) async {
    await _requireFresh(tx, session);
    if (session.slot != 0) throw VaultException('请在日常空间启用独立空间');
    CredentialInput.password(password, creating: true);
    final table = await tx.read(0, layout.tableBytes);
    // Never trust an editable public flag. Every non-public position must be
    // an authenticated pending reservation before any patch is staged.
    if (!await _pendingReservations(table)) {
      throw VaultException('独立空间已启用或档案已变化，不能重新设置创建口令');
    }
    final id = table.sublist(0, 16);
    final root = await _crypto.creationRoot(
      password,
      id,
      ensureCurrent: session._requireActive,
    );
    try {
      for (var slot = 1; slot < spaceSlots; slot++) {
        session._requireActive();
        final context = _spaceContext(slot, id, reservation: true);
        final key = await _crypto.creationSlotKey(root, context);
        try {
          tx.patch(
            _spaceOffset(slot),
            await _crypto.sealSpace(
              {'marker': 'sengmao-reservation-v5', 'slot': slot},
              key,
              context,
            ),
          );
        } finally {
          key.fillRange(0, key.length, 0);
        }
      }
      await tx.commit(ensureCurrent: session._requireActive);
    } finally {
      root.fillRange(0, root.length, 0);
    }
  });

  Future<void> changeCreationPassword(
    String previous,
    String next, {
    void Function()? ensureCurrent,
  }) => _archive.access((tx) async {
    ensureCurrent?.call();
    final oldPassword = CredentialInput.password(previous, creating: true);
    final newPassword = CredentialInput.password(next, creating: true);
    if (oldPassword == newPassword) throw VaultException('新创建口令应与原口令不同');
    final table = await tx.read(0, layout.tableBytes);
    final archiveId = table.sublist(0, 16);
    final oldRoot = await _crypto.creationRoot(
      oldPassword,
      archiveId,
      ensureCurrent: ensureCurrent,
    );
    Uint8List? newRoot;
    try {
      final slots = <int>[];
      for (var slot = 1; slot < spaceSlots; slot++) {
        ensureCurrent?.call();
        if (await _unusedReservation(table, oldRoot, slot)) slots.add(slot);
      }
      if (slots.isEmpty) throw VaultException('创建口令无效、预留位置已用完或档案损坏');
      final loginKey = await _crypto.derive(
        newPassword,
        archiveId,
        ensureCurrent: ensureCurrent,
      );
      try {
        final locator = await _crypto.tag(loginKey);
        for (var slot = 1; slot < spaceSlots; slot++) {
          final offset = _spaceOffset(slot);
          if (sameBytes(locator, table.sublist(offset, offset + _tagSize))) {
            throw VaultException('创建口令不能与已有空间密码相同');
          }
        }
      } finally {
        loginKey.fillRange(0, loginKey.length, 0);
      }
      newRoot = await _crypto.creationRoot(
        newPassword,
        archiveId,
        ensureCurrent: ensureCurrent,
      );
      for (final slot in slots) {
        ensureCurrent?.call();
        final context = _spaceContext(slot, archiveId, reservation: true);
        final key = await _crypto.creationSlotKey(newRoot, context);
        try {
          tx.patch(
            _spaceOffset(slot),
            await _crypto.sealSpace(
              {'marker': 'sengmao-reservation-v5', 'slot': slot},
              key,
              context,
            ),
          );
        } finally {
          key.fillRange(0, key.length, 0);
        }
      }
      await tx.commit(ensureCurrent: ensureCurrent);
    } finally {
      oldRoot.fillRange(0, oldRoot.length, 0);
      newRoot?.fillRange(0, newRoot.length, 0);
    }
  });

  Future<SpaceSession?> open(
    String password, {
    void Function()? ensureCurrent,
  }) => _archive.access((tx) => _open(tx, password, ensureCurrent));
  Future<SpaceSession?> _open(
    ArchiveTransaction tx,
    String password,
    void Function()? ensureCurrent,
  ) async {
    ensureCurrent?.call();
    CredentialInput.password(password);
    if (!await tx.exists()) return null;
    final bytes = await tx.read(0, layout.tableBytes);
    final key = await _crypto.derive(
      password,
      bytes.sublist(0, 16),
      ensureCurrent: ensureCurrent,
    );
    try {
      final tag = await _crypto.tag(key);
      // Public and password spaces cannot acquire each other's role by moving
      // ciphertext. AEAD additionally authenticates each exact physical slot.
      for (
        var slot = password.isEmpty ? 0 : 1;
        slot < (password.isEmpty ? 1 : spaceSlots);
        slot++
      ) {
        ensureCurrent?.call();
        final start = _spaceOffset(slot);
        if (!sameBytes(tag, bytes.sublist(start, start + _tagSize))) continue;
        SpaceMetadata? state;
        Uint8List? private;
        var transferred = false;
        try {
          final image = bytes.sublist(start, start + spaceBytes);
          final context = _spaceContext(slot, bytes.sublist(0, 16));
          state = SpaceMetadata.fromJson(
            await _crypto.openSpace(image, key, context),
            layout,
            slot,
          );
          private = state.privateKey.copyBytes();
          if (!await _crypto.validPair(private, state.publicKey)) {
            throw VaultException('空间密钥配对无效');
          }
          await _validateHistory(state);
          final author = await _crypto.authorCode(private);
          ensureCurrent?.call();
          final opened = SpaceSession._(
            this,
            slot,
            Uint8List.fromList(key),
            state,
            Uint8List.fromList(image),
            author,
            context,
          );
          transferred = true;
          return opened;
        } on VaultException {
          ensureCurrent?.call();
        } on FormatException {
          ensureCurrent?.call();
        } on SecretBoxAuthenticationError {
          ensureCurrent?.call();
        } finally {
          if (!transferred) state?.dispose();
          private?.fillRange(0, private.length, 0);
        }
      }
      return null;
    } finally {
      key.fillRange(0, key.length, 0);
    }
  }

  void _requireSession(SpaceSession session) {
    if (!identical(session.store, this)) throw VaultException('会话不属于此档案实例');
    session._requireActive();
  }

  /// Inspect all supplied session images and the archive identity under one
  /// file lock. Never combine credentials obtained from different snapshots.
  Future<String> verifiedArchiveId(
    List<SpaceSession> sessions, {
    required void Function() ensureCurrent,
  }) {
    final captured = List<SpaceSession>.unmodifiable(sessions);
    if (captured.isEmpty) throw ArgumentError('需要至少一个已打开的空间');
    return _archive.access((tx) async {
      ensureCurrent();
      for (final session in captured) {
        await _requireFresh(tx, session);
        ensureCurrent();
      }
      final id = _b64(await tx.read(0, 16));
      ensureCurrent();
      return id;
    });
  }

  Future<void> _requireFresh(
    ArchiveTransaction tx,
    SpaceSession session,
  ) async {
    _requireSession(session);
    final archiveId = await tx.read(0, 16);
    _requireSession(session);
    if (!sameBytes(archiveId, session._context.archiveId)) {
      throw VaultException('档案身份发生变化，请重新登录后重试');
    }
    final current = await tx.read(_spaceOffset(session.slot), spaceBytes);
    _requireSession(session);
    if (!sameBytes(current, session._slotImage)) {
      throw VaultException('此空间已在其他会话修改，请重新登录后重试');
    }
  }

  Future<void> _commitSpace(
    ArchiveTransaction tx,
    SpaceSession session,
    SpaceMetadata next, {
    Uint8List? newKey,
    String? newAuthor,
  }) async {
    var published = false;
    try {
      await _requireFresh(tx, session);
      final image = await _crypto.sealSpace(
        next.toJson(),
        newKey ?? session._key,
        session._context,
      );
      tx.patch(_spaceOffset(session.slot), image);
      await tx.commit(ensureCurrent: session._requireActive);
      if (!session._disposed) {
        session._state.dispose();
        session._metadata = next;
        session._slotImage = image;
        if (newKey != null) session._key.setAll(0, newKey);
        if (newAuthor != null) {
          session._authorCode = newAuthor;
          session._unreadable.replace({});
        }
        published = true;
      }
    } finally {
      if (!published) next.dispose();
    }
  }

  Future<void> rename(SpaceSession session, String name) => _archive.access((
    tx,
  ) async {
    _requireSession(session);
    await _commitSpace(tx, session, session._state.copyWith(name: name.trim()));
  });
  SpacePreferences preferences(SpaceSession session) {
    _requireSession(session);
    return session._state.preferences;
  }

  Future<void> setPreferences(SpaceSession session, SpacePreferences value) =>
      _archive.access((tx) async {
        _requireSession(session);
        await _commitSpace(
          tx,
          session,
          session._state.copyWith(preferences: value),
        );
      });
  Map<String, RecordReceipt> recordReceipts(SpaceSession session) {
    _requireSession(session);
    return session._state.receipts;
  }

  RecoveryDraft? recoveryDraft(SpaceSession session) {
    _requireSession(session);
    return session._state.draft;
  }

  Future<void> saveRecoveryDraft(SpaceSession session, RecoveryDraft draft) =>
      _archive.access((tx) async {
        _requireSession(session);
        await _commitSpace(tx, session, session._state.copyWith(draft: draft));
      });
  Future<void> rememberRecords(
    SpaceSession session,
    Map<String, RecordReceipt> updates,
  ) {
    final frozen = Map<String, RecordReceipt>.of(updates);
    return _archive.access((tx) async {
      _requireSession(session);
      if (session.slot == 0) throw VaultException('免密码空间不能保存可信接收记录');
      final receipts = Map<String, RecordReceipt>.of(session._state.receipts);
      for (final item in frozen.entries) {
        if (receipts[item.key]?.accepts(item.value) == false) {
          throw VaultException('共享来源或版本与已保存的接收记录冲突，请重新读取');
        }
        receipts[item.key] = item.value;
      }
      await _commitSpace(
        tx,
        session,
        session._state.copyWith(receipts: receipts),
      );
    });
  }

  Future<void> forgetRecordReceipt(
    SpaceSession session,
    String id, {
    required RecordReceipt expected,
  }) => _archive.access((tx) async {
    _requireSession(session);
    // Receipt values are immutable and retained by unrelated metadata
    // copies. Re-pinning even the same version creates a new value and
    // invalidates the old confirmation. _commitSpace also verifies the
    // encrypted slot image under this same file lock before replacement.
    if (!identical(session._state.receipts[id], expected)) {
      throw ReceiptConflict();
    }
    final receipts = Map<String, RecordReceipt>.of(session._state.receipts)
      ..remove(id);
    await _commitSpace(
      tx,
      session,
      session._state.copyWith(receipts: receipts),
    );
  });

  /// The only record mutation path. Build encrypted patches and next metadata
  /// without touching live state; publish both together after the rename.
  Future<List<int>> replaceRecords(
    SpaceSession session,
    List<int> previous,
    List<Map<String, dynamic>> contents, {
    List<String>? recipients,
    String? clearRecoveryDraftId,
    EditTarget? precondition,
  }) async {
    final indices = List<int>.of(previous);
    final frozen = snapshotRecordInput(
      contents,
      maxRecords: layout.recordsPerSpace,
      recordBytes: recordBytes,
    );
    final codes = recipients == null ? null : List<String>.of(recipients);
    return _archive.access(
      (tx) => _replaceRecords(
        tx,
        session,
        indices,
        frozen,
        recipients: codes,
        clearRecoveryDraftId: clearRecoveryDraftId,
        precondition: precondition,
      ),
    );
  }

  Future<List<int>> _replaceRecords(
    ArchiveTransaction tx,
    SpaceSession session,
    List<int> previous,
    List<Map<String, dynamic>> contents, {
    List<String>? recipients,
    String? clearRecoveryDraftId,
    EditTarget? precondition,
  }) async {
    await _requireFresh(tx, session);
    if (previous.toSet().length != previous.length) {
      throw VaultException('记录索引重复');
    }
    final managed = Map<int, ManagedRecord>.of(session._state.managed);
    final pool = List<int>.of(session._state.recordPool);
    final prior = await _ownedRecords(tx, session, previous);
    final parts = <int>{};
    for (final index in previous) {
      final current = prior[index]!;
      final expected = precondition?.base;
      if (expected != null) {
        final part = current['part'];
        if (!expected.matchesChunk(current) ||
            current['count'] != previous.length ||
            part is! int ||
            part < 0 ||
            part >= previous.length ||
            !parts.add(part)) {
          throw EditConflict();
        }
      }
    }
    if (precondition != null) {
      if (contents.any(
        (chunk) =>
            chunk['_diaryChunks'] != 1 || chunk['document'] != precondition.id,
      )) {
        throw VaultException('写入内容与编辑身份不一致');
      }
      if (precondition.base != null && previous.isEmpty) throw EditConflict();
      if (precondition.base == null) {
        if (previous.isNotEmpty) throw EditConflict();
        // Insert-only needs to inspect owned slots, not the whole archive.
        // This catches same-session low-level writes outside the app cache.
        final existing = await _ownedRecords(
          tx,
          session,
          managed.keys.toList(),
        );
        for (final current in existing.values) {
          if (current['document'] == precondition.id) throw EditConflict();
        }
      }
    }
    final codes = _codes(
      session,
      recipients ??
          (previous.isEmpty
              ? [session.shareCode]
              : managed[previous.first]!.codes),
      includeSelf: false,
    );
    if (contents.length > pool.length + previous.length) {
      throw VaultException('当前空间容量不足，原记录已保留');
    }
    final indices = previous.take(contents.length).toList();
    while (indices.length < contents.length) {
      indices.add(pool.removeLast());
    }
    final erased = previous.skip(contents.length).toList();
    for (final index in erased) {
      pool.add(index);
      managed.remove(index);
    }
    session._requireActive();
    final keepManaged = codes.contains(session.shareCode);
    final request = RecordWriteRequest(
      recordBytes: recordBytes,
      memoryPower: memoryPower,
      indices: indices,
      contents: contents,
      recipients: codes,
      erased: erased,
      authorPrivate: contents.isEmpty
          ? null
          : session._state.privateKey.copyBytes(),
    );
    final created = <ManagedRecord>[];
    PreparedRecords? prepared;
    try {
      if (contents.isNotEmpty || erased.isNotEmpty) {
        prepared = await sealRecords(request);
      }
      // Locking can dispose the session during background computation. Reject
      // the result before accessing metadata or staging any prepared patch.
      session._requireActive();
      for (final patch in prepared?.records ?? <PreparedRecord>[]) {
        tx.patch(_recordOffset(patch.index), patch.bytes);
        final seed = patch.signingSeed;
        if (seed != null && keepManaged) {
          final record = ManagedRecord(codes, seed);
          created.add(record);
          managed[patch.index] = record;
        } else {
          managed.remove(patch.index);
        }
      }
      final clear =
          clearRecoveryDraftId != null &&
          session._state.draft?.id == clearRecoveryDraftId;
      await _commitSpace(
        tx,
        session,
        session._state.copyWith(
          managed: managed,
          recordPool: pool,
          clearDraft: clear,
        ),
      );
    } finally {
      request.dispose();
      prepared?.dispose();
      for (final record in created) {
        record.dispose();
      }
    }
    return indices;
  }

  Future<Map<String, dynamic>> _ownedRecord(
    ArchiveTransaction tx,
    SpaceSession session,
    int index,
  ) async => (await _ownedRecords(tx, session, [index]))[index]!;

  Future<Map<int, Map<String, dynamic>>> _ownedRecords(
    ArchiveTransaction tx,
    SpaceSession session,
    List<int> indices,
  ) async {
    _requireSession(session);
    if (indices.isEmpty) return {};
    if (indices.any(
      (index) => index < 0 || index >= recordSlots || !session.canManage(index),
    )) {
      throw VaultException('没有修改这篇记录的权限');
    }
    // Reuse the authenticated reader under this existing transaction. It owns
    // its read-only handle and closes it before this file lock may be released.
    final result = await _readWithin(
      tx,
      session,
      documents: false,
      selected: indices,
    );
    final contents = {
      for (final record in result.records) record.index: record.content,
    };
    if (contents.length != indices.length ||
        indices.any((i) => !contents.containsKey(i))) {
      throw VaultException('记录读取不完整');
    }
    return contents;
  }

  Future<void> writeVisiblePackage(
    File destination,
    VisiblePackage package,
    String password, {
    void Function()? ensureCurrent,
  }) => _packages.write(
    destination,
    package,
    password,
    maxEntries: recordSlots,
    ensureCurrent: ensureCurrent,
  );

  Future<VisiblePackage> readVisiblePackage(
    File source,
    String password, {
    required int maxEntries,
    void Function()? ensureCurrent,
  }) => _packages.read(
    source,
    password,
    maxEntries: maxEntries,
    ensureCurrent: ensureCurrent,
  );

  Future<Uint8List> sealPackage(
    Map<String, dynamic> payload,
    String password,
    String purpose, {
    void Function()? ensureCurrent,
  }) => _crypto.sealPackage(
    payload,
    password,
    purpose,
    ensureCurrent: ensureCurrent,
  );
  Future<Map<String, dynamic>> openPackage(
    List<int> bytes,
    String password,
    String purpose, {
    void Function()? ensureCurrent,
  }) => _crypto.openPackage(
    bytes,
    password,
    purpose,
    ensureCurrent: ensureCurrent,
  );

  Future<void> setIdleMinutes(SpaceSession session, int minutes) =>
      _archive.access((tx) async {
        _requireSession(session);
        await _commitSpace(
          tx,
          session,
          session._state.copyWith(idleMinutes: minutes),
        );
      });

  Uint8List newRecoveryKey() => _bytes(32);

  Future<String> recoveryActivationStamp(SpaceSession session) =>
      _archive.access((tx) async {
        await _requireFresh(tx, session);
        return _b64((await Sha256().hash(session._slotImage)).bytes);
      });

  Future<void> activateRecovery(
    SpaceSession target,
    SpaceSession source,
    String archiveId,
    List<int> recoveryKey, {
    required String activationStamp,
    required void Function() ensureCurrent,
  }) => _archive.access((tx) async {
    ensureCurrent();
    if (target.slot == 0 ||
        source.slot == 0 ||
        target.slot == source.slot ||
        recoveryKey.length != 32) {
      throw VaultException('恢复授权无效');
    }
    await _requireFresh(tx, target);
    if (_b64((await Sha256().hash(target._slotImage)).bytes) !=
        activationStamp) {
      throw VaultException('空间在恢复卡生成后已变化，请重新生成并保存恢复卡');
    }
    await _requireFresh(tx, source);
    if (_b64(await tx.read(0, 16)) != archiveId) {
      throw VaultException('恢复档案不匹配');
    }
    ensureCurrent();
    if (target._state.recoveryKey == null) {
      await _commitSpace(
        tx,
        target,
        target._state.copyWith(recoveryKey: recoveryKey),
      );
    } else {
      final rotated = await _rotateWithin(tx, target, recoveryKey: recoveryKey);
      await _commitSpace(tx, target, rotated.state, newAuthor: rotated.author);
    }
  });

  Future<void> revokeRecovery(SpaceSession session) => _archive.access((
    tx,
  ) async {
    await _requireFresh(tx, session);
    if (session.slot == 0) throw VaultException('公开空间没有恢复授权');
    if (session._state.recoveryKey == null) return;
    final rotated = await _rotateWithin(tx, session);
    await _commitSpace(tx, session, rotated.state, newAuthor: rotated.author);
  });

  Future<void> resetWithRecovery({
    required SpaceSession source,
    required String archiveId,
    required int slot,
    required String target,
    required List<int> recoveryKey,
    required String newPassword,
    required void Function() ensureCurrent,
  }) => _archive.access((tx) async {
    ensureCurrent();
    CredentialInput.password(newPassword, creating: true);
    if (slot < 1 ||
        slot >= spaceSlots ||
        slot == source.slot ||
        source.slot == 0) {
      throw VaultException('恢复空间无效');
    }
    await _requireFresh(tx, source);
    final table = await tx.read(0, layout.tableBytes);
    final id = table.sublist(0, 16);
    if (_b64(id) != archiveId) throw VaultException('恢复档案不匹配');
    final context = _spaceContext(slot, id);
    final offset = _spaceOffset(slot);
    SpaceMetadata? state;
    SpaceMetadata? next;
    Uint8List? key;
    Uint8List? private;
    SpaceSession? recovered;
    try {
      state = SpaceMetadata.fromJson(
        await _crypto.openSpaceWithRecovery(
          table.sublist(offset, offset + spaceBytes),
          recoveryKey,
          context,
        ),
        layout,
        slot,
      );
      if (state.identity != target) throw VaultException('恢复目标不匹配');
      private = state.privateKey.copyBytes();
      if (!await _crypto.validPair(private, state.publicKey)) {
        throw VaultException('空间密钥不匹配');
      }
      key = await _crypto.derive(newPassword, id, ensureCurrent: ensureCurrent);
      await _rejectCreationPassword(table, newPassword, ensureCurrent);
      final locator = await _crypto.tag(key);
      for (var index = 0; index < spaceSlots; index++) {
        final start = _spaceOffset(index);
        if (sameBytes(locator, table.sublist(start, start + _tagSize))) {
          throw VaultException('请设置不同于现有空间的全新密码');
        }
      }
      await _validateHistory(state);
      recovered = SpaceSession._(
        this,
        slot,
        Uint8List(32),
        state,
        Uint8List.fromList(table.sublist(offset, offset + spaceBytes)),
        await _crypto.authorCode(private),
        context,
      );
      ensureCurrent();
      next = (await _rotateWithin(tx, recovered)).state;
      final image = await _crypto.sealSpace(next.toJson(), key, context);
      ensureCurrent();
      await _requireFresh(tx, source);
      tx.patch(offset, image);
      await tx.commit(ensureCurrent: ensureCurrent);
    } finally {
      private?.fillRange(0, private.length, 0);
      key?.fillRange(0, key.length, 0);
      next?.dispose();
      state?.dispose();
      recovered?.dispose();
    }
  });

  Future<void> changePassword(SpaceSession session, String newPassword) =>
      _archive.access((tx) async {
        await _requireFresh(tx, session);
        if (session.slot == 0) throw VaultException('免密码日常空间不能设置非空密码');
        CredentialInput.password(newPassword, creating: true);
        final bytes = await tx.read(0, layout.tableBytes);
        final newKey = await _crypto.derive(
          newPassword,
          bytes.sublist(0, 16),
          ensureCurrent: session._requireActive,
        );
        try {
          final tag = await _crypto.tag(newKey);
          for (var i = 0; i < spaceSlots; i++) {
            if (i == session.slot) continue;
            final offset = _spaceOffset(i);
            if (sameBytes(tag, bytes.sublist(offset, offset + _tagSize))) {
              throw VaultException('该密码已被一个空间使用；请设置独立密码');
            }
          }
          if (sameBytes(newKey, session._key)) {
            throw VaultException('新密码应与当前密码不同');
          }
          await _rejectCreationPassword(
            bytes,
            newPassword,
            session._requireActive,
          );
          final rotated = await _rotateWithin(tx, session);
          await _commitSpace(
            tx,
            session,
            rotated.state,
            newKey: newKey,
            newAuthor: rotated.author,
          );
        } finally {
          newKey.fillRange(0, newKey.length, 0);
        }
      });

  Future<void> _validateHistory(SpaceMetadata state) async {
    for (final entry in state.previousKeys.entries) {
      final key = entry.value.copyBytes();
      try {
        if (!await _crypto.validPair(key, entry.key)) {
          throw VaultException('历史接收密钥配对无效');
        }
      } finally {
        key.fillRange(0, key.length, 0);
      }
    }
  }

  Future<void> _rejectCreationPassword(
    Uint8List table,
    String password,
    void Function() ensureCurrent,
  ) async {
    final root = await _crypto.creationRoot(
      password,
      table.sublist(0, 16),
      ensureCurrent: ensureCurrent,
    );
    try {
      for (var slot = 1; slot < spaceSlots; slot++) {
        ensureCurrent();
        if (await _unusedReservation(table, root, slot)) {
          throw VaultException('空间密码不能与创建口令相同');
        }
      }
    } finally {
      root.fillRange(0, root.length, 0);
    }
  }

  /// Rebuild all still-owned records under a fresh recipient/author identity,
  /// fresh content keys and fresh per-record signing seeds in one transaction.
  Future<void> rotateKeys(SpaceSession session) => _archive.access((tx) async {
    final rotated = await _rotateWithin(tx, session);
    await _commitSpace(tx, session, rotated.state, newAuthor: rotated.author);
  });

  Future<({SpaceMetadata state, String author})> _rotateWithin(
    ArchiveTransaction tx,
    SpaceSession session, {
    List<int>? recoveryKey,
  }) async {
    await _requireFresh(tx, session);
    if (session.slot == 0) throw VaultException('公开空间不能轮换私密身份');
    final state = session._state;
    // Retain only keys still needed by authenticated received records. Empty
    // rotations must not accumulate history or eventually block recovery.
    final readable = await _readWithin(tx, session, documents: false);
    final history = {
      for (final entry in state.previousKeys.entries)
        if (readable.usedRecipientCodes.contains(entry.key))
          entry.key: entry.value,
      if (readable.usedRecipientCodes.contains(state.publicKey))
        state.publicKey: state.privateKey,
    };
    if (history.length > SpaceMetadata.maxPreviousKeys) {
      throw VaultException('仍在使用的历史接收密钥超过 16 组，请先处理旧共享记录并清除历史接收密钥');
    }
    final contents = {
      for (final record in readable.records)
        if (state.managed.containsKey(record.index))
          record.index: record.content,
    };
    if (contents.length != state.managed.length) {
      throw VaultException('自有记录缺失，不能轮换密钥');
    }
    final fresh = await _newState(session.slot, state.name);
    final private = fresh.privateKey.copyBytes();
    final managed = <int, ManagedRecord>{};
    try {
      final author = await _crypto.authorCode(private);
      // Different documents may have different recipient sets. Preserve each
      // external grant, replacing all known identities of this space. Keeping
      // an old self code as an extra recipient would defeat key revocation.
      final selfCodes = {state.publicKey, ...state.previousKeys.keys};
      for (final entry in state.managed.entries) {
        session._requireActive();
        final codes = entry.value.codes
            .map((code) => selfCodes.contains(code) ? fresh.publicKey : code)
            .toSet()
            .toList();
        final request = RecordWriteRequest(
          recordBytes: recordBytes,
          memoryPower: memoryPower,
          indices: [entry.key],
          contents: [contents[entry.key]!],
          recipients: codes,
          erased: [],
          authorPrivate: Uint8List.fromList(private),
        );
        PreparedRecords? prepared;
        try {
          prepared = await sealRecords(request);
          session._requireActive();
          final patch = prepared.records.single;
          if (patch.index != entry.key || patch.signingSeed == null) {
            throw VaultException('密钥轮换准备失败');
          }
          tx.patch(_recordOffset(patch.index), patch.bytes);
          managed[patch.index] = ManagedRecord(codes, patch.signingSeed!);
        } finally {
          request.dispose();
          prepared?.dispose();
        }
      }
      return (
        state: state.copyWith(
          replacementPrivateKey: private,
          replacementPublicKey: fresh.publicKey,
          previousKeys: history,
          managed: managed,
          clearRecovery: recoveryKey == null,
          recoveryKey: recoveryKey,
        ),
        author: author,
      );
    } finally {
      private.fillRange(0, private.length, 0);
      fresh.dispose();
      for (final record in managed.values) {
        record.dispose();
      }
    }
  }

  Future<void> forgetHistoricalKeys(SpaceSession session) => _archive.access((
    tx,
  ) async {
    await _requireFresh(tx, session);
    if (session.slot == 0) throw VaultException('公开空间没有历史接收密钥');
    await _commitSpace(tx, session, session._state.copyWith(previousKeys: {}));
    if (!session._disposed) session._unreadable.replace({});
  });

  List<RecordRecipient> _privatePairs(SpaceSession session) {
    _requireSession(session);
    final pairs = <RecordRecipient>[];
    try {
      final keys = {
        session.shareCode: session._state.privateKey,
        ...session._state.previousKeys,
      };
      for (final entry in keys.entries) {
        final private = entry.value.copyBytes();
        try {
          pairs.add(RecordRecipient(private, entry.key));
        } finally {
          private.fillRange(0, private.length, 0);
        }
      }
      return pairs;
    } catch (_) {
      for (final pair in pairs) {
        pair.dispose();
      }
      rethrow;
    }
  }

  List<String> _codes(
    SpaceSession session,
    List<String> others, {
    required bool includeSelf,
  }) {
    final codes = <String>{if (includeSelf) session.shareCode, ...others};
    if (codes.isEmpty || codes.length > envelopeCount) {
      throw VaultException('每篇记录需授权 1～$envelopeCount 个空间');
    }
    for (final code in codes) {
      try {
        decodeFixed(code, 32);
      } catch (_) {
        throw VaultException('共享码无效');
      }
    }
    return codes.toList();
  }

  Future<int> createRecord(
    SpaceSession manager,
    Map<String, dynamic> content, {
    List<String> otherShareCodes = const [],
    bool includeSelf = true,
  }) async {
    _requireSession(manager);
    final codes = _codes(manager, otherShareCodes, includeSelf: includeSelf);
    return (await replaceRecords(manager, [], [
      content,
    ], recipients: codes)).single;
  }

  Future<void> updateRecord(
    SpaceSession session,
    int index,
    Map<String, dynamic> content,
  ) async {
    await replaceRecords(session, [index], [content]);
  }

  Future<void> deleteRecord(SpaceSession session, int index) async {
    await replaceRecords(session, [index], []);
  }

  Future<void> setRecordAccess(
    SpaceSession session,
    int index, {
    List<String> otherShareCodes = const [],
    bool includeSelf = true,
  }) {
    _requireSession(session);
    final codes = _codes(session, otherShareCodes, includeSelf: includeSelf);
    return _archive.access((tx) async {
      await _requireFresh(tx, session);
      final content = await _ownedRecord(tx, session, index);
      await _replaceRecords(tx, session, [index], [content], recipients: codes);
    });
  }

  Future<List<DeniableRecord>> listRecords(SpaceSession session) async =>
      (await _readRecords(session, documents: false)).records;

  Future<RecordSnapshot> readSnapshot(SpaceSession session) async =>
      (await _readRecords(session, documents: true)).snapshot!;

  Future<RecordReadResult> _readRecords(
    SpaceSession session, {
    required bool documents,
  }) => _archive.access((tx) => _readWithin(tx, session, documents: documents));

  Future<RecordReadResult> _readWithin(
    ArchiveTransaction tx,
    SpaceSession session, {
    required bool documents,
    List<int>? selected,
  }) async {
    _requireSession(session);
    final state = session._state;
    final selection = selected?.toSet();
    final request = RecordReadRequest(
      path: tx.file.path,
      layout: layout,
      memoryPower: memoryPower,
      slot: session.slot,
      archiveId: session._context.archiveId,
      slotImage: Uint8List.fromList(session._slotImage),
      privateKey: state.privateKey.copyBytes(),
      previousKeys: state.previousKeys.map(
        (code, key) => MapEntry(code, key.copyBytes()),
      ),
      shareCode: state.publicKey,
      authorCode: session._authorCode,
      ownedSeeds: {
        for (final entry in state.managed.entries)
          if (selection == null || selection.contains(entry.key))
            entry.key: entry.value.signingSeed.copyBytes(),
      },
      unreadable: selection == null ? session._unreadable.snapshot() : const {},
      trustedAuthors: state.trustedAuthors.toSet(),
      verifyDocuments: documents,
      selected: selected,
      receipts: documents ? state.receipts : const {},
    );
    RecordReadJob? job;
    RecordReadResult? result;
    var accepted = false;
    try {
      job = startRead(request);
      session._reading = job;
      if (session._disposed) job.cancel();
      // The worker authenticates the captured space image on its own file
      // handle. Keep this archive lock until that handle is closed.
      result = await job.result;
      await _requireFresh(tx, session);
      if (selection == null) session._unreadable.replace(result.unreadable);
      accepted = true;
      return result;
    } finally {
      if (identical(session._reading, job)) session._reading = null;
      if (!accepted) result?.discard();
      request.dispose();
    }
  }
}

class SpaceSession {
  SpaceSession._(
    this.store,
    this.slot,
    this._key,
    this._metadata,
    this._slotImage,
    this._authorCode,
    this._context,
  );
  final DeniableStore store;
  late final _unreadable = UnreadableRecords(store.recordSlots);
  final int slot;
  final Uint8List _key;
  SpaceMetadata? _metadata;
  Uint8List _slotImage;
  String _authorCode;
  final SpaceContext _context;
  bool _disposed = false;
  RecordReadJob? _reading;
  SpaceMetadata get _state {
    _requireActive();
    return _metadata!;
  }

  String get name => _state.name;
  int get idleMinutes => _state.idleMinutes;
  String get shareCode => _state.publicKey;
  String get recoveryIdentity => _state.identity;
  int get remainingRecordCapacity => _state.recordPool.length;
  bool canManage(int index) => _state.managed.containsKey(index);
  List<String> recipients(int index) =>
      _state.managed[index]?.codes ?? const [];
  void _requireActive() {
    if (_disposed) throw VaultException('会话已经关闭');
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    try {
      _reading?.cancel();
    } finally {
      _unreadable.dispose();
      _key.fillRange(0, _key.length, 0);
      _slotImage.fillRange(0, _slotImage.length, 0);
      _metadata?.dispose();
      _metadata = null;
    }
  }
}
