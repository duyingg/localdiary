import 'dart:io';

import 'package:app/core/diary_entry.dart';
import 'package:app/core/memo_task.dart';
import 'package:app/core/vault_exception.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/commit_fixture.dart';

DiaryEntry memo(String body, {bool completed = false, String title = '清单'}) =>
    DiaryEntry(
      id: 'todo',
      type: '备忘录',
      title: title,
      body: body,
      tags: '标签',
      date: '2026-11-12',
      pinned: true,
      completed: completed,
    );

void main() {
  late CommitFixture f;
  setUp(() async => f = await CommitFixture.create());
  tearDown(() => f.dispose());
  Future<DiaryEntry> read() async =>
      (await f.vault.listEntries()).singleWhere((e) => e.id == 'todo');

  test('simultaneous checkbox intents preserve both rows and duplicate true is idempotent', () async {
    final entry = memo('- [ ] 第一项\n- [ ] 第二项');
    await f.vault.putEntry(entry);
    final tasks = TodoItem.fromEntry(entry);
    final writes = f.io.replacements, reads = f.store.reads;
    f.store.failReads = true;
    await Future.wait([
      f.vault.setTodo(tasks[0], true),
      f.vault.setTodo(tasks[1], true),
    ]);
    await f.vault.setTodo(tasks[0], true);
    expect(f.io.replacements, writes + 2);
    expect(f.store.reads, reads);
    f.store.failReads = false;
    expect((await read()).body, '- [x] 第一项\n- [x] 第二项');
  });
  test(
    'a stale task preserves newer metadata and unrelated checkboxes',
    () async {
      final original = memo('- [ ] A\n- [ ] B');
      await f.vault.putEntry(original);
      await f.vault.putEntry(memo('- [x] A\n- [ ] B', title: '已改标题'));
      await f.vault.setTodo(TodoItem.fromEntry(original).last, true);
      final saved = await read();
      expect(saved.title, '已改标题');
      expect(saved.body, '- [x] A\n- [x] B');
      expect(saved.tags, '标签');
      expect(saved.pinned, isTrue);
    },
  );
  test(
    'reordered checklist rejects stale index without changing archive bytes',
    () async {
      final original = memo('- [ ] A\n- [ ] B');
      await f.vault.putEntry(original);
      await f.vault.putEntry(memo('- [ ] B\n- [ ] A'));
      final before = await f.store.file.readAsBytes();
      await expectLater(
        f.vault.setTodo(TodoItem.fromEntry(original).first, true),
        throwsA(isA<VaultException>()),
      );
      expect(await f.store.file.readAsBytes(), before);
    },
  );
  test('deleted todo cannot be resurrected by a delayed checkbox', () async {
    final original = memo('说明');
    await f.vault.putEntry(original);
    await f.vault.deleteEntry(original.id);
    await expectLater(
      f.vault.setTodo(TodoItem.fromEntry(original).single, true),
      throwsA(isA<VaultException>()),
    );
    expect((await f.vault.listEntries(trash: true)).single.completed, isFalse);
  });
  test('standalone task writes only completion and retries a failed commit once requested', () async {
    final original = memo('说明');
    await f.vault.putEntry(original);
    final item = TodoItem.fromEntry(original).single;
    final bytes = await f.store.file.readAsBytes();
    f.io.fail = 'replace';
    await expectLater(
      f.vault.setTodo(item, true),
      throwsA(isA<FileSystemException>()),
    );
    expect(await f.store.file.readAsBytes(), bytes);
    f.io.fail = null;
    await f.vault.setTodo(item, true);
    final saved = await read();
    expect(saved.completed, isTrue);
    expect(saved.body, original.body);
  });
  test('shared readonly memo rejects completion even when requested value is unchanged', () async {
    final original = memo('- [ ] A');
    await f.vault.putEntry(original);
    final privateCode = f.vault.session!.shareCode;
    await f.vault.enterFree();
    final publicCode = f.vault.session!.shareCode;
    await f.vault.unlock(CommitFixture.password);
    expect(f.vault.session!.shareCode, privateCode);
    await f.vault.setAccess(original.id, [publicCode], true);
    await f.vault.enterFree();
    final shared = await read();
    expect(f.vault.canManage(shared.id), isFalse);
    final bytes = await f.store.file.readAsBytes();
    await expectLater(
      f.vault.setTodo(TodoItem.fromEntry(shared).single, false),
      throwsA(isA<VaultException>()),
    );
    expect(await f.store.file.readAsBytes(), bytes);
  });
}
