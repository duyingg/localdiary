import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import '../core/diary_entry.dart';
import '../core/draft_saver.dart';
import '../core/image_import.dart';
import '../core/memo_task.dart';
import '../core/vault_exception.dart';

enum EntryEditPhase { editing, closing, finished, locking, locked, disposed }

/// A checklist input is tied to this owner and this exact body, not an index
/// that can later point at a different row. Accepted input is consumed once.
class ChecklistEdit {
  ChecklistEdit._(this._owner, this.body, this.index, this.initial);
  final EntryEditController _owner;
  final String body;
  final int? index;
  final String? initial;
  bool _used = false;
}

/// Owns the draft, image import and save barrier. Widgets own routes/dialogs;
/// this controller never waits for a confirmation or performs navigation.
class EntryEditController extends ChangeNotifier {
  EntryEditController({
    required this.id,
    required DiaryEntry? initial,
    required Future<void> Function(DiaryEntry) onSave,
    String? initialType,
    DateTime? initialDate,
    bool restoring = false,
    bool recoveryWasPersisted = false,
    this.onActivity,
    this.onFilePickerChanged,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now,
       _type = initial?.type ?? initialType ?? '日记',
       _pinned = initial?.pinned ?? false,
       _completed = initial?.completed ?? false,
       _mood = initial?.mood ?? '',
       _images = List.unmodifiable(initial?.images ?? const []) {
    title = TextEditingController(text: initial?.title ?? '');
    body = TextEditingController(text: initial?.body ?? '');
    tags = TextEditingController(text: initial?.tags ?? '');
    _text = (title.text, body.text, tags.text);
    _date = initial == null
        ? initialDate ?? _now()
        : DateTime.parse(initial.date);
    _saver = DraftSaver<DiaryEntry>(
      previouslySaved: restoring ? recoveryWasPersisted : initial != null,
      dirty: restoring,
      snapshot: () => !hasPersisted && !_hasContent ? null : recoverySnapshot,
      write: onSave,
      onChanged: _notify,
    );
    _imageImport = ImageImport(onChanged: _notify);
    title.addListener(_textChanged);
    body.addListener(_textChanged);
    tags.addListener(_textChanged);
  }

  final String id;
  final VoidCallback? onActivity;
  final Future<void> Function(bool)? onFilePickerChanged;
  final DateTime Function() _now;
  late final TextEditingController title, body, tags;
  late final DraftSaver<DiaryEntry> _saver;
  late final ImageImport _imageImport;
  late (String, String, String) _text;
  String _type, _mood;
  bool _pinned, _completed, _restoringText = false;
  late DateTime _date;
  List<DiaryImage> _images;
  EntryEditPhase _phase = EntryEditPhase.editing;
  Future<void>? _completion;
  int _imageSequence = 0;

  EntryEditPhase get phase => _phase;
  bool get canStartAction => phase == EntryEditPhase.editing;
  // Normal close includes typing made while an earlier write is in flight.
  bool get acceptsText => canStartAction || phase == EntryEditPhase.closing;
  bool get privacyMasked =>
      phase == EntryEditPhase.locking || phase == EntryEditPhase.locked;
  bool get hasPersisted => _saver.hasPersisted;
  bool get imageBusy => _imageImport.busy;
  String get type => _type;
  String get mood => _mood;
  bool get pinned => _pinned;
  bool get completed => _completed;
  DateTime get date => _date;
  List<DiaryImage> get images => _images;
  String get saveStatus => switch (_saver.phase) {
    DraftSavePhase.saved => hasPersisted ? '已保存' : '尚未填写',
    DraftSavePhase.waiting => '等待保存…',
    DraftSavePhase.saving => '保存中…',
    DraftSavePhase.failed => '保存失败：${_saver.error}',
  };

  void _notify() {
    if (phase != EntryEditPhase.disposed) notifyListeners();
  }

  void _changed() {
    onActivity?.call();
    _saver.changed();
  }

  void _textChanged() {
    if (_restoringText) return;
    final next = (title.text, body.text, tags.text);
    if (!acceptsText) {
      // Retained field callbacks cannot change a locked recovery snapshot.
      _restoringText = true;
      try {
        if (title.text != _text.$1) title.text = _text.$1;
        if (body.text != _text.$2) body.text = _text.$2;
        if (tags.text != _text.$3) tags.text = _text.$3;
      } finally {
        _restoringText = false;
      }
      return;
    }
    if (next == _text) {
      onActivity?.call();
      return;
    }
    _text = next;
    _changed();
  }

  DiaryEntry get recoverySnapshot => DiaryEntry(
    id: id,
    type: type,
    title: _text.$1,
    body: _text.$2,
    tags: _text.$3,
    date: date.toIso8601String(),
    pinned: pinned,
    completed: completed,
    mood: mood,
    images: images,
  );
  bool get _hasContent =>
      _text.$1.trim().isNotEmpty ||
      _text.$2.trim().isNotEmpty ||
      _text.$3.trim().isNotEmpty ||
      images.isNotEmpty ||
      pinned ||
      completed ||
      mood.isNotEmpty;

  void setType(String value) {
    if (!canStartAction || value == type) return;
    if (!const ['日记', '便签', '备忘录'].contains(value)) {
      throw VaultException('记录类型无效');
    }
    _type = value;
    _changed();
  }

  void setPinned(bool value) {
    if (!canStartAction || value == pinned) return;
    _pinned = value;
    _changed();
  }

  void setCompleted(bool value) {
    if (!canStartAction || value == completed) return;
    _completed = value;
    _changed();
  }

  void setMood(String value) {
    if (!canStartAction || value == mood) return;
    _mood = value;
    _changed();
  }

  bool selectDate(DateTime day, {required DateTime expected}) {
    if (!canStartAction || date != expected) return false;
    final next = date.copyWith(year: day.year, month: day.month, day: day.day);
    if (next != date) {
      _date = next;
      _changed();
    }
    return true;
  }

  ChecklistEdit? beginTask([int? index]) {
    if (!canStartAction || type != '备忘录') return null;
    final lines = _text.$2.isEmpty ? <String>[] : _text.$2.split('\n');
    if (index != null &&
        (index < 0 ||
            index >= lines.length ||
            !TodoItem.isTaskLine(lines[index]))) {
      return null;
    }
    return ChecklistEdit._(
      this,
      _text.$2,
      index,
      index == null ? null : lines[index].substring(6),
    );
  }

  bool applyTask(ChecklistEdit edit, String value) {
    if (!canStartAction ||
        type != '备忘录' ||
        !identical(edit._owner, this) ||
        edit._used ||
        edit.body != _text.$2) {
      return false;
    }
    edit._used = true;
    final trimmed = value.trim();
    if (trimmed.isEmpty) return true;
    final lines = edit.body.isEmpty ? <String>[] : edit.body.split('\n');
    if (edit.index == null) {
      lines.add('- [ ] $trimmed');
    } else {
      lines[edit.index!] = '${lines[edit.index!].substring(0, 6)}$trimmed';
    }
    body.text = lines.join('\n');
    return true;
  }

  void toggleTask(int index, String expected) => _task(index, expected, (
    lines,
  ) {
    lines[index] =
        '${lines[index].startsWith('- [x] ') ? '- [ ] ' : '- [x] '}${lines[index].substring(6)}';
  });
  void removeTask(int index, String expected) =>
      _task(index, expected, (lines) => lines.removeAt(index));
  void _task(int index, String expected, void Function(List<String>) change) {
    if (!canStartAction || type != '备忘录' || expected != _text.$2) return;
    final lines = expected.split('\n');
    if (index < 0 ||
        index >= lines.length ||
        !TodoItem.isTaskLine(lines[index])) {
      return;
    }
    change(lines);
    body.text = lines.join('\n');
  }

  void addImage(DiaryImage image) {
    if (canStartAction) _acceptImage(image);
  }

  void _acceptImage(DiaryImage image) {
    if (!acceptsText) return;
    if (images.length >= 4) throw const FormatException('每条记录最多添加 4 张图片');
    image.validate();
    if (images.any((other) => other.id == image.id)) {
      throw const FormatException('图片身份重复');
    }
    _images = List.unmodifiable([...images, image]);
    _changed();
  }

  void removeImage(String id) {
    if (!canStartAction || !images.any((image) => image.id == id)) return;
    _images = List.unmodifiable(images.where((image) => image.id != id));
    _changed();
  }

  Future<void> pickImage(Future<Uint8List?> Function() select) {
    if (!canStartAction) return Future.value();
    if (images.length >= 4) {
      return Future.error(const FormatException('每条记录最多添加 4 张图片'));
    }
    return _imageImport.start(
      select: () async {
        if (!acceptsText) return null;
        await onFilePickerChanged?.call(true);
        try {
          if (!acceptsText) return null;
          return await select();
        } finally {
          await onFilePickerChanged?.call(false);
        }
      },
      accept: (image) {
        final stamp = _now().microsecondsSinceEpoch;
        String id;
        do {
          id = '$stamp-${++_imageSequence}';
        } while (images.any((existing) => existing.id == id));
        _acceptImage(
          DiaryImage(
            id: id,
            mimeType: image.mimeType,
            data: base64Encode(image.bytes),
          ),
        );
      },
    );
  }

  /// Coalesce normal close and forced lock. Only normal failure reopens input;
  /// forced failure stays masked and retains the accepted draft for recovery.
  Future<void> finish({bool force = false}) {
    if (phase == EntryEditPhase.disposed) {
      return Future.error(VaultException('编辑已经关闭'));
    }
    final pending = _completion;
    if (pending != null) {
      if (force && !privacyMasked) {
        _phase = phase == EntryEditPhase.finished
            ? EntryEditPhase.locked
            : EntryEditPhase.locking;
        _imageImport.cancel();
        _notify();
      }
      return pending;
    }
    final done = Completer<void>();
    _completion = done.future;
    _phase = force ? EntryEditPhase.locking : EntryEditPhase.closing;
    if (force) _imageImport.cancel();
    _notify();
    Future<void> flush() async {
      await _imageImport.pending;
      await _saver.flush();
    }

    flush().then(
      (_) {
        if (phase != EntryEditPhase.disposed) {
          _phase = privacyMasked
              ? EntryEditPhase.locked
              : EntryEditPhase.finished;
        }
        done.complete();
        _notify();
      },
      onError: (Object error, StackTrace trace) {
        if (phase != EntryEditPhase.disposed) {
          if (privacyMasked) {
            _phase = EntryEditPhase.locked;
          } else {
            _phase = EntryEditPhase.editing;
            _completion = null;
          }
        }
        done.completeError(error, trace);
        _notify();
      },
    );
    return done.future;
  }

  @override
  void dispose() {
    _phase = EntryEditPhase.disposed;
    _imageImport.dispose();
    _saver.dispose();
    title.dispose();
    body.dispose();
    tags.dispose();
    super.dispose();
  }
}
