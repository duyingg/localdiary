import 'dart:io';

import 'runtime_paths.dart';
import 'transfer_area.dart';

/// Owned transfer files and transaction sidecars share a leased directory.
Future<T> withTransferFile<T>(
  Directory dataDirectory,
  Future<T> Function(File file) action,
) async {
  return TransferArea(await RuntimePaths.tempRoot(dataDirectory))
      .withFile(action);
}

Future<void> recoverTransferFiles(Directory dataDirectory) async {
  try {
    await TransferArea(await RuntimePaths.tempRoot(dataDirectory)).recover();
  } on FileSystemException {
    /* housekeeping must not prevent startup */
  }
}
