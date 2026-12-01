import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

/// Exercises the same stream boundary without a native picker or byte shortcut.
final class StreamSelection extends PlatformFile {
  StreamSelection(this.stream, {this.size});
  factory StreamSelection.file(File file) =>
      StreamSelection(() => file.openRead().map(Uint8List.fromList));
  final Stream<Uint8List> Function() stream;
  final int? size;
  @override
  String get name => 'test.backup';
  @override
  Uri get uri => Uri.parse('test:selection');
  @override
  Never get xFile => throw StateError('not a native selection');
  @override
  int? lengthSync() => size;
  @override
  Future<int?> length() async => size;
  @override
  Future<Uint8List> readAsBytes() async => throw StateError('must stream');
  @override
  Stream<Uint8List> readAsByteStream() => stream();
}
