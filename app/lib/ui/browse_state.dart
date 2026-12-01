import 'package:flutter/widgets.dart';

import '../core/entry_catalog.dart';

/// Owns search text across page mounts; contains no archive or session data.
class RecordsBrowser extends ChangeNotifier {
  RecordsBrowser() {
    search.addListener(notifyListeners);
  }
  final search = TextEditingController();
  RecordKind _kind = RecordKind.all;
  RecordOrder _order = RecordOrder.pinned;
  String? _tag, _selectedId;
  DateTime? _day;
  bool _searchVisible = false;
  int _generation = 0;
  int get generation => _generation;
  RecordKind get kind => _kind;
  RecordOrder get order => _order;
  String? get tag => _tag;
  String? get selectedId => _selectedId;
  DateTime? get day => _day;
  bool get searchVisible => _searchVisible;
  RecordQuery get query => RecordQuery(
    text: search.text,
    kind: kind,
    tag: tag,
    day: day,
    order: order,
  );
  void selectKind(RecordKind value) {
    _kind = value;
    _selectedId = null;
    notifyListeners();
  }

  void selectTag(String? value) {
    _tag = value;
    notifyListeners();
  }

  void selectDay(DateTime? value) {
    _day = value;
    notifyListeners();
  }

  void selectRecord(String value) {
    _selectedId = value;
    notifyListeners();
  }

  void toggleOrder() {
    _order = order == RecordOrder.pinned
        ? RecordOrder.date
        : RecordOrder.pinned;
    notifyListeners();
  }

  void toggleSearch() {
    _searchVisible = !searchVisible;
    if (!searchVisible) search.clear();
    notifyListeners();
  }

  void clearConstraints() {
    _tag = null;
    _day = null;
    _searchVisible = false;
    search.clear();
    notifyListeners();
  }

  void reset() {
    _generation++;
    _kind = RecordKind.all;
    _order = RecordOrder.pinned;
    _selectedId = null;
    clearConstraints();
  }

  @override
  void dispose() {
    _generation++;
    search.dispose();
    super.dispose();
  }
}

class TodosBrowser extends ChangeNotifier {
  TodosBrowser() {
    search.addListener(notifyListeners);
  }
  final search = TextEditingController();
  TodoFilter _filter = TodoFilter.all;
  bool _searchVisible = false, _showCompleted = false;
  TodoFilter get filter => _filter;
  bool get searchVisible => _searchVisible;
  bool get showCompleted => _showCompleted;
  void selectFilter(TodoFilter value) {
    _filter = value;
    notifyListeners();
  }

  void toggleSearch() {
    _searchVisible = !searchVisible;
    if (!searchVisible) search.clear();
    notifyListeners();
  }

  void toggleCompleted() {
    _showCompleted = !showCompleted;
    notifyListeners();
  }

  void reset() {
    _filter = TodoFilter.all;
    _searchVisible = false;
    _showCompleted = false;
    search.clear();
    notifyListeners();
  }

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }
}
