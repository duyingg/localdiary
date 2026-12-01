import 'dart:async';
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';

import '../core/diary_entry.dart';
import '../core/record_version.dart';
import '../core/entry_catalog.dart';
import 'browse_state.dart';
import 'pages/records_page.dart';
import 'pages/todos_page.dart';
import 'pages/series_page.dart';
import 'pages/trash_page.dart';
import 'pages/calendar_page.dart';
import 'calendar_controller.dart';
import 'trash_controller.dart';
import 'settings_controller.dart';
import 'pages/settings_page.dart';
import 'pages/advanced_settings_page.dart';
import 'pages/backup_page.dart';
import 'pages/received_records_page.dart';
import 'widgets/record_detail.dart';
import '../core/vault_exception.dart';
import '../core/independent_vault.dart';
import 'transfer_workflow.dart';
import 'interaction_scope.dart';
import 'recovery_workflow.dart';
import '../core/recovery_policy.dart';
import 'file_inputs.dart';
import 'private_file_exporter.dart';
import '../platform/device_calendar.dart';
import '../platform/file_save_dialogs.dart';
import '../core/visible_package_codec.dart';
import '../core/holiday_ics.dart';
import 'app_theme.dart';
import 'entry_editor.dart';
import 'series_editor.dart';
import 'shared_record_reader.dart';
import 'home_controller.dart';
import 'privacy_shield.dart';
import 'info_pages.dart';
import '../core/series_document.dart';
import 'recovery_page.dart';
import 'unlock_page.dart';
import 'widgets/diary_components.dart';
import 'credential_prompts.dart';
import 'selection_prompts.dart';

part 'pages/entry_actions.dart';
part 'pages/independent_actions.dart';
part 'pages/source_verification_actions.dart';
part 'pages/recovery_actions.dart';
part 'pages/received_records_actions.dart';
part 'pages/trash_actions.dart';
part 'pages/settings_actions.dart';
part 'pages/transfer_actions.dart';
part 'pages/calendar_actions.dart';
part 'pages/series_actions.dart';

