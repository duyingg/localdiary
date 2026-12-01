import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import 'encoded_data.dart';

/// Per-login negative results only. No plaintext, content key, recipient list,
/// or persistent index is cached. Every lookup hashes the complete current
/// ciphertext; a byte change makes the normal authenticated read run again.
class UnreadableRecords {
  UnreadableRecords(this.slots, {Map<int, Uint8List> fingerprints = const {}}) {
    if (slots <= 0) throw ArgumentError.value(slots, 'slots');
    replace(fingerprints);
  }
  final int slots;
  final _hash = Sha256();
  final _fingerprints = <int, Uint8List>{};
  bool _closed = false;
  int get length => _fingerprints.length;

  /// Independent ciphertext digests for one background scan. No probes, cache
  /// owner, hash implementation or plaintext crosses the worker boundary.
  Map<int, Uint8List> snapshot() {
    if (_closed) throw StateError('record cache is closed');
    return {
      for (final entry in _fingerprints.entries)
        entry.key: Uint8List.fromList(entry.value),
    };
  }

  void replace(Map<int, Uint8List> fingerprints) {
    if (_closed) throw StateError('record cache is closed');
    final next = <int, Uint8List>{};
    for (final entry in fingerprints.entries) {
      if (entry.key < 0 || entry.key >= slots || entry.value.length != 32) {
        throw ArgumentError('invalid unreadable record fingerprint');
      }
      next[entry.key] = Uint8List.fromList(entry.value);
    }
    _fingerprints
      ..clear()
      ..addAll(next);
  }

  Future<UnreadableProbe> probe(int index, List<int> ciphertext) async {
    if (index < 0 || index >= slots) throw RangeError.index(index, this);
    if (_closed) throw StateError('record cache is closed');
    final digest = Uint8List.fromList((await _hash.hash(ciphertext)).bytes);
    final previous = _closed ? null : _fingerprints[index];
    return UnreadableProbe._(
      this,
      index,
      digest,
      previous != null && sameBytes(previous, digest),
    );
  }

  void remember(UnreadableProbe probe) {
    if (!identical(probe._owner, this)) {
      throw ArgumentError('foreign read probe');
    }
    if (!_closed) _fingerprints[probe.index] = probe._fingerprint;
  }

  void forget(int index) => _fingerprints.remove(index);
  void dispose() {
    _closed = true;
    _fingerprints.clear();
  }
}

class UnreadableProbe {
  const UnreadableProbe._(
    this._owner,
    this.index,
    this._fingerprint,
    this.matches,
  );
  final UnreadableRecords _owner;
  final int index;
  final Uint8List _fingerprint;
  final bool matches;
}
