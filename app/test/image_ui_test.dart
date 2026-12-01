import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:app/core/diary_entry.dart';
import 'package:app/core/image_jobs.dart';
import 'package:app/ui/entry_editor.dart';
import 'package:app/ui/widgets/diary_image_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/image_fixtures.dart';

Future<void> drive(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 150; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    if (ready()) return;
  }
  fail('image workflow did not settle');
}

// The shared queue retains a slot until its actual isolate exits. Flush real
// I/O and this test's microtasks before its FakeAsync zone is torn down.
Future<void> finishImages(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  var released = false;
  final closing = ImageJobs.shared.settle().then((_) => released = true);
  await drive(tester, () => released);
  await closing;
}

Future<EntryEditorState> openEditor(
  WidgetTester tester, {
  required Completer<Uint8List?> picker,
  required List<DiaryEntry> writes,
  required List<bool> leases,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => Navigator.push<void>(
              context,
              MaterialPageRoute(
                builder: (_) => EntryEditor(
                  initial: null,
                  id: 'image-editor',
                  imagePicker: () => picker.future,
                  onFilePickerChanged: (active) async {
                    leases.add(active);
                  },
                  onAutosave: (entry) async {
                    writes.add(entry);
                  },
                ),
              ),
            ),
            child: const Text('打开编辑器'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开编辑器'));
  await tester.pumpAndSettle();
  await tester.scrollUntilVisible(
    find.text('更多选项'),
    250,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.tap(find.text('更多选项'));
  await tester.pumpAndSettle();
  await tester.scrollUntilVisible(
    find.text('添加图片').hitTestable(),
    250,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text('添加图片'));
  await tester.pump();
  expect(leases, [true]);
  return tester.state<EntryEditorState>(find.byType(EntryEditor));
}

void main() {
  testWidgets(
    'normal close waits for selection and saves its processed image',
    (tester) async {
      final picker = Completer<Uint8List?>();
      final writes = <DiaryEntry>[];
      final leases = <bool>[];
      final editor = await openEditor(
        tester,
        picker: picker,
        writes: writes,
        leases: leases,
      );
      var closed = false;
      final closing = editor.flushAndClose().then((_) => closed = true);
      await tester.pump();
      expect(closed, isFalse);
      expect(writes, isEmpty);
      picker.complete(pngFixture());
      await drive(tester, () => closed);
      await closing;
      await tester.pumpAndSettle();
      expect(writes, hasLength(1));
      expect(writes.single.images.single.validate().width, 2);
      expect(leases, [true, false]);
      expect(find.text('打开编辑器'), findsOneWidget);
      await finishImages(tester);
    },
  );

  for (final normalFirst in [false, true]) {
    testWidgets(
      'forced close cancels picker even with normal close=$normalFirst',
      (tester) async {
        final picker = Completer<Uint8List?>();
        final writes = <DiaryEntry>[];
        final leases = <bool>[];
        final editor = await openEditor(
          tester,
          picker: picker,
          writes: writes,
          leases: leases,
        );
        editor.editor.title.text = '保留已输入正文';
        final normal = normalFirst ? editor.flushAndClose() : null;
        await tester.pump();
        final forced = editor.flushAndClose(force: true);
        await tester.pump();
        await forced;
        if (normal != null) await normal;
        await tester.pumpAndSettle();
        expect(writes, hasLength(1));
        expect(writes.single.title, '保留已输入正文');
        expect(writes.single.images, isEmpty);
        picker.complete(pngFixture());
        await tester.pump();
        expect(leases, [true, false]);
        expect(writes, hasLength(1));
        expect(tester.takeException(), isNull);
        await finishImages(tester);
      },
    );
  }

  testWidgets(
    'bad selected pixels keep normal close open with existing edits',
    (tester) async {
      final picker = Completer<Uint8List?>();
      final writes = <DiaryEntry>[];
      final leases = <bool>[];
      final editor = await openEditor(
        tester,
        picker: picker,
        writes: writes,
        leases: leases,
      );
      editor.editor.title.text = '仍然保留';
      var done = false;
      final closing = editor.flushAndClose().then((_) => done = true);
      picker.complete(Uint8List.fromList([1, 2, 3]));
      await drive(tester, () => done);
      await closing;
      expect(find.byType(EntryEditor), findsOneWidget);
      expect(editor.editor.title.text, '仍然保留');
      expect(editor.editor.images, isEmpty);
      expect(find.textContaining('保存失败'), findsOneWidget);
      await editor.flushAndClose();
      await tester.pumpAndSettle();
      expect(writes.last.title, '仍然保留');
      await finishImages(tester);
    },
  );

  testWidgets('disposing editor ignores late native selection', (tester) async {
    final picker = Completer<Uint8List?>();
    final writes = <DiaryEntry>[];
    final leases = <bool>[];
    await openEditor(tester, picker: picker, writes: writes, leases: leases);
    await tester.pumpWidget(const SizedBox.shrink());
    picker.complete(pngFixture());
    await tester.pump();
    expect(writes, isEmpty);
    expect(leases, [true, false]);
    expect(tester.takeException(), isNull);
    await finishImages(tester);
  });

  testWidgets(
    'view renders worker RGBA pixels without an encoded image provider',
    (tester) async {
      final photo = photoFixture();
      await tester.pumpWidget(MaterialApp(home: DiaryImageView(photo: photo)));
      await drive(tester, () => find.byType(RawImage).evaluate().isNotEmpty);
      final image = tester.widget<RawImage>(find.byType(RawImage)).image!;
      expect((image.width, image.height), (2, 3));
      final bytes = await tester.runAsync(
        () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
      );
      expect(bytes!.buffer.asUint8List().take(4), [0, 0, 255, 255]);
      expect(find.byType(Image), findsNothing);
      await tester.pumpWidget(MaterialApp(home: DiaryImageView(photo: photo)));
      expect(
        identical(tester.widget<RawImage>(find.byType(RawImage)).image, image),
        isTrue,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
      await finishImages(tester);
    },
  );

  testWidgets(
    'corrupt bounded pixels show placeholder and cannot replace new photo',
    (tester) async {
      final corrupted = pngFixture();
      // IHDR stays valid; corrupt the final IEND CRC, checked only by the worker.
      corrupted[corrupted.length - 1] ^= 1;
      final bad = DiaryImage(
        id: 'bad',
        mimeType: 'image/png',
        data: base64Encode(corrupted),
      );
      bad.validate();
      await tester.pumpWidget(MaterialApp(home: DiaryImageView(photo: bad)));
      await drive(tester, () => find.text('图片无法显示').evaluate().isNotEmpty);
      expect(find.byType(RawImage), findsNothing);
      await tester.pumpWidget(
        MaterialApp(home: DiaryImageView(photo: photoFixture())),
      );
      // Replace a second time before its worker replies; only the current pixels remain.
      final wide = DiaryImage(
        id: 'new',
        mimeType: 'image/png',
        data: base64Encode(pngFixture(width: 7)),
      );
      await tester.pumpWidget(MaterialApp(home: DiaryImageView(photo: wide)));
      await drive(tester, () => find.byType(RawImage).evaluate().isNotEmpty);
      expect(tester.widget<RawImage>(find.byType(RawImage)).image!.width, 7);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
      await finishImages(tester);
    },
  );
}
