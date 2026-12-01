part of '../home_page.dart';

extension _CalendarActions on _HomePageState {
  void _bindCalendar() {
    if (controller.view.phase != HomePhase.ready || !vault.unlocked) {
      calendar.bind(null);
      return;
    }
    final token = controller.capture();
    calendar.bind(
      CalendarFeed(
        identity: vault.session!,
        ids: vault.holidayCalendarIds,
        imported: vault.holidayDefinitions,
        read: deviceCalendar.holidays,
        isCurrent: () => mounted && token.isCurrent,
      ),
    );
  }

  Future<void> _importHolidayIcs() async {
    final token = controller.capture();
    try {
      await calendarInputs.run<void>(
        isCurrent: () =>
            mounted &&
            token.isCurrent &&
            controller.view.phase == HomePhase.ready,
        action: (lease) async {
          final selected = await lease.wait(
            () => _duringPicker(
              () => widget.pickHolidays != null
                  ? widget.pickHolidays!()
                  : FilePicker.pickFile(
                      dialogTitle: '选择节日日历文件',
                      type: FileType.custom,
                      allowedExtensions: const ['ics'],
                    ),
            ),
          );
          if (selected == null) return;
          token.ensureCurrent();
          final events = parseHolidayIcs(
            utf8.decode(
              await readPrivateFile(
                selected,
                maxBytes: 4 * 1024 * 1024,
                ensureCurrent: lease.ensureCurrent,
                cancelled: lease.cancelled,
              ),
            ),
          );
          final count = await token.commit((v) => v.importHolidays(events));
          if (!token.isCurrent) return;
          _bindCalendar();
          if (token.isCurrent) _message('已导入 $count 个日历事件');
        },
      );
    } catch (error) {
      if (token.isCurrent) _message('导入失败：$error');
    }
  }

  Future<void> _clearHolidayIcs() async {
    final token = controller.capture();
    final confirmed = await selections.clearHolidays(
      isCurrent: () => _selectionCurrent(token),
    );
    if (!confirmed || !_selectionCurrent(token)) return;
    try {
      await token.commit((v) => v.clearImportedHolidays());
      if (!token.isCurrent) return;
      _bindCalendar();
      _message('已清除当前空间导入的节日');
    } catch (error) {
      if (token.isCurrent) _message('清除失败：$error');
    }
  }

  Future<void> _chooseHolidayCalendars() async {
    final token = controller.capture();
    final route = ModalRoute.of(context)!;
    if (!deviceCalendar.supported) {
      _message('当前设备没有可用的系统日历读取接口。');
      return;
    }
    try {
      await calendarInputs.run<void>(
        isCurrent: () => _selectionCurrent(token),
        action: (lease) async {
          final sources = await lease.wait(
            () => deviceCalendar.sources().timeout(
              const Duration(seconds: 20),
              onTimeout: () => throw TimeoutException('读取设备日历来源超时，请重试'),
            ),
          );
          if (!mounted || !route.isCurrent) return;
          if (sources.isEmpty) {
            _message('没有找到设备日历。请先在系统日历中订阅节日日历。');
            return;
          }
          final choice = await lease.wait(
            () => selections.calendars(
              sources,
              vault.ownHolidayCalendarIds,
              isCurrent: () => _selectionCurrent(token),
            ),
          );
          if (choice == null) return;
          await token.commit((v) => v.setHolidayCalendarIds(choice.toList()));
          if (_selectionCurrent(token)) _bindCalendar();
        },
      );
    } catch (error) {
      if (_selectionCurrent(token) && route.isCurrent) {
        _message('无法读取设备日历：$error');
      }
    }
  }
}
