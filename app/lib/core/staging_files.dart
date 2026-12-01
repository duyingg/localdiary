import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'file_guard.dart';

/// Reserved names are scoped to a single target, never arbitrary *.tmp files.
class StagingFiles {
  static final _random = Random.secure();
  static String token() =>
      base64UrlEncode(List.generate(12, (_) => _random.nextInt(256)));
  static File next(File target) =>
      File('${target.path}.sengmao-stage-v1-$pid-${token()}.tmp');

  static int? owner(File target, String name) {
    final pattern = RegExp(
      '^${RegExp.escape(target.uri.pathSegments.last)}'
      r'\.sengmao-stage-v1-([1-9][0-9]{0,9})-[A-Za-z0-9_-]{16}\.tmp$',
      caseSensitive: !Platform.isWindows,
    );
    final match = pattern.firstMatch(name);
    return match == null ? null : int.tryParse(match.group(1)!);
  }

  /// Caller holds target's FileGuard lock. Current-PID stages are conservatively
  /// retained, including other isolates and the uncommon case of PID reuse.
  static Future<void> recover(File target) async {
    try {
      await for (final entry in target.parent.list(followLinks: false)) {
        final creator = owner(target, entry.uri.pathSegments.last);
        if (creator == null || creator == pid) continue;
        try {
          await FileGuard.removeFile(target.parent, File(entry.path));
        } on FileSystemException {
          /* retry on a later access */
        }
      }
    } on FileSystemException {
      /* cleanup cannot prevent archive access */
    }
  }

  static Future<void> discard(File staged) async {
    try {
      await FileGuard.removeFile(staged.parent, staged);
    } on FileSystemException {
      /* retry after restart */
    }
  }
}
