import 'package:flutter/material.dart';

import '../../core/diary_entry.dart';
import '../../core/image_preview.dart';
import '../diary_image_controller.dart';

class DiaryImageView extends StatelessWidget {
  const DiaryImageView({super.key, required this.photo, this.height});
  final DiaryImage photo;
  final double? height;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final box = BoxConstraints.tightFor(height: height).enforce(constraints);
      final size = ImageDecodeSize.forDisplay(
        width: box.maxWidth,
        height: box.maxHeight,
        pixelRatio: MediaQuery.devicePixelRatioOf(context),
      );
      return _ImageContent(
        photo: photo,
        height: height,
        constraints: box,
        size: size,
      );
    },
  );
}

class _ImageContent extends StatefulWidget {
  const _ImageContent({
    required this.photo,
    required this.height,
    required this.constraints,
    required this.size,
  });
  final DiaryImage photo;
  final double? height;
  final BoxConstraints constraints;
  final ImageDecodeSize size;
  @override
  State<_ImageContent> createState() => _ImageContentState();
}

class _ImageContentState extends State<_ImageContent> {
  late final DiaryImageController _display;
  @override
  void initState() {
    super.initState();
    _display = DiaryImageController(photo: widget.photo, size: widget.size)
      ..addListener(_updated);
  }

  void _updated() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(_ImageContent oldWidget) {
    super.didUpdateWidget(oldWidget);
    _display.show(widget.photo, size: widget.size);
  }

  @override
  void dispose() {
    _display.removeListener(_updated);
    _display.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final image = _display.image;
    if (image != null) {
      final source = Size(
        _display.sourceWidth.toDouble(),
        _display.sourceHeight.toDouble(),
      );
      // Preserve the original RawImage layout and contain rectangle independently
      // of integer preview dimensions, including thin images and unbounded axes.
      final box = widget.constraints
          .constrainSizeAndAttemptToPreserveAspectRatio(source);
      final content = applyBoxFit(BoxFit.contain, source, box).destination;
      return SizedBox(
        width: box.width,
        height: box.height,
        child: Center(
          child: SizedBox(
            width: content.width,
            height: content.height,
            child: RawImage(image: image, fit: BoxFit.fill),
          ),
        ),
      );
    }
    return SizedBox(
      height: widget.height ?? 120,
      child: Center(
        child: _display.phase == ImageDisplayPhase.failed
            ? const Text('图片无法显示')
            : const SizedBox(
                width: 24,
                height: 24,
                child: CircularProgressIndicator(),
              ),
      ),
    );
  }
}
