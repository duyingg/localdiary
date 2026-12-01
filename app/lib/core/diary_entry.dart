import 'encoded_data.dart';
import 'image_envelope.dart';
import 'series_document.dart';
import 'vault_exception.dart';

class DiaryImage {
  final String id;
  final String mimeType;
  final String data;
  static const maxBytes = ImageLimits.storedBytes;
  ImageShape? _shape;
  DiaryImage({required this.id, required this.mimeType, required this.data});
  factory DiaryImage.fromJson(Object? value) {
    final json = dataMap(value);
    dataKeys(json, {'id', 'mimeType', 'data'});
    final image = DiaryImage(
      id: dataString(json['id'], min: 1),
      mimeType: dataString(json['mimeType'], max: 32),
      data: dataString(json['data'], min: 4, max: ((maxBytes + 2) ~/ 3) * 4),
    );
    image.validate();
    return image;
  }

  ImageShape validate() {
    dataString(id, min: 1);
    if (_shape != null) return _shape!;
    try {
      final inspected = ImageEnvelope.inspect(
        decodeImageData(data),
        stored: true,
      ).shape;
      if (inspected.mimeType != mimeType) {
        throw const FormatException('图片类型与内容不一致');
      }
      return _shape = inspected;
    } on FormatException catch (e) {
      throw VaultException('图片无效：${e.message}');
    }
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'mimeType': mimeType,
    'data': data,
  };
}

class DiaryEntry {
  static const maxTitleLength = 4096;
  static const maxBodyLength = 16 * 1024 * 1024;
  final String id;
  final String type;
  final String title;
  final String body;
  final String tags;
  final String date;
  final bool pinned;
  final bool deleted;
  final String mood;
  final bool completed;
  final List<DiaryImage> images;
  DiaryEntry({
    required this.id,
    required this.type,
    required this.title,
    required this.body,
    required this.tags,
    required this.date,
    required this.pinned,
    this.deleted = false,
    this.mood = '',
    this.completed = false,
    List<DiaryImage> images = const [],
  }) : images = List.unmodifiable(images);

  /// Change metadata without rebuilding or revalidating immutable image data.
  /// Full validation still runs before encoding a write.
  DiaryEntry copyWith({String? id, String? title, bool? deleted}) => DiaryEntry(
    id: id ?? this.id,
    type: type,
    title: title ?? this.title,
    body: body,
    tags: tags,
    date: date,
    pinned: pinned,
    deleted: deleted ?? this.deleted,
    mood: mood,
    completed: completed,
    images: images,
  );

  bool sameContent(DiaryEntry other) {
    if (identical(this, other)) return true;
    if (id != other.id ||
        type != other.type ||
        title != other.title ||
        body != other.body ||
        tags != other.tags ||
        date != other.date ||
        pinned != other.pinned ||
        deleted != other.deleted ||
        mood != other.mood ||
        completed != other.completed ||
        images.length != other.images.length) {
      return false;
    }
    for (var i = 0; i < images.length; i++) {
      final a = images[i], b = other.images[i];
      if (a.id != b.id || a.mimeType != b.mimeType || a.data != b.data) {
        return false;
      }
    }
    return true;
  }

  factory DiaryEntry.fromJson(Object? value) {
    final json = dataMap(value);
    dataKeys(json, {
      'id',
      'type',
      'title',
      'body',
      'tags',
      'date',
      'pinned',
      'deleted',
      'mood',
      'completed',
      'images',
    });
    final entry = DiaryEntry(
      id: dataString(json['id'], min: 1),
      type: dataString(json['type'], max: 8),
      title: dataString(json['title'], max: maxTitleLength),
      body: dataString(json['body'], max: maxBodyLength),
      tags: dataString(json['tags'], max: 4096),
      date: dataDate(json['date']),
      pinned: dataBool(json['pinned']),
      deleted: dataBool(json['deleted']),
      mood: dataString(json['mood']),
      completed: dataBool(json['completed']),
      images: dataList(
        json['images'],
        max: 4,
      ).map(DiaryImage.fromJson).toList(),
    );
    entry.validate();
    return entry;
  }

  void validate() {
    dataString(id, min: 1);
    if (!const {'日记', '便签', '备忘录', '连载'}.contains(type)) {
      throw VaultException('记录类型无效');
    }
    dataString(title, max: maxTitleLength);
    dataString(body, max: maxBodyLength);
    dataString(tags, max: 4096);
    dataString(mood);
    dataDate(date);
    if (images.length > 4) throw VaultException('每条记录最多添加 4 张图片');
    final ids = <String>{};
    for (final image in images) {
      image.validate();
      if (!ids.add(image.id)) throw VaultException('图片身份重复');
    }
    if (type == '连载') SeriesDocument.parse(body);
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'type': type,
    'title': title,
    'body': body,
    'tags': tags,
    'date': date,
    'pinned': pinned,
    'deleted': deleted,
    'mood': mood,
    'completed': completed,
    'images': images.map((image) => image.toJson()).toList(),
  };
}
