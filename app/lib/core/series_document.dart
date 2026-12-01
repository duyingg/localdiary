import 'dart:convert';

import 'encoded_data.dart';
import 'vault_exception.dart';

class SeriesChapter {
  const SeriesChapter({
    required this.title,
    required this.body,
    required this.createdAt,
  });
  final String title;
  final String body;
  final String createdAt;

  factory SeriesChapter.fromJson(Object? value) {
    final json = dataMap(value);
    dataKeys(json, {'title', 'body', 'createdAt'});
    return SeriesChapter(
      title: dataString(json['title'], max: 4096),
      body: dataString(json['body'], max: SeriesDocument.maxLength),
      createdAt: dataDate(json['createdAt']),
    );
  }

  void validate() {
    dataString(title, max: 4096);
    dataString(body, max: SeriesDocument.maxLength);
    dataDate(createdAt);
  }

  Map<String, dynamic> toJson() => {
    'title': title,
    'body': body,
    'createdAt': createdAt,
  };
}

/// Current series format. Goal input is preserved as text so a failed save /
/// privacy lock can checkpoint unfinished input without silently converting it.
class SeriesDocument {
  SeriesDocument({
    required this.synopsis,
    required List<SeriesChapter> chapters,
    required this.startedAt,
    this.finished = false,
    this.goalKind = 'none',
    this.goalInput = '',
  }) : chapters = List.unmodifiable(chapters);
  static const maxLength = 16 * 1024 * 1024;
  static const maxChapters = 10000;
  final String synopsis;
  final List<SeriesChapter> chapters;
  final bool finished;
  final String goalKind;
  final String goalInput;
  final String startedAt;

  factory SeriesDocument.parse(String body) {
    dataString(body, max: maxLength);
    try {
      final json = dataMap(jsonDecode(body));
      dataKeys(json, {
        'kind',
        'synopsis',
        'chapters',
        'finished',
        'goalKind',
        'goalInput',
        'startedAt',
      });
      if (json['kind'] != 'series-v3') throw VaultException('连载格式不受支持');
      final document = SeriesDocument(
        synopsis: dataString(json['synopsis'], max: maxLength),
        chapters: dataList(
          json['chapters'],
          max: maxChapters,
        ).map(SeriesChapter.fromJson).toList(),
        finished: dataBool(json['finished']),
        goalKind: dataString(json['goalKind'], max: 16),
        goalInput: dataString(json['goalInput'], max: 32),
        startedAt: dataDate(json['startedAt']),
      );
      document.validate();
      return document;
    } on FormatException {
      throw VaultException('连载编码无效');
    }
  }

  void validate() {
    dataString(synopsis, max: maxLength);
    dataDate(startedAt);
    if (!const {'none', 'chapters', 'words', 'days'}.contains(goalKind) ||
        (goalKind == 'none' && goalInput.isNotEmpty)) {
      throw VaultException('连载目标格式无效');
    }
    dataString(goalInput, max: 32);
    if (chapters.length > maxChapters) throw VaultException('连载内容篇数超过上限');
    for (final chapter in chapters) {
      chapter.validate();
    }
  }

  int? get goalValue {
    if (goalKind == 'none') return null;
    final input = goalInput.trim();
    if (!RegExp(r'^[0-9]+$').hasMatch(input)) return null;
    final value = int.tryParse(input);
    return value != null && value > 0 && value <= 0x7fffffff ? value : null;
  }

  void validateGoalForSave() {
    if (goalKind != 'none' && goalValue == null) {
      throw VaultException('目标必须填写 1 至 2147483647 之间的整数');
    }
  }

  int get wordCount =>
      chapters.fold(0, (total, chapter) => total + chapter.body.runes.length);
  int get updatedDays => chapters
      .map((chapter) => chapter.createdAt.substring(0, 10))
      .toSet()
      .length;
  int get elapsedDays {
    final start = DateTime.parse(startedAt);
    final now = DateTime.now();
    // Count calendar days rather than 24-hour intervals across daylight saving.
    return DateTime.utc(
          now.year,
          now.month,
          now.day,
        ).difference(DateTime.utc(start.year, start.month, start.day)).inDays +
        1;
  }

  double? get progress {
    final target = goalValue;
    if (target == null) return null;
    final current = switch (goalKind) {
      'chapters' => chapters.length,
      'words' => wordCount,
      'days' => elapsedDays,
      _ => 0,
    };
    return (current / target).clamp(0.0, 1.0);
  }

  SeriesDocument copyWith({
    String? synopsis,
    List<SeriesChapter>? chapters,
    bool? finished,
    String? goalKind,
    String? goalInput,
  }) => SeriesDocument(
    synopsis: synopsis ?? this.synopsis,
    chapters: chapters ?? this.chapters,
    finished: finished ?? this.finished,
    goalKind: goalKind ?? this.goalKind,
    goalInput: goalInput ?? this.goalInput,
    startedAt: startedAt,
  );

  String encode() {
    validate();
    final result = jsonEncode({
      'kind': 'series-v3',
      'synopsis': synopsis,
      'chapters': chapters.map((chapter) => chapter.toJson()).toList(),
      'finished': finished,
      'goalKind': goalKind,
      'goalInput': goalInput,
      'startedAt': startedAt,
    });
    dataString(result, max: maxLength);
    return result;
  }
}
