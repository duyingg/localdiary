import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:app/core/diary_entry.dart';
import 'package:app/core/image_jobs.dart';
import 'package:app/core/image_preview.dart';
import 'package:app/platform/image_raster.dart';
import 'package:app/ui/diary_image_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'diary_image_controller_test.dart' show settled;
import 'support/image_fixtures.dart';

DiaryImage sample({int width = 512}) => DiaryImage(
  id: 'preview',
  mimeType: 'image/png',
  data: base64Encode(pngFixture(width: width, height: 256)),
);

DiaryImageController display(
  DiaryImage source, {
  ImageRasterizer rasterize = createImageRaster,
  int side = 128,
}) {
  final jobs = ImageJobs();
  final controller = DiaryImageController(
    photo: source,
    size: ImageDecodeSize(side, side),
    jobs: jobs,
    rasterize: rasterize,
  );
  addTearDown(() async {
    controller.dispose();
    await jobs.settle();
  });
  return controller;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'preview retains source size and adequate raster survives smaller requests',
    () async {
      var conversions = 0;
      final source = sample();
      final controller = display(
        source,
        rasterize: (pixels, current) {
          conversions++;
          return createImageRaster(pixels, current);
        },
      );
      await settled(controller);
      final first = controller.image!;
      expect((first.width, first.height), (128, 64));
      expect((controller.sourceWidth, controller.sourceHeight), (512, 256));
      controller.show(source, size: ImageDecodeSize(64, 64));
      controller.show(source, size: ImageDecodeSize(128, 128));
      expect(identical(first, controller.image), isTrue);
      expect(conversions, 1);
    },
  );

  test(
    'larger request keeps visible preview then releases it after replacement',
    () async {
      final source = sample();
      final controller = display(source);
      await settled(controller);
      final first = controller.image!;
      controller.show(source, size: ImageDecodeSize(320, 320));
      expect(controller.phase, ImageDisplayPhase.loading);
      expect(identical(first, controller.image), isTrue);
      expect(first.debugDisposed, isFalse);
      await settled(controller);
      expect((controller.image!.width, controller.image!.height), (320, 160));
      expect(first.debugDisposed, isTrue);
      controller.show(sample(width: 400), size: ImageDecodeSize(128, 128));
      expect(controller.image, isNull);
      expect((controller.sourceWidth, controller.sourceHeight), (0, 0));
      await settled(controller);
    },
  );

  test(
    'in flight larger preview satisfies smaller demand without restarting',
    () async {
      final source = sample();
      final entered = Completer<void>();
      final proceed = Completer<void>();
      var conversions = 0;
      final controller = display(
        source,
        side: 320,
        rasterize: (pixels, current) async {
          conversions++;
          entered.complete();
          await proceed.future;
          return createImageRaster(pixels, current);
        },
      );
      await entered.future;
      controller.show(source, size: ImageDecodeSize(192, 192));
      proceed.complete();
      await settled(controller);
      expect(controller.image!.width, 320);
      expect(conversions, 1);
    },
  );

  test('shrinking to existing raster invalidates late upgrade and disposes its image', () async {
    final source = sample();
    final entered = Completer<void>();
    final late = Completer<ui.Image?>();
    ui.Image? upgrade;
    var conversions = 0;
    final controller = display(
      source,
      rasterize: (pixels, current) async {
        if (++conversions == 1) return createImageRaster(pixels, current);
        upgrade = await createImageRaster(pixels, () => true);
        entered.complete();
        return late.future;
      },
    );
    await settled(controller);
    final first = controller.image!;
    controller.show(source, size: ImageDecodeSize(320, 320));
    await entered.future;
    controller.show(source, size: ImageDecodeSize(64, 64));
    expect(controller.phase, ImageDisplayPhase.ready);
    late.complete(upgrade);
    await Future<void>.delayed(Duration.zero);
    expect(upgrade!.debugDisposed, isTrue);
    expect(identical(first, controller.image), isTrue);
    expect(first.debugDisposed, isFalse);
  });

  test('failed resolution upgrade keeps valid photo and can recover at another size', () async {
    final source = sample();
    var conversions = 0;
    final controller = display(
      source,
      rasterize: (pixels, current) {
        if (++conversions == 2) throw StateError('native allocation failed');
        return createImageRaster(pixels, current);
      },
    );
    await settled(controller);
    final first = controller.image!;
    controller.show(source, size: ImageDecodeSize(256, 256));
    await settled(controller);
    expect(controller.phase, ImageDisplayPhase.failed);
    expect(identical(first, controller.image), isTrue);
    expect(first.debugDisposed, isFalse);
    controller.show(source, size: ImageDecodeSize(320, 320));
    await settled(controller);
    expect(controller.phase, ImageDisplayPhase.ready);
    expect(controller.image!.width, 320);
    expect(first.debugDisposed, isTrue);
  });
}
