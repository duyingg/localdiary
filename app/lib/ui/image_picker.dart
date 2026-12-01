import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

import '../core/image_envelope.dart';
import 'file_inputs.dart';

Future<Uint8List?> pickImageFile() async {
  final selected = await FilePicker.pickFile(
    dialogTitle: '选择图片',
    type: FileType.image,
  );
  return selected == null
      ? null
      : readPrivateFile(selected, maxBytes: ImageLimits.inputBytes);
}