class HomePage extends StatefulWidget {
  final IndependentVault initialVault;
  final DateTime Function()? now;
  final bool restoredArchive;
  final Future<PlatformFile?> Function()? pickBackup;
  final Future<PlatformFile?> Function()? pickVisible;
  final Future<PlatformFile?> Function()? pickHolidays;
  final Future<PlatformFile?> Function()? pickRecoveryCard;
  final RecoveryCardSaver? saveRecoveryCard;
  final DeviceCalendar? calendarDevice;
  final FileSaveDialogs saveDialogs;
  const HomePage({
    super.key,
    required this.initialVault,
    this.now,
    this.restoredArchive = false,
    this.pickBackup,
    this.pickVisible,
    this.pickHolidays,
    this.pickRecoveryCard,
    this.saveRecoveryCard,
    this.calendarDevice,
    this.saveDialogs = const FileSaveDialogs(),
  });
  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> with WidgetsBindingObserver {
  void _ui(VoidCallback action) {
    if (mounted) setState(action);
  }

  late final HomeController controller;
  IndependentVault get vault => controller.vault;
  RecoveryPolicy get effectiveRecoveryPolicy => vault.recoveryPolicy;
  List<DiaryEntry> get entries => controller.view.entries;
  List<DiaryEntry> get trash => controller.view.trash;
  bool get busy => controller.view.phase == HomePhase.opening;
  bool get privacyMask => controller.privacyMasked;
  bool get freeIdleCovered => controller.view.phase == HomePhase.covered;
  String? get error => controller.view.error;
  int get sessionVersion => controller.viewVersion;
  int _lastViewVersion = 0;
  void _activity() => controller.activity();
  void _pointerActivity(PointerEvent event) => _activity();
  late final calendar = CalendarController(now: widget.now);
  late final deviceCalendar = widget.calendarDevice ?? DeviceCalendar();
  final recordsBrowser = RecordsBrowser();
  final todosBrowser = TodosBrowser();
  final seriesBrowser = ValueNotifier(SeriesFilter.all);
  List<DiaryEntry>? _catalogSource;
  EntryCatalog catalog = EntryCatalog(const []);
  int tab = 0;
  final settings = SettingsController();
  final transfers = TransferWorkflow();
  final recoveries = RecoveryWorkflow();
  final calendarInputs = InteractionScope();
  late final selections = SelectionPrompts(
    context: context,
    onActivity: _activity,
  );
  final sourceChecks = InteractionScope();
  bool _receiptsOpen = false;

  @override
  void initState() {
    super.initState();
    controller = HomeController(
      widget.initialVault,
      now: widget.now,
      notice: _message,
      closeOverlays: () {
        if (mounted) Navigator.of(context).popUntil((route) => route.isFirst);
      },
    )..addListener(_viewChanged);
    WidgetsBinding.instance.addObserver(this);
    GestureBinding.instance.pointerRouter.addGlobalRoute(_pointerActivity);
    _start(restored: widget.restoredArchive);
  }

  void _viewChanged() {
    privacyCurtain.value = controller.privacyMasked;
    if (!mounted) return;
    if (controller.view.phase == HomePhase.covered) {
      selections.invalidate();
      sourceChecks.invalidate();
      transfers.invalidate();
      recoveries.invalidate();
      calendarInputs.invalidate();
    }
    if (_lastViewVersion != controller.viewVersion) {
      _lastViewVersion = controller.viewVersion;
      _resetNavigation();
    }
    if (controller.view.phase == HomePhase.ready && vault.unlocked) {
      diaryThemeMode.value = vault.darkAppearance
          ? ThemeMode.dark
          : ThemeMode.light;
    }
    _bindCalendar();
    if (!identical(_catalogSource, entries)) {
      _catalogSource = entries;
      catalog = EntryCatalog(entries);
    }
    setState(() {});
  }

  void _resetNavigation() {
    selections.invalidate();
    sourceChecks.invalidate();
    transfers.invalidate();
    recoveries.invalidate();
    calendarInputs.invalidate();
    tab = 0;
    recordsBrowser.reset();
    todosBrowser.reset();
    seriesBrowser.value = SeriesFilter.all;
    calendar.reset();
    settings.reset();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_pointerActivity);
    controller.removeListener(_viewChanged);
    selections.dispose();
    transfers.dispose();
    sourceChecks.dispose();
    recoveries.dispose();
    calendarInputs.dispose();
    controller.dispose();
    recordsBrowser.dispose();
    todosBrowser.dispose();
    seriesBrowser.dispose();
    calendar.dispose();
    settings.dispose();
    privacyCurtain.value = false;
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) unawaited(controller.background());
  }

  Future<T?> _duringPicker<T>(Future<T?> Function() action) =>
      controller.duringPicker(action);
  Future<void> _start({bool restored = false}) async {
    await controller.start(restored: restored);
  }

  Future<void> _refresh({bool afterCommit = false}) async {
    await controller.refresh(afterCommit: afterCommit);
  }

  Future<void> _lock() => controller.lock();

  void _message(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<bool> _perform(
    Future<void> Function() action, {
    HomeSessionToken? token,
  }) async => (await controller.perform(action, token: token)).appliedInView;

  CredentialPrompts get _prompts {
    final origin = controller.capture(allowLocked: true);
    return CredentialPrompts(
      context: context,
      isCurrent: () => mounted && origin.isCurrent,
      onActivity: _activity,
    );
  }

  Future<void> _unlock() async {
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    final origin = controller.capture(allowLocked: true);
    final result = await Navigator.push<(String?, bool)>(
      context,
      MaterialPageRoute(
        builder: (_) => UnlockPage(
          onActivity: _activity,
          allowRecovery: effectiveRecoveryPolicy == RecoveryPolicy.available,
        ),
      ),
    );
    if (!mounted || !origin.isCurrent) return;
    if (result?.$2 == true) {
      await _showRecoveryGuidance();
      return;
    }
    final password = result?.$1;
    if (password == null || password.isEmpty) return;
    if (!await controller.login(password) || !mounted) return;
    final token = controller.capture();
    final recovered = await controller.recoveryDraft();
    if (!mounted || !token.isCurrent || recovered == null) return;
    _message(
      recovered.conflict
          ? '原记录已变化，恢复草稿将另存为新记录，不覆盖当前内容。'
          : recovered.durable
          ? '已恢复上次未能保存的加密草稿，请重试保存。'
          : '已恢复本次运行的内存草稿，请立即重试保存。',
    );
    final draft = recovered.draft;
    if (draft.entry.type == '连载') {
      await _openSeries(draft.entry, recovery: recovered);
    } else {
      await _edit(recovery: recovered);
    }
  }

  bool _selectionCurrent(HomeSessionToken origin) =>
      mounted && origin.isCurrent && controller.view.phase == HomePhase.ready;

  Future<void> _edit({
    DiaryEntry? entry,
    String? initialType,
    DateTime? initialDate,
    RecoveredEdit? recovery,
  }) async {
    final resolved = recovery?.draft.entry ?? entry;
    final recovering = recovery != null;
    if (resolved != null && !recovering && !vault.canManage(resolved.id)) {
      await _openSharedReader(resolved);
      return;
    }
    if (controller.hasEditor) return;
    final id = resolved?.id ?? vault.newId();
    final EditTarget target;
    try {
      target =
          recovery?.target ??
          (resolved == null ? EditTarget.fresh(id) : vault.targetFor(resolved));
    } on EditConflict {
      _message('记录已变化，正在刷新列表，请稍后重新打开。');
      await controller.refresh();
      return;
    }
    if (!mounted) return;
    final key = GlobalKey<EntryEditorState>();
    final binding = controller.attachEditor(
      target: target,
      flush: () async {
        await key.currentState?.flushAndClose(force: true);
      },
      snapshot: () {
        final editor = key.currentState;
        return editor == null
            ? null
            : EditorDraft(editor.recoverySnapshot, editor.recoveryWasPersisted);
      },
      checkpointId: recovery?.checkpointId,
    );
    HomePickerLease? picker;
    try {
      await Navigator.push<DiaryEntry>(
        context,
        MaterialPageRoute(
          builder: (_) => EntryEditor(
            key: key,
            initial: resolved,
            initialType: initialType,
            initialDate: initialDate,
            spaceName: vault.spaceName,
            id: id,
            restoredAfterFailedSave: recovering,
            recoveryWasPersisted: recovery?.draft.persisted ?? false,
            onAutosave: binding.save,
            onActivity: _activity,
            onFilePickerChanged: (active) async {
              if (active) {
                picker = controller.beginPicker();
              } else {
                final finished = picker;
                picker = null;
                await finished?.finish();
              }
            },
          ),
        ),
      );
    } finally {
      binding.release();
    }
    await binding.refreshView();
  }

  Future<bool> _moveEntry(DiaryEntry entry) => _shareIndependent(entry);

  Future<void> _showRecoveryGuidance() async {
    if (effectiveRecoveryPolicy == RecoveryPolicy.unavailable) {
      _message('本程序首次使用时选择了不可找回模式');
      return;
    }
    await _recoverIndependent();
  }

  Widget _sessionPill() {
    final origin = controller.capture(allowLocked: true);
    return SessionPill(
      label: vault.isFree && vault.spaceName == '日常记录'
          ? '日常会话'
          : vault.spaceName,
      onPressed: () {
        if (_selectionCurrent(origin) &&
            ModalRoute.of(context)?.isCurrent == true) {
          _switchSession(origin);
        }
      },
    );
  }

  Future<void> _switchSession(HomeSessionToken origin) async {
    if (!_selectionCurrent(origin)) return;
    if (vault.isFree) {
      await _unlock();
      return;
    }
    final choice = await selections.session(
      isCurrent: () => _selectionCurrent(origin),
    );
    if (choice == null || !_selectionCurrent(origin)) return;
    final locking = _lock();
    final transition = controller.viewVersion;
    await locking;
    // This action intentionally invalidates its old session. Continue only
    // from the exact public transition it started, never a subsequent login.
    if (choice == SessionChoice.anotherPassword &&
        mounted &&
        controller.viewVersion == transition &&
        vault.isFree &&
        controller.view.phase == HomePhase.ready) {
      await _unlock();
    }
  }

  void _selectTab(int value) {
    _ui(() {
      if (value == 4) {
        settings.show(SettingsSection.root);
      }
      tab = value;
    });
    calendar.activate(value == 3);
  }

  Future<void> _newRecord() async {
    final origin = controller.capture();
    final kind = await selections.recordKind(
      isCurrent: () => _selectionCurrent(origin),
    );
    if (kind != null && _selectionCurrent(origin)) {
      await _edit(initialType: kind.label);
    }
  }

  @override
  Widget build(BuildContext context) {
    final displayedVersion = sessionVersion;
    if (privacyMask || busy) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (error != null) {
      return Scaffold(
        appBar: vault.exists == true
            ? AppBar(
                actions: [
                  TextButton(
                    onPressed: () => _lock(),
                    child: const Text('返回日常会话'),
                  ),
                  TextButton(onPressed: _unlock, child: const Text('切换密码')),
                ],
              )
            : null,
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DiaryEmptyState(
                title:
                    controller.view.failureStage == HomeFailureStage.afterCommit
                    ? '更改已保存，列表待刷新'
                    : controller.view.failureStage ==
                          HomeFailureStage.afterRestore
                    ? '备份已恢复，暂时无法读取'
                    : '无法打开日记库',
                message: error!,
                action: FilledButton.icon(
                  onPressed: () {
                    if (controller.view.failureStage ==
                        HomeFailureStage.afterCommit) {
                      _refresh(afterCommit: true);
                    } else if (controller.view.failureStage ==
                        HomeFailureStage.afterRestore) {
                      controller.retryRestored();
                    } else {
                      _start();
                    }
                  },
                  icon: const Icon(Icons.refresh),
                  label: Text(
                    controller.view.failureStage == HomeFailureStage.afterCommit
                        ? '重新读取'
                        : controller.view.failureStage ==
                              HomeFailureStage.afterRestore
                        ? '重新打开'
                        : '重试',
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: _restore,
                icon: const Icon(Icons.restore_outlined),
                label: const Text('从加密备份恢复'),
              ),
            ],
          ),
        ),
      );
    }
    final v = vault;
    if (!v.exists) {
      return const Scaffold(body: Center(child: Text('请先创建独立空间档案')));
    }
    final wide = MediaQuery.sizeOf(context).width >= 980;
    final origin = controller.capture();
    final currentPage = switch (tab) {
      0 => RecordsPage(
        key: ValueKey(('records', sessionVersion)),
        catalog: catalog,
        browser: recordsBrowser,
        session: _sessionPill(),
        onActivity: _activity,
        canManage: vault.canManage,
        onOpen: (entry) async {
          if (origin.isCurrent) await _edit(entry: entry);
        },
        onCreate: (kind, day) {
          if (origin.isCurrent) {
            _edit(
              initialType: kind == RecordKind.all ? null : kind.label,
              initialDate: day,
            );
          }
        },
        onShare: (entry) {
          if (origin.isCurrent) _moveEntry(entry);
        },
        onDelete: (entry) => _deleteRecord(entry, origin),
        detailBuilder: (entry) => _recordDetail(entry, origin: origin),
      ),
      1 => TodosPage(
        key: ValueKey(('todos', sessionVersion)),
        catalog: catalog,
        browser: todosBrowser,
        session: _sessionPill(),
        onActivity: _activity,
        canManage: vault.canManage,
        now: widget.now,
        onOpen: (entry) {
          if (origin.isCurrent) _edit(entry: entry);
        },
        onCreate: () {
          if (origin.isCurrent) _edit(initialType: '备忘录');
        },
        onSetTask: (item, done) => _setTask(item, done, origin),
      ),
      2 => SeriesPage(
        key: ValueKey(('series', sessionVersion)),
        catalog: catalog,
        browser: seriesBrowser,
        session: _sessionPill(),
        onCreate: () {
          if (origin.isCurrent) _createSeries();
        },
        onOpen: (entry) {
          if (origin.isCurrent) _openSeries(entry);
        },
      ),
      3 => CalendarPage(
        controller: calendar,
        records: catalog.calendar,
        session: _sessionPill(),
        deviceSupported: deviceCalendar.supported,
        onChoose: () {
          if (origin.isCurrent) calendar.runAction(_chooseHolidayCalendars);
        },
        onImport: () {
          if (origin.isCurrent) calendar.runAction(_importHolidayIcs);
        },
        onClear: () {
          if (origin.isCurrent) calendar.runAction(_clearHolidayIcs);
        },
        onCreate: (date) {
          if (origin.isCurrent) _edit(initialDate: date);
        },
        onOpen: (entry) {
          if (origin.isCurrent) _edit(entry: entry);
        },
      ),
      _ => _settings(),
    };
    return Scaffold(
      appBar: wide
          ? AppBar(
              title: const Text(
                '僧帽档案',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              backgroundColor: Theme.of(context).scaffoldBackgroundColor,
            )
          : null,
      body: freeIdleCovered
          ? Center(
              child: FilledButton.icon(
                onPressed: () {
                  controller.uncoverFree();
                },
                icon: const Icon(Icons.visibility_outlined),
                label: const Text('继续查看日常记录'),
              ),
            )
          : privacyMask
          ? ColoredBox(color: Theme.of(context).scaffoldBackgroundColor)
          : Listener(
              onPointerDown: (_) => _activity(),
              child: SafeArea(
                child: Row(
                  children: [
                    if (wide)
                      NavigationRail(
                        selectedIndex: tab,
                        onDestinationSelected: _selectTab,
                        extended: true,
                        labelType: NavigationRailLabelType.none,
                        backgroundColor: Theme.of(context).colorScheme.surface,
                        destinations: const [
                          NavigationRailDestination(
                            icon: Icon(Icons.book_outlined),
                            selectedIcon: Icon(Icons.book),
                            label: Text('记录'),
                          ),
                          NavigationRailDestination(
                            icon: Icon(Icons.check_circle_outline),
                            selectedIcon: Icon(Icons.check_circle),
                            label: Text('待办'),
                          ),
                          NavigationRailDestination(
                            icon: Icon(Icons.description_outlined),
                            selectedIcon: Icon(Icons.description),
                            label: Text('连载'),
                          ),
                          NavigationRailDestination(
                            icon: Icon(Icons.calendar_month_outlined),
                            selectedIcon: Icon(Icons.calendar_month),
                            label: Text('日历'),
                          ),
                          NavigationRailDestination(
                            icon: Icon(Icons.settings_outlined),
                            label: Text('设置'),
                          ),
                        ],
                      ),
                    Expanded(
                      child: Center(
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            maxWidth: wide ? 1600 : 920,
                          ),
                          child: Column(
                            children: [
                              if (vault.integrityWarnings.isNotEmpty)
                                MaterialBanner(
                                  content: const Text('部分共享内容异常或已不可读，异常内容已隐藏。'),
                                  leading: const Icon(
                                    Icons.warning_amber_outlined,
                                  ),
                                  actions: [
                                    TextButton(
                                      onPressed: () {
                                        if (displayedVersion ==
                                            sessionVersion) {
                                          _showReceivedRecords(
                                            controller.capture(),
                                          );
                                        }
                                      },
                                      child: const Text('查看与处理'),
                                    ),
                                  ],
                                ),
                              Expanded(child: currentPage),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
      bottomNavigationBar: freeIdleCovered || wide
          ? null
          : NavigationBar(
              selectedIndex: tab,
              onDestinationSelected: _selectTab,
              destinations: const [
                NavigationDestination(
                  icon: Icon(Icons.book_outlined),
                  selectedIcon: Icon(Icons.book),
                  label: '记录',
                ),
                NavigationDestination(
                  icon: Icon(Icons.check_circle_outline),
                  selectedIcon: Icon(Icons.check_circle),
                  label: '待办',
                ),
                NavigationDestination(
                  icon: Icon(Icons.description_outlined),
                  selectedIcon: Icon(Icons.description),
                  label: '连载',
                ),
                NavigationDestination(
                  icon: Icon(Icons.calendar_month_outlined),
                  selectedIcon: Icon(Icons.calendar_month),
                  label: '日历',
                ),
                NavigationDestination(
                  icon: Icon(Icons.settings_outlined),
                  selectedIcon: Icon(Icons.settings),
                  label: '设置',
                ),
              ],
            ),
      floatingActionButton:
          !freeIdleCovered && (tab == 0 || tab == 1 || tab == 2)
          ? FloatingActionButton(
              onPressed: tab == 0
                  ? _newRecord
                  : tab == 1
                  ? () => _edit(initialType: '备忘录')
                  : () => _createSeries(),
              child: const Icon(Icons.add),
            )
          : null,
    );
  }
}
