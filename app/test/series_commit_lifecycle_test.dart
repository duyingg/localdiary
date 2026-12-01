import 'package:app/core/space_metadata.dart';

import 'dart:async';
import 'dart:io';

import 'package:app/core/vault_exception.dart';
import 'package:app/ui/home_controller.dart';
import 'package:app/ui/series_edit_controller.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/commit_fixture.dart';
import 'series_edit_controller_test.dart' show seriesEntry;

void main() {
  late CommitFixture f;
  late HomeController home;
  late HomeEditorBinding binding;
  late SeriesEditController editor;
  setUp(() async {
    f = await CommitFixture.create();
    await f.vault.putEntry(seriesEntry());
    home = HomeController(f.vault, startTimer: false);
    await home.start();
    binding = home.attachEditor(
      target: f.vault.targetFor(seriesEntry()),
      flush: () => editor.flushForLock(),
      snapshot: () => EditorDraft(editor.recoverySnapshot, editor.saved),
      checkpointId: 'series',
    );
    editor = SeriesEditController(
      entry: seriesEntry(),
      isNew: false,
      onSave: binding.save,
    );
  });
  tearDown(() async {
    editor.dispose();
    home.dispose();
    await f.dispose();
  });

  test('share refresh failure stays acknowledged when the editor made no text changes', () async {
    final before = f.io.replacements;
    f.store.failReads = true;
    expect(
      await editor.share(
        () async =>
            (await home.perform(() => f.vault.setAccess('series', [], true)))
                .appliedInView,
      ),
      isTrue,
    );
    expect(home.view.failureStage, HomeFailureStage.afterCommit);
    expect(await binding.refreshView(), isFalse);
    expect(home.view.failureStage, HomeFailureStage.afterCommit);
    expect(f.io.replacements, before + 1);
    f.store.failReads = false;
    expect(await binding.refreshView(), isTrue);
    expect(f.io.replacements, before + 1);
  });

  test('save, pending edits, delete and lock preserve deletion without a recovery ghost', () async {
    final entered = Completer<void>(), gate = Completer<void>();
    f.io.onFlush = () async {
      f.io.onFlush = null;
      entered.complete();
      await gate.future;
    };
    editor.title.text = 'accepted before delete';
    final saving = editor.saver.flush();
    await entered.future;
    editor.title.text = 'discard after delete';
    final deleting = editor.delete(() => binding.delete('series'));
    final locking = home.lock();
    expect(home.privacyMasked, isTrue);
    gate.complete();
    await Future.wait([saving, deleting, locking]);
    expect(f.vault.isFree, isTrue);
    expect(home.view.entries, isEmpty);
    await home.login(CommitFixture.password);
    expect(home.view.entries.any((e) => e.id == 'series'), isFalse);
    expect(home.view.trash.single.title, 'accepted before delete');
    expect(await home.recoveryDraft(), isNull);
    await expectLater(
      binding.save(seriesEntry(title: 'late')),
      throwsA(isA<VaultException>()),
    );
  });
  test('binding closes writes at delete initiation and read failure only retries reading', () async {
    final entered = Completer<void>(), gate = Completer<void>();
    f.io.onFlush = () async {
      f.io.onFlush = null;
      entered.complete();
      await gate.future;
    };
    final before = f.io.replacements;
    final deleting = editor.delete(() => binding.delete('series'));
    await entered.future;
    await expectLater(
      binding.save(seriesEntry(title: 'must not resurrect')),
      throwsA(isA<VaultException>()),
    );
    f.store.failReads = true;
    gate.complete();
    await deleting;
    expect(await binding.refreshView(), isFalse);
    expect(home.view.failureStage, HomeFailureStage.afterCommit);
    expect(f.io.replacements, before + 1);
    expect(await home.refresh(afterCommit: true), isFalse);
    expect(f.io.replacements, before + 1);
    f.store.failReads = false;
    expect(await home.refresh(afterCommit: true), isTrue);
    expect(home.view.trash.single.id, 'series');
  });
  test(
    'failed delete during locking retains the unsaved original-space draft',
    () async {
      editor.title.text = 'recover this';
      f.io.fail = 'replace';
      final deleting = editor.delete(() => binding.delete('series'));
      final rejected = expectLater(
        deleting,
        throwsA(isA<FileSystemException>()),
      );
      final locking = home.lock();
      await Future.wait([rejected, locking]);
      expect(f.vault.isFree, isTrue);
      expect(home.view.failureStage, HomeFailureStage.locking);
      f.io.fail = null;
      expect(await home.login(CommitFixture.password), isTrue);
      final recovered = await home.recoveryDraft();
      expect(recovered!.draft.entry.title, 'recover this');
      expect(
        home.view.entries.singleWhere((e) => e.id == 'series').title,
        '连载',
      );
      expect(home.view.trash, isEmpty);
    },
  );
  test(
    'deleting a recovery edit clears its checkpoint in the same file commit',
    () async {
      await f.vault.checkpointDraft(
        RecoveryDraft(
          entry: seriesEntry(title: 'checkpoint'),
          base: f.vault.targetFor(seriesEntry()).base,
        ),
      );
      final before = await f.store.file.readAsBytes();
      f.io.fail = 'replace';
      await expectLater(
        editor.delete(() => binding.delete('series')),
        throwsA(isA<FileSystemException>()),
      );
      expect(await f.store.file.readAsBytes(), before);
      expect((await f.vault.pendingRecoveryDraft())!.entry.title, 'checkpoint');
      f.io.fail = null;
      await editor.delete(() => binding.delete('series'));
      expect(await f.vault.pendingRecoveryDraft(), isNull);
      expect((await f.vault.listEntries(trash: true)).single.id, 'series');
    },
  );
}
