import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:app/core/diary_entry.dart';
import 'package:app/core/image_jobs.dart';
import 'package:app/core/image_processing.dart';
import 'package:app/platform/image_raster.dart';
import 'package:app/ui/diary_image_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/image_fixtures.dart';

DiaryImage photo({int width = 2}) => DiaryImage(
  id: 'photo',
  mimeType: 'image/png',
  data: base64Encode(pngFixture(width: width)),
);

DiaryImageController create({
  DiaryImage? source,
  ImageJobs? jobs,
  ImageRasterizer rasterize = createImageRaster,
}) {
  final controller = DiaryImageController(
    photo: source ?? photo(),
    jobs: jobs,
    rasterize: rasterize,
  );
  addTearDown(() {
    if (controller.phase != ImageDisplayPhase.disposed) controller.dispose();
  });
  return controller;
}

Future<void> settled(DiaryImageController controller) async {
  if (controller.phase != ImageDisplayPhase.loading) return;
  final ready = Completer<void>();
  void changed() {
    if (controller.phase != ImageDisplayPhase.loading && !ready.isCompleted) {
      ready.complete();
    }
  }

  controller.addListener(changed);
  try {
    await ready.future.timeout(const Duration(seconds: 10));
  } finally {
    controller.removeListener(changed);
  }
}

Future<ui.Image> raster() async => (await createImageRaster(
  decodeStoredPixels(pngFixture(), 'image/png'),
  () => true,
))!;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('display owns its raster, reuses unchanged content and releases it on disposal', () async {
    var conversions = 0;
    final controller = create(
      rasterize: (pixels, current) {
        conversions++;
        return createImageRaster(pixels, current);
      },
    );
    await settled(controller);
    expect(controller.phase, ImageDisplayPhase.ready);
    final image = controller.image!;
    expect((image.width, image.height), (2, 3));
    final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    expect(bytes!.buffer.asUint8List().take(4), [0, 0, 255, 255]);
    controller.show(
      DiaryImage(id: 'different id', mimeType: 'image/png', data: photo().data),
    );
    expect(identical(controller.image, image), isTrue);
    expect(conversions, 1);
    controller.dispose();
    expect(image.debugDisposed, isTrue);
    expect(controller.image, isNull);
  });

  test(
    'replacement releases old raster before loading its successor',
    () async {
      final controller = create();
      await settled(controller);
      final first = controller.image!;
      controller.show(photo(width: 7));
      expect(first.debugDisposed, isTrue);
      expect(controller.image, isNull);
      expect(controller.phase, ImageDisplayPhase.loading);
      await settled(controller);
      expect(controller.image!.width, 7);
    },
  );

  test(
    'late native raster is disposed and cannot replace a newer image',
    () async {
      final entered = Completer<void>();
      final late = Completer<ui.Image?>();
      var calls = 0;
      final controller = create(
        rasterize: (pixels, current) {
          if (++calls == 1) {
            entered.complete();
            return late.future;
          }
          return createImageRaster(pixels, current);
        },
      );
      await entered.future;
      controller.show(photo(width: 7));
      await settled(controller);
      final current = controller.image!;
      final stale = await raster();
      late.complete(stale);
      await Future<void>.delayed(Duration.zero);
      expect(stale.debugDisposed, isTrue);
      expect(identical(controller.image, current), isTrue);
      expect(current.width, 7);
    },
  );

  test(
    'disposal invalidates native work and never publishes or notifies late',
    () async {
      final entered = Completer<void>();
      final late = Completer<ui.Image?>();
      final controller = create(
        rasterize: (_, current) {
          entered.complete();
          return late.future;
        },
      );
      var notices = 0;
      controller.addListener(() => notices++);
      await entered.future;
      controller.dispose();
      final stale = await raster();
      late.complete(stale);
      await Future<void>.delayed(Duration.zero);
      expect(stale.debugDisposed, isTrue);
      expect(notices, 0);
      controller.show(photo(width: 7));
      expect(controller.phase, ImageDisplayPhase.disposed);
      expect(controller.image, isNull);
    },
  );

  for (final kind in ['base64', 'mime', 'crc']) {
    test('$kind errors stay local and a valid replacement recovers', () async {
      final bytes = pngFixture();
      if (kind == 'crc') bytes[bytes.length - 1] ^= 1;
      final controller = create(
        source: DiaryImage(
          id: 'bad',
          mimeType: kind == 'mime' ? 'image/jpeg' : 'image/png',
          data: kind == 'base64'
              ? '%69${base64Encode(bytes).substring(1)}'
              : base64Encode(bytes),
        ),
      );
      await settled(controller);
      expect(controller.phase, ImageDisplayPhase.failed);
      expect(controller.image, isNull);
      controller.show(photo(width: 7));
      await settled(controller);
      expect(controller.phase, ImageDisplayPhase.ready);
      expect(controller.image!.width, 7);
    });
  }

  test(
    'cancelling one display leaves other owners on the shared queue intact',
    () async {
      final jobs = ImageJobs();
      final first = create(jobs: jobs);
      final second = create(source: photo(width: 7), jobs: jobs);
      first.dispose();
      await settled(second);
      expect(second.phase, ImageDisplayPhase.ready);
      expect(second.image!.width, 7);
      expect(first.image, isNull);
    },
  );

  test(
    'native failure does not retain a raster or poison later loading',
    () async {
      var calls = 0;
      final controller = create(
        rasterize: (pixels, current) async {
          if (++calls == 1) throw StateError('native allocation');
          return createImageRaster(pixels, current);
        },
      );
      await settled(controller);
      expect(controller.phase, ImageDisplayPhase.failed);
      expect(controller.image, isNull);
      controller.show(photo(width: 7));
      await settled(controller);
      expect(controller.phase, ImageDisplayPhase.ready);
      expect(controller.image!.width, 7);
    },
  );

  test(
    'native boundary rejects malformed planes before creating a codec',
    () async {
      for (final pixels in [
        SanitizedImage('image/png', Uint8List(4), 1, 1),
        SanitizedImage('raw/rgba', Uint8List(3), 1, 1),
        SanitizedImage('raw/rgba', Uint8List(0), 0, 1),
        SanitizedImage('raw/rgba', Uint8List(8196), 2049, 1),
      ]) {
        await expectLater(
          createImageRaster(pixels, () => true),
          throwsFormatException,
        );
      }
    },
  );

  test(
    'native conversion stops when cancelled at an asynchronous boundary',
    () async {
      final pixels = decodeStoredPixels(pngFixture(), 'image/png');
      expect(await createImageRaster(pixels, () => false), isNull);
      var checks = 0;
      expect(await createImageRaster(pixels, () => ++checks == 1), isNull);
      expect(checks, 2);
    },
  );
}
