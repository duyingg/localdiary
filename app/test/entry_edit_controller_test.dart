import 'dart:async';
import 'dart:typed_data';

import 'package:app/core/diary_entry.dart';
import 'package:app/core/vault_exception.dart';
import 'package:app/ui/entry_edit_controller.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/image_fixtures.dart';

DiaryEntry record({String body = 'body', String type = '日记'}) => DiaryEntry(
  id: 'entry',
  type: type,
  title: 'title',
  body: body,
  tags: 'tags',
  date: '2026-11-13T12:34:56.789Z',
  pinned: false,
);
EntryEditController create({
  DiaryEntry? initial,
  required Future<void> Function(DiaryEntry) save,
  Future<void> Function(bool)? picker,
  bool restoring = false,
  bool persisted = false,
}) {
  final editor = EntryEditController(
    id: 'entry',
    initial: initial,
    onSave: save,
    restoring: restoring,
    recoveryWasPersisted: persisted,
    onFilePickerChanged: picker,
    now: () => DateTime.utc(2026, 11, 13),
  );
  addTearDown(editor.dispose);
  return editor;
}

Future<void> turn() => Future<void>.delayed(Duration.zero);

void main() {
  test(
    'untouched new drafts finish once without writing empty records',
    () async {
      final writes = <DiaryEntry>[];
      final editor = create(save: (e) async => writes.add(e));
      final closing = editor.finish();
      expect(identical(closing, editor.finish()), isTrue);
      await closing;
      expect(writes, isEmpty);
      expect(editor.hasPersisted, isFalse);
      expect(editor.phase, EntryEditPhase.finished);
      editor.title.text = 'late';
      editor.setPinned(true);
      expect(editor.recoverySnapshot.title, isEmpty);
      expect(editor.pinned, isFalse);
    },
  );

  for (final persisted in [false, true]) {
    test(
      'restored draft persisted=$persisted saves without another edit',
      () async {
        final writes = <DiaryEntry>[];
        final editor = create(
          initial: record(),
          save: (e) async => writes.add(e),
          restoring: true,
          persisted: persisted,
        );
        expect(editor.hasPersisted, persisted);
        await editor.finish();
        expect(writes, hasLength(1));
        expect(writes.single.sameContent(record()), isTrue);
        expect(editor.hasPersisted, isTrue);
      },
    );
  }

  test(
    'selection composing and no-op metadata changes never dirty stored content',
    () async {
      final writes = <DiaryEntry>[];
      final editor = create(
        initial: record(),
        save: (e) async => writes.add(e),
      );
      editor.title.selection = const TextSelection.collapsed(offset: 2);
      editor.body.value = editor.body.value.copyWith(
        composing: const TextRange(start: 0, end: 2),
      );
      editor.setType('日记');
      editor.setMood('');
      editor.setPinned(false);
      editor.setCompleted(false);
      expect(
        editor.selectDate(DateTime(2026, 11, 13), expected: editor.date),
        isTrue,
      );
      editor.removeImage('missing');
      await editor.finish();
      expect(writes, isEmpty);
    },
  );

  test('normal close coalesces latest text while refusing new modal and image actions', () async {
    final gate = Completer<void>();
    final writes = <DiaryEntry>[];
    final editor = create(
      initial: record(),
      save: (e) async {
        writes.add(e);
        if (writes.length == 1) await gate.future;
      },
    );
    editor.title.text = 'first';
    final closing = editor.finish();
    await turn();
    expect(writes.single.title, 'first');
    editor.title.text = 'middle';
    editor.title.text = 'latest';
    editor.setPinned(true);
    editor.addImage(photoFixture());
    expect(editor.pinned, isFalse);
    expect(editor.images, isEmpty);
    gate.complete();
    await closing;
    expect(writes.map((e) => e.title), ['first', 'latest']);
    expect(editor.phase, EntryEditPhase.finished);
  });

  test('normal save failure keeps editable text and explicit retry saves the latest draft', () async {
    final writes = <DiaryEntry>[];
    final editor = create(
      initial: record(),
      save: (e) async {
        writes.add(e);
        if (writes.length == 1) throw StateError('disk');
      },
    );
    editor.title.text = 'failed';
    await expectLater(editor.finish(), throwsStateError);
    expect(editor.phase, EntryEditPhase.editing);
    expect(editor.privacyMasked, isFalse);
    editor.title.text = 'retry';
    await editor.finish();
    expect(writes.map((e) => e.title), ['failed', 'retry']);
  });

  test('forced lock upgrades the same close barrier and freezes every recovery field', () async {
    final gate = Completer<void>();
    final writes = <DiaryEntry>[];
    final editor = create(
      initial: record(),
      save: (e) async {
        writes.add(e);
        await gate.future;
      },
    );
    editor.title.text = 'accepted';
    final normal = editor.finish();
    await turn();
    final forced = editor.finish(force: true);
    expect(identical(normal, forced), isTrue);
    expect(editor.privacyMasked, isTrue);
    final before = editor.recoverySnapshot;
    editor.title.text = 'late';
    editor.body.text = 'late';
    editor.tags.text = 'late';
    editor.setType('备忘录');
    editor.setPinned(true);
    editor.setCompleted(true);
    editor.setMood('late');
    editor.addImage(photoFixture());
    editor.selectDate(DateTime(2027), expected: editor.date);
    expect(editor.recoverySnapshot.sameContent(before), isTrue);
    expect(editor.title.text, 'accepted');
    gate.complete();
    await forced;
    expect(editor.phase, EntryEditPhase.locked);
    expect(writes, hasLength(1));
  });

  test(
    'failed forced close remains masked and does not repeat its failed write',
    () async {
      var calls = 0;
      final editor = create(
        initial: record(),
        save: (_) async {
          calls++;
          throw VaultException('disk');
        },
      );
      editor.body.text = 'recover me';
      final first = editor.finish(force: true);
      await expectLater(first, throwsA(isA<VaultException>()));
      expect(editor.phase, EntryEditPhase.locked);
      expect(editor.privacyMasked, isTrue);
      editor.body.text = 'late';
      expect(editor.recoverySnapshot.body, 'recover me');
      expect(identical(first, editor.finish(force: true)), isTrue);
      await expectLater(editor.finish(), throwsA(isA<VaultException>()));
      expect(calls, 1);
    },
  );

  test(
    'checklist capabilities bind owner body and one accepted completion',
    () async {
      final writes = <DiaryEntry>[];
      final editor = create(
        initial: record(type: '备忘录', body: '- [ ] first\nnotes'),
        save: (e) async => writes.add(e),
      );
      final other = create(
        initial: record(type: '备忘录', body: '- [ ] first\nnotes'),
        save: (_) async {},
      );
      final input = editor.beginTask(0)!;
      expect(other.applyTask(input, 'foreign'), isFalse);
      expect(editor.applyTask(input, 'second'), isTrue);
      expect(editor.applyTask(input, 'third'), isFalse);
      final stale = editor.beginTask(0)!;
      final source = editor.body.text;
      editor.body.text = '- [ ] replacement\nnotes';
      expect(editor.applyTask(stale, 'lost'), isFalse);
      editor.toggleTask(0, source);
      editor.removeTask(0, source);
      expect(editor.body.text, '- [ ] replacement\nnotes');
      expect(editor.beginTask(1), isNull);
      editor.toggleTask(0, editor.body.text);
      expect(editor.body.text, startsWith('- [x] '));
      editor.removeTask(0, editor.body.text);
      final add = editor.beginTask()!;
      expect(editor.applyTask(add, ' new '), isTrue);
      await editor.finish();
      expect(writes.single.body, 'notes\n- [ ] new');
    },
  );

  test(
    'metadata edits preserve exact time and reject a stale date baseline',
    () async {
      final writes = <DiaryEntry>[];
      final editor = create(
        initial: record(),
        save: (e) async => writes.add(e),
      );
      final before = editor.date;
      editor.setType('便签');
      editor.setMood('平静');
      editor.setPinned(true);
      editor.setCompleted(true);
      expect(
        () => editor.setType('legacy-level'),
        throwsA(isA<VaultException>()),
      );
      expect(
        editor.selectDate(DateTime(2026, 12, 1), expected: before),
        isTrue,
      );
      expect(editor.selectDate(DateTime(2027), expected: before), isFalse);
      await editor.finish();
      expect(writes.single.date, '2026-12-01T12:34:56.789Z');
      expect(writes.single.pinned, isTrue);
      expect(writes.single.completed, isTrue);
      expect(writes.single.type, '便签');
      expect(writes.single.mood, '平静');
    },
  );

  test('image collections and snapshots stay immutable and enforce identity and count', () async {
    final writes = <DiaryEntry>[];
    final editor = create(save: (e) async => writes.add(e));
    final old = editor.images;
    editor.addImage(photoFixture(id: 'one'));
    final first = editor.recoverySnapshot;
    expect(old, isEmpty);
    expect(() => editor.images.clear(), throwsUnsupportedError);
    expect(
      () => editor.addImage(photoFixture(id: 'one')),
      throwsFormatException,
    );
    for (var i = 2; i <= 4; i++) {
      editor.addImage(photoFixture(id: '$i'));
    }
    expect(
      () => editor.addImage(photoFixture(id: 'five')),
      throwsFormatException,
    );
    editor.removeImage('one');
    await editor.finish();
    expect(first.images.single.id, 'one');
    expect(writes.single.images, hasLength(3));
  });

  test('normal close awaits native selection processing and balanced picker release', () async {
    final picker = Completer<Uint8List?>();
    final writes = <DiaryEntry>[];
    final leases = <bool>[];
    final editor = create(
      save: (e) async => writes.add(e),
      picker: (v) async => leases.add(v),
    );
    final selecting = editor.pickImage(() => picker.future);
    final closing = editor.finish();
    await turn();
    expect(writes, isEmpty);
    expect(editor.phase, EntryEditPhase.closing);
    editor.title.text = 'during selection';
    picker.complete(pngFixture());
    await selecting;
    await closing;
    expect(leases, [true, false]);
    expect(writes.single.images.single.validate().width, 2);
    expect(writes.single.title, 'during selection');
  });

  test(
    'forced close cancels an unresolved selection and ignores its late image',
    () async {
      final picker = Completer<Uint8List?>();
      final writes = <DiaryEntry>[];
      final leases = <bool>[];
      final editor = create(
        save: (e) async => writes.add(e),
        picker: (v) async => leases.add(v),
      );
      editor.title.text = 'saved text';
      final selecting = editor.pickImage(() => picker.future);
      await turn();
      final normal = editor.finish();
      final force = editor.finish(force: true);
      expect(identical(normal, force), isTrue);
      await force;
      await selecting;
      expect(writes.single.images, isEmpty);
      expect(leases, [true]);
      picker.complete(pngFixture());
      await turn();
      await turn();
      expect(leases, [true, false]);
      expect(editor.images, isEmpty);
      expect(writes, hasLength(1));
    },
  );

  test('lock during picker lease acquisition never launches its late native dialog', () async {
    final acquiring = Completer<void>();
    final leases = <bool>[];
    var opened = 0;
    final editor = create(
      initial: record(),
      save: (_) async {},
      picker: (active) async {
        leases.add(active);
        if (active) await acquiring.future;
      },
    );
    final selecting = editor.pickImage(() async {
      opened++;
      return pngFixture();
    });
    await editor.finish(force: true);
    await selecting;
    acquiring.complete();
    await turn();
    await turn();
    expect(opened, 0);
    expect(leases, [true, false]);
    expect(editor.images, isEmpty);
  });

  test(
    'selection error preserves edits and a later close can save them',
    () async {
      final failure = Completer<Uint8List?>();
      final writes = <DiaryEntry>[];
      final editor = create(save: (e) async => writes.add(e));
      editor.title.text = 'keep';
      final selecting = editor.pickImage(() => failure.future);
      final closing = editor.finish();
      final checks = Future.wait([
        expectLater(selecting, throwsStateError),
        expectLater(closing, throwsStateError),
      ]);
      failure.completeError(StateError('picker'));
      await checks;
      expect(editor.canStartAction, isTrue);
      expect(editor.recoverySnapshot.title, 'keep');
      await editor.finish();
      expect(writes.single.title, 'keep');
    },
  );
}
