import 'dart:convert';

import 'package:app/core/diary_entry.dart';
import 'package:app/core/image_processing.dart';
import 'package:app/platform/image_raster.dart';
import 'package:app/ui/widgets/diary_image_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'image_ui_test.dart' show drive, finishImages;
import 'support/image_fixtures.dart';

DiaryImage photo(int width, int height) => DiaryImage(
  id: 'layout',
  mimeType: 'image/png',
  data: base64Encode(pngFixture(width: width, height: height)),
);
RawImage painted(WidgetTester tester) =>
    tester.widget<RawImage>(find.byType(RawImage).first);
Widget host(Widget child, {double ratio = 1}) => MaterialApp(
  home: MediaQuery(
    data: MediaQueryData(devicePixelRatio: ratio),
    child: Scaffold(
      body: Align(alignment: Alignment.topLeft, child: child),
    ),
  ),
);

void main() {
  testWidgets(
    'editor ListTile preview requests physical height while preserving layout',
    (tester) async {
      final source = photo(1024, 512);
      await tester.pumpWidget(
        host(
          SizedBox(
            width: 400,
            child: ListTile(
              title: DiaryImageView(photo: source, height: 120),
              trailing: const Icon(Icons.delete),
            ),
          ),
          ratio: 2,
        ),
      );
      await drive(tester, () => find.byType(RawImage).evaluate().isNotEmpty);
      expect(
        (painted(tester).image!.width, painted(tester).image!.height),
        (512, 256),
      );
      expect(tester.getSize(find.byType(DiaryImageView)).height, 120);
      expect(tester.getSize(find.byType(RawImage)), const Size(240, 120));
      expect(tester.takeException(), isNull);
      await finishImages(tester);
    },
  );

  testWidgets(
    'window size and DPR changes upgrade resolution and shrinking reuses it',
    (tester) async {
      final source = photo(1024, 512);
      Widget view(double width, double ratio) => host(
        SizedBox(
          width: width,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [DiaryImageView(photo: source)],
          ),
        ),
        ratio: ratio,
      );
      await tester.pumpWidget(view(192, 1));
      await drive(tester, () => find.byType(RawImage).evaluate().isNotEmpty);
      final first = painted(tester).image!;
      expect(first.width, 192);
      expect(tester.getSize(find.byType(DiaryImageView)), const Size(192, 96));
      await tester.pumpWidget(view(192, 2));
      expect(identical(painted(tester).image, first), isTrue);
      await drive(tester, () => painted(tester).image!.width == 384);
      final second = painted(tester).image!;
      expect(first.debugDisposed, isTrue);
      await tester.pumpWidget(view(128, 1));
      expect(identical(painted(tester).image, second), isTrue);
      expect(tester.getSize(find.byType(DiaryImageView)), const Size(128, 64));
      await tester.pumpWidget(view(320, 2));
      await drive(tester, () => painted(tester).image!.width == 640);
      expect(second.debugDisposed, isTrue);
      expect(tester.takeException(), isNull);
      await finishImages(tester);
    },
  );

  for (final spec in [(333, 700, null), (1, 2048, 120.0), (2048, 3, 120.0)]) {
    testWidgets(
      'preview layout equals full RawImage for ${spec.$1}x${spec.$2}',
      (tester) async {
        final source = photo(spec.$1, spec.$2);
        final original = await tester.runAsync(
          () => createImageRaster(
            decodeStoredPixels(base64Decode(source.data), source.mimeType),
            () => true,
          ),
        );
        const referenceKey = ValueKey('full reference');
        await tester.pumpWidget(
          host(
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 150,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [DiaryImageView(photo: source, height: spec.$3)],
                  ),
                ),
                SizedBox(
                  width: 150,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      RawImage(
                        key: referenceKey,
                        image: original,
                        height: spec.$3,
                        fit: BoxFit.contain,
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
        await drive(tester, () => find.byType(RawImage).evaluate().length == 2);
        expect(
          tester.getSize(find.byType(DiaryImageView)),
          tester.getSize(find.byKey(referenceKey)),
        );
        final outer = tester.getSize(find.byType(DiaryImageView));
        final expectedContent = applyBoxFit(
          BoxFit.contain,
          Size(spec.$1.toDouble(), spec.$2.toDouble()),
          outer,
        ).destination;
        expect(tester.getSize(find.byType(RawImage).first), expectedContent);
        expect(tester.takeException(), isNull);
        await finishImages(tester);
        original!.dispose();
      },
    );
  }

  testWidgets(
    'parent tight height overrides requested preview height as before',
    (tester) async {
      await tester.pumpWidget(
        host(
          SizedBox(
            width: 300,
            height: 80,
            child: DiaryImageView(photo: photo(1024, 512), height: 120),
          ),
        ),
      );
      await drive(tester, () => find.byType(RawImage).evaluate().isNotEmpty);
      expect(tester.getSize(find.byType(DiaryImageView)), const Size(300, 80));
      expect(tester.getSize(find.byType(RawImage)), const Size(160, 80));
      expect(painted(tester).image!.width, 256);
      expect(tester.takeException(), isNull);
      await finishImages(tester);
    },
  );
}
