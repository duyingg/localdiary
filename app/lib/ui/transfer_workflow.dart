import 'dart:io';

import 'package:file_picker/file_picker.dart';

import '../core/transfer_file.dart';
import '../core/visible_package_codec.dart';
import 'file_inputs.dart';
import 'interaction_scope.dart';

typedef RestoreCredentials = ({String backupPassword, String spacePassword});
typedef RestoreDialogs = ({
  Future<PlatformFile?> Function() select,
  Future<String?> Function() backupPassword,
  Future<bool> Function() confirm,
  Future<String?> Function() spacePassword,
});

/// A UI owner starts at most one transfer interaction. Invalidation detaches
/// it immediately, while an accepted filesystem command finishes on its own
/// storage/session lease. No operation borrows a later owner's session.
class TransferWorkflow {
  final _interactions = InteractionScope();
  bool get busy => _interactions.busy;
  void invalidate() => _interactions.invalidate();
  void dispose() => _interactions.dispose();

  Future<T?> run<T>({
    required bool Function() isCurrent,
    required Future<T?> Function(TransferOperation) action,
  }) => _interactions.run(
    isCurrent: isCurrent,
    action: (lease) => action(TransferOperation._(lease)),
  );
}

/// Dialog callbacks are supplied by the owning view; no Navigator, mutable
/// vault, password fields or current-session lookup lives in this workflow.
class TransferOperation {
  TransferOperation._(this._lease);
  final InteractionLease _lease;
  void ensureCurrent() => _lease.ensureCurrent();
  Future<T> _dialog<T>(Future<T> Function() request) => _lease.wait(request);

  Future<T?> restore<T>({
    required Directory directory,
    required int maxBytes,
    required RestoreDialogs dialogs,
    required Future<T> Function(File, RestoreCredentials) apply,
  }) async {
    final source = await _dialog(dialogs.select);
    if (source == null) return null;
    final password = await _dialog(dialogs.backupPassword);
    if (password == null || password.isEmpty) return null;
    if (!await _dialog(dialogs.confirm)) return null;
    final spacePassword = await _dialog(dialogs.spacePassword);
    if (spacePassword == null) return null;
    return _import(
      source,
      directory,
      maxBytes,
      (file) =>
          apply(file, (backupPassword: password, spacePassword: spacePassword)),
    );
  }

  Future<int?> importVisible({
    required Directory directory,
    required Future<PlatformFile?> Function() select,
    required Future<String?> Function() password,
    required Future<int> Function(File, String) apply,
  }) async {
    final source = await _dialog(select);
    if (source == null) return null;
    final secret = await _dialog(password);
    if (secret == null) return null;
    return _import(
      source,
      directory,
      VisiblePackageCodec.maxFileBytes,
      (file) => apply(file, secret),
    );
  }

  Future<T> _import<T>(
    PlatformFile source,
    Directory directory,
    int maxBytes,
    Future<T> Function(File) apply,
  ) => withTransferFile(directory, (file) async {
    ensureCurrent();
    await copyPrivateFile(
      source,
      file,
      maxBytes: maxBytes,
      ensureCurrent: ensureCurrent,
      cancelled: _lease.cancelled,
    );
    ensureCurrent();
    // Storage owns the commit boundary. Never turn its successful return into
    // cancellation merely because locking or reopening invalidated this UI.
    return apply(file);
  });

  Future<String?> export({
    required Directory directory,
    required Future<String?> Function() password,
    required Future<void> Function(File, String) encode,
    required Future<String?> Function(File, InteractionLease) save,
  }) async {
    final secret = await _dialog(password);
    if (secret == null || secret.isEmpty) return null;
    return withTransferFile(directory, (file) async {
      ensureCurrent();
      // Do not race a write against cancellation and delete its live staging
      // file. Wait for the encoder to release it before cleanup.
      await encode(file, secret);
      ensureCurrent();
      // Native save may combine selection and writing. A returned path is an
      // acknowledgement, even if the UI became stale during that operation.
      return save(file, _lease);
    });
  }
}
