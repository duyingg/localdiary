import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import '../core/diary_entry.dart';
import '../core/image_jobs.dart';
import '../core/image_preview.dart';
import '../platform/image_raster.dart';

enum ImageDisplayPhase { loading, ready, failed, disposed }

/// Owns one view's worker and native image. Completed jobs and their RGBA
/// futures are released after handoff, rather than retained beside the raster.
class DiaryImageController extends ChangeNotifier {
  DiaryImageController({
    required DiaryImage photo,
    ImageDecodeSize size = ImageDecodeSize.full,
    ImageJobs? jobs,
    this.rasterize = createImageRaster,
  }) : _jobs = jobs ?? ImageJobs.shared {
    show(photo, size: size);
  }

  final ImageJobs _jobs;
  final ImageRasterizer rasterize;
  DiaryImage? _photo;
  ImageJob? _job;
  ui.Image? _image;
  ImageDecodeSize _requested = ImageDecodeSize.full;
  int _sourceWidth = 0, _sourceHeight = 0;
  var _generation = 0;
  var _phase = ImageDisplayPhase.loading;

  ImageDisplayPhase get phase => _phase;
  // Borrowed for painting only. Disposal belongs to this controller.
  ui.Image? get image => _image;
  int get sourceWidth => _sourceWidth;
  int get sourceHeight => _sourceHeight;
  bool _current(int generation) =>
      phase != ImageDisplayPhase.disposed && generation == _generation;

  void show(DiaryImage photo, {ImageDecodeSize size = ImageDecodeSize.full}) {
    if (phase == ImageDisplayPhase.disposed) return;
    final same =
        _photo?.data == photo.data && _photo?.mimeType == photo.mimeType;
    if (same) {
      if (_image case final image?) {
        final needed = size.fit(sourceWidth, sourceHeight);
        if (image.width >= needed.width && image.height >= needed.height) {
          _requested = size;
          if (phase != ImageDisplayPhase.ready) {
            _generation++;
            _job?.cancel();
            _job = null;
            _phase = ImageDisplayPhase.ready;
            notifyListeners();
          }
          return;
        }
      }
      if (_requested == size ||
          (phase == ImageDisplayPhase.loading && _requested.covers(size))) {
        return;
      }
    }
    _photo = photo;
    _requested = size;
    final generation = ++_generation;
    _job?.cancel();
    _job = null;
    // Keep the same photo visible while upgrading its resolution. Changing
    // photo content immediately removes the previous private pixels.
    if (!same) {
      _image?.dispose();
      _image = null;
      _sourceWidth = _sourceHeight = 0;
    }
    _phase = ImageDisplayPhase.loading;
    notifyListeners();
    unawaited(_load(photo, size, generation));
  }

  Future<void> _load(
    DiaryImage photo,
    ImageDecodeSize size,
    int generation,
  ) async {
    if (!_current(generation)) return;
    ImageJob? job;
    try {
      job = _job = _jobs.decode(photo.data, photo.mimeType, size: size);
      final pixels = await job.result;
      if (identical(_job, job)) _job = null;
      if (!_current(generation)) return;
      final raster = await rasterize(pixels, () => _current(generation));
      if (!_current(generation)) {
        raster?.dispose();
        return;
      }
      if (raster != null) {
        _image?.dispose();
        _image = raster;
        _sourceWidth = pixels.sourceWidth;
        _sourceHeight = pixels.sourceHeight;
      }
      _phase = raster == null
          ? ImageDisplayPhase.failed
          : ImageDisplayPhase.ready;
      notifyListeners();
    } catch (_) {
      if (_current(generation)) {
        _phase = ImageDisplayPhase.failed;
        notifyListeners();
      }
    } finally {
      if (identical(_job, job)) _job = null;
    }
  }

  @override
  void dispose() {
    _generation++;
    _phase = ImageDisplayPhase.disposed;
    _job?.cancel();
    _job = null;
    _photo = null;
    _image?.dispose();
    _image = null;
    super.dispose();
  }
}
