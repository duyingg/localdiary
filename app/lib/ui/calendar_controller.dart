import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/calendar_data.dart';
import '../core/holiday_ics.dart';

class CalendarFeed {
  CalendarFeed({
    required this.identity,
    required List<int> ids,
    required List<ImportedHoliday> imported,
    required this.read,
    required this.isCurrent,
  }) : ids = List.unmodifiable(ids),
       imported = List.unmodifiable(imported);
  final Object identity;
  final List<int> ids;
  final List<ImportedHoliday> imported;
  final Future<List<HolidayEvent>> Function(CalendarWindow, List<int>) read;
  final bool Function() isCurrent;
}

/// Month/selection, a bounded result index and one generation of async reads.
/// Native queries cannot be forcibly cancelled; stale results/errors are ignored.
class CalendarController extends ChangeNotifier {
  CalendarController({
    DateTime Function()? now,
    this.readTimeout = const Duration(seconds: 20),
  }) : _now = now ?? DateTime.now {
    _selected = calendarDay(_now());
    _window = CalendarWindow(_selected);
    _holidays = CalendarHolidays(const [], _window);
  }
  final DateTime Function() _now;
  final Duration readTimeout;
  bool _reading = false;
  _CalendarRead? _pending;
  void _dropPending() {
    _pending?.done.complete();
    _pending = null;
  }

  late DateTime _selected;
  late CalendarWindow _window;
  late CalendarHolidays _holidays;
  CalendarFeed? _feed;
  bool _active = false, _disposed = false, _loading = false;
  int _generation = 0;
  String? _error;
  bool _busyAction = false;
  int _action = 0;
  bool get busyAction => _busyAction;
  Future<void> runAction(Future<void> Function() action) async {
    if (_disposed || _busyAction) return;
    final generation = ++_action;
    _busyAction = true;
    notifyListeners();
    try {
      await action();
    } finally {
      if (!_disposed && generation == _action) {
        _busyAction = false;
        notifyListeners();
      }
    }
  }

  DateTime get selected => _selected;
  CalendarWindow get window => _window;
  CalendarHolidays get holidays => _holidays;
  bool get loading => _loading;
  String? get error => _error;
  bool canShift(int delta) {
    final next = DateTime(window.month.year, window.month.month + delta);
    return next.year >= 1 && next.year <= 9999;
  }

  void bind(CalendarFeed? feed) {
    if (_disposed) return;
    final same =
        feed != null &&
        _feed != null &&
        identical(feed.identity, _feed!.identity) &&
        listEquals(feed.ids, _feed!.ids) &&
        listEquals(feed.imported, _feed!.imported);
    _feed = feed;
    if (same) return;
    _generation++;
    _dropPending();
    _error = null;
    _loading = false;
    _holidays = CalendarHolidays(_local(), window);
    if (_active && feed != null) {
      reload();
    } else {
      notifyListeners();
    }
  }

  Iterable<HolidayEvent> _local() sync* {
    final feed = _feed;
    if (feed == null || !feed.isCurrent()) return;
    for (final item in feed.imported) {
      for (var year = window.start.year; year <= window.end.year; year++) {
        final date = item.occurrenceIn(year);
        if (date != null && window.contains(date)) {
          yield HolidayEvent(date, item.title);
        }
      }
    }
  }

  void activate(bool active) {
    if (_disposed || _active == active) return;
    _active = active;
    if (active) {
      reload();
    } else {
      _generation++;
      _dropPending();
      _loading = false;
      notifyListeners();
    }
  }

  void select(DateTime value) {
    if (_disposed || value.year < 1 || value.year > 9999) return;
    final changed =
        value.year != window.month.year || value.month != window.month.month;
    _selected = calendarDay(value);
    if (changed) {
      _window = CalendarWindow(value);
      reload();
    } else {
      notifyListeners();
    }
  }

  void shift(int delta) {
    if (canShift(delta)) {
      select(DateTime(window.month.year, window.month.month + delta));
    }
  }

  Future<void> reload() {
    if (_disposed) return Future.value();
    final generation = ++_generation;
    _dropPending();
    final feed = _feed;
    final requested = window;
    final local = _local().toList();
    _holidays = CalendarHolidays(local, requested);
    _error = null;
    _loading =
        _active && feed != null && feed.isCurrent() && feed.ids.isNotEmpty;
    notifyListeners();
    if (!_loading) return Future.value();
    final request = _CalendarRead(feed!, requested, local, generation);
    if (_reading) {
      _pending = request;
    } else {
      _reading = true;
      _drain(request);
    }
    return request.done.future;
  }

  bool _current(_CalendarRead read) =>
      !_disposed &&
      _active &&
      read.generation == _generation &&
      read.feed.isCurrent();
  Future<void> _drain(_CalendarRead first) async {
    _CalendarRead? request = first;
    while (request != null) {
      final current = request;
      if (_current(current)) {
        try {
          final values = await current.feed
              .read(current.window, current.feed.ids)
              .timeout(readTimeout);
          if (_current(current)) {
            _holidays = CalendarHolidays([
              ...current.local,
              ...values,
            ], current.window);
          }
        } catch (error) {
          if (_current(current)) _error = '设备日历读取失败，本地导入的节日仍可查看：$error';
        }
        if (_current(current)) {
          _loading = false;
          notifyListeners();
        }
      }
      current.done.complete();
      request = _pending;
      _pending = null;
    }
    _reading = false;
  }

  void reset() {
    if (_disposed) return;
    _generation++;
    _dropPending();
    _action++;
    _busyAction = false;
    _active = false;
    _loading = false;
    _feed = null;
    _error = null;
    _selected = calendarDay(_now());
    _window = CalendarWindow(_selected);
    _holidays = CalendarHolidays(const [], window);
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _dropPending();
    _feed = null;
    super.dispose();
  }
}

class _CalendarRead {
  _CalendarRead(this.feed, this.window, this.local, this.generation);
  final CalendarFeed feed;
  final CalendarWindow window;
  final List<HolidayEvent> local;
  final int generation;
  final done = Completer<void>();
}
