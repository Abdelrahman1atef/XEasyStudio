import 'dart:async';
import 'dart:math' as math;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../../app/app_controller.dart';
import '../../app/services.dart';
import '../../design_system/design_system.dart';
import '../../src/cli/secret_redactor.dart';
import '../../src/run/tasks.dart';
import '../../src/workbench/actions.dart';
import '../../src/workbench/ide_settings.dart';
import '../../src/workbench/layout_state.dart';
import '../../src/workspace/documents.dart';
import '../adapters/hosted_pages.dart';
import '../editor/code_editor_view.dart';
import '../editor/editor_area_view.dart';
import '../editor/editor_ops.dart';
import '../lsp/code_navigation.dart';
import '../onboarding/engine_update_banner.dart';
import '../onboarding/requirements_checklist.dart';
import '../onboarding/studio_update_banner.dart';
import '../run/run_actions.dart';
import '../run/run_config_dialog.dart';
import '../run/run_controls.dart';
import '../vcs/merge_view.dart';
import '../vcs/vcs_actions.dart';
import '../workspace/find_view.dart';
import 'ide_widgets.dart';
import 'main_toolbar.dart';
import 'project_session.dart';
import 'search_everywhere.dart';
import 'settings_dialog.dart';
import 'status_bar.dart';
import 'tool_windows.dart';
import 'welcome_screen.dart';
import 'workbench.dart';

/// The IDE window (spec 044 §1): menu bar, main toolbar, tool-window
/// stripes and panels, the editor area and the status bar. Every command
/// is an action (§3.9) that menus, buttons, shortcuts and Search Everywhere
/// share.
class IdeShell extends StatefulWidget {
  const IdeShell({super.key, this.startupChecks = true});

  /// Run the doctor, read the version and list devices on start.
  final bool startupChecks;

  @override
  State<IdeShell> createState() => _IdeShellState();
}

class _IdeShellState extends State<IdeShell> with WidgetsBindingObserver {
  StudioServices? _services;
  late Workbench _workbench;
  Map<ToolWindowSide, String?>? _hiddenWindows;
  DateTime? _lastShiftUp;
  bool _keySinceShift = false;
  ProjectSession? _registeredFor;

  StudioServices get services => _services!;
  ProjectSession? get session => _workbench.session;

  /// The IDE's own focus: shortcuts arrive here when nothing inside has it.
  final FocusNode _rootFocus = FocusNode(debugLabel: 'ide');

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_unfocusedKey);
    FocusManager.instance.addListener(_onFocusChanged);
    _current = this;
    if (!_frameHook) {
      _frameHook = true;
      SchedulerBinding.instance.addPersistentFrameCallback(
        (_) => _current?._checkFocusAfterFrame(),
      );
    }
  }

  // One frame hook for the app (it cannot be removed), aimed at the shell
  // that is open.
  static _IdeShellState? _current;
  static bool _frameHook = false;

  /// A focused widget that goes away (a closed editor or split) leaves the
  /// focus nowhere without telling anyone: check after each frame.
  void _checkFocusAfterFrame() {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (mounted && FocusManager.instance.primaryFocus == null) {
        _restoreFocus();
      }
    });
  }

  /// The last places inside the IDE that had the focus, newest last.
  final List<FocusNode> _focusHistory = [];

  /// The focus before the latest change.
  FocusNode? _lastFocus;

  /// Remembers where the focus was, and gives it back when it falls on a
  /// scope above the IDE (a closed dialog or menu leaves it there), so the
  /// editor keeps typing after Settings or Search close, like Android Studio.
  void _onFocusChanged() {
    if (!mounted) return;
    final focused = FocusManager.instance.primaryFocus;
    final previous = _lastFocus;
    _lastFocus = focused;
    if (focused != null &&
        focused != _rootFocus &&
        focused.ancestors.contains(_rootFocus)) {
      _focusHistory
        ..remove(focused)
        ..add(focused);
      if (_focusHistory.length > 8) _focusHistory.removeAt(0);
      return;
    }
    if (!_focusLost) return;
    // A field that let go of the focus on purpose (it is still there) must
    // not get it back: the place before it does.
    final deliberate =
        previous != null &&
        previous.canRequestFocus &&
        previous.ancestors.contains(_rootFocus);
    // A microtask, not a post-frame callback: no frame may follow when the
    // app is idle after a dialog closed.
    scheduleMicrotask(() => _restoreFocus(skip: deliberate ? previous : null));
  }

  void _restoreFocus({FocusNode? skip}) {
    if (!mounted || !_focusLost) return;
    for (final node in _focusHistory.reversed) {
      if (node != skip &&
          node.canRequestFocus &&
          node.ancestors.contains(_rootFocus)) {
        node.requestFocus();
        return;
      }
    }
    _rootFocus.requestFocus();
  }

  /// True when the keyboard focus sits nowhere, or on a scope above the
  /// IDE (where a closed dialog leaves it): key events would not reach us.
  bool get _focusLost {
    final focused = FocusManager.instance.primaryFocus;
    if (focused == null) return true;
    return focused != _rootFocus && _rootFocus.ancestors.contains(focused);
  }

  /// When the focus is lost (after a dialog closed), the focus system
  /// would drop key events: take the focus back and handle the shortcut.
  bool _unfocusedKey(KeyEvent event) {
    if (!mounted) return false;
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape &&
        _MenuBarState.closeOpenMenus()) {
      return true;
    }
    if (!_focusLost) return false;
    _restoreFocus();
    return _handleKey(event);
  }

  /// Opens the requirements window and gives the focus back afterwards.
  Future<void> _openRequirements() async {
    await showRequirementsChecklist(context);
    if (mounted) _rootFocus.requestFocus();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_services != null) return;
    _services = Services.of(context);
    _workbench = Workbench(services);
    _workbench.addListener(_onWorkbench);
    services.app.addListener(_onAppNavigation);
    services.licence.addListener(_licenceNotice);
    services.settings.addListener(_onSettings);
    // Feature 048: open the Device screen panel when an iPhone connects.
    _screenRequests = services.deviceScreen.openRequests;
    services.deviceScreen.addListener(_onDeviceScreen);
    services.deviceScreen.panelOpen.addListener(_onDeviceScreenPanel);
    services.app.openWizard = _openRequirements;
    services.app.openConsole = () =>
        session?.layout.open('run', ToolWindowSide.bottom);
    services.ide.exitHooks.add(_onExit);
    _registerActions();
    WidgetsBinding.instance.addPostFrameCallback((_) => _startup());
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_unfocusedKey);
    FocusManager.instance.removeListener(_onFocusChanged);
    if (_current == this) _current = null;
    _rootFocus.dispose();
    WidgetsBinding.instance.removeObserver(this);
    _services?.setupCoordinator.stop();
    _workbench.removeListener(_onWorkbench);
    _services?.app.removeListener(_onAppNavigation);
    _services?.licence.removeListener(_licenceNotice);
    _services?.settings.removeListener(_onSettings);
    _services?.deviceScreen.removeListener(_onDeviceScreen);
    _services?.deviceScreen.panelOpen.removeListener(_onDeviceScreenPanel);
    _projectFollow?.cancel();
    _services?.ide.exitHooks.remove(_onExit);
    unawaited(_workbench.closeProject(notify: false));
    super.dispose();
  }

  int _screenRequests = 0;

  /// Feature 048: an iPhone connected and the setting is on.
  bool _screenWasPoppedOut = false;
  bool _reopenScreenPanel = false;

  void _onDeviceScreen() {
    final screen = services.deviceScreen;
    // Popped out: close the tool window (no second copy beside the editor);
    // docked back: reopen it.
    if (screen.poppedOut != _screenWasPoppedOut) {
      _screenWasPoppedOut = screen.poppedOut;
      final current = session;
      if (current != null) {
        final side = current.layout.sideOf(
          deviceScreenToolWindow,
          ToolWindowSide.right,
        );
        if (screen.poppedOut && current.layout.isOpen(deviceScreenToolWindow)) {
          current.layout.hide(side);
          _reopenScreenPanel = true;
        } else if (!screen.poppedOut && _reopenScreenPanel) {
          current.layout.open(deviceScreenToolWindow, side);
          _reopenScreenPanel = false;
        }
      }
    }
    final requests = services.deviceScreen.openRequests;
    if (requests == _screenRequests) return;
    _screenRequests = requests;
    _showDeviceScreen();
  }

  /// Feature 048: "Show iPhone screen" (Devices page) asked for the panel.
  void _onDeviceScreenPanel() {
    final screen = services.deviceScreen;
    if (!screen.panelOpen.value) return;
    screen.panelOpen.value = false; // the IDE layout uses its tool window
    _showDeviceScreen();
  }

  void _showDeviceScreen() {
    final current = session;
    if (current != null) {
      current.layout.open(deviceScreenToolWindow, ToolWindowSide.right);
      return;
    }
    // No project open (welcome screen): the screen in its own window.
    unawaited(services.deviceScreen.popOut());
  }

  Future<void> _onExit() async {
    final current = session;
    if (current == null) return;
    // Unsaved edits stay as crash backups; saved files keep their history.
    await current.backups?.writeNow(current.documents);
    await _workbench.closeProject(notify: false);
  }

  void _startup() {
    if (!mounted) return;
    if (widget.startupChecks) {
      // spec 045: the same start-up as the classic layout, engine update
      // checks included (they were missing here).
      unawaited(
        services.setupCoordinator.start(
          startupChecks: widget.startupChecks,
          openSetup: () async {
            if (mounted) await _openRequirements();
          },
        ),
      );
      unawaited(services.studioUpdater?.check());
    }
    // The project Studio has open, which the classic layout may have just
    // changed; else reopen this layout's last project, as Android Studio does.
    // (Recent projects first reopened an older project after a switch from
    // the classic layout, and then wrote it back over the classic choice.)
    final chosen = services.settings.projectPath;
    final last = chosen != null && Directory(chosen).existsSync()
        ? chosen
        : services.ide.settings.recentProjects.firstOrNull;
    if (last != null && Directory(last).existsSync() && widget.startupChecks) {
      unawaited(
        _workbench.openProject(
          last,
          trusted: services.ide.settings.isTrusted(last),
        ),
      );
    }
  }

  Timer? _projectFollow;

  void _onSettings() {
    _projectFollow?.cancel();
    // The dashboard's folder field saves on every key: wait for a pause.
    _projectFollow = Timer(
      const Duration(milliseconds: 400),
      _followChosenProject,
    );
  }

  /// A Studio page in this window (the project dashboard's Open project or
  /// folder field) chose another project: open it here too, like the
  /// classic layout does. Only a Flutter project (it has a pubspec.yaml),
  /// so a half-typed path never opens; clearing the field closes nothing.
  void _followChosenProject() {
    if (!mounted) return;
    if (_workbench.opening) {
      _onSettings(); // look again when this open has finished
      return;
    }
    final chosen = services.settings.projectPath;
    if (chosen == null || chosen.trim().isEmpty) return;
    final open = session?.root;
    if (open != null && p.equals(p.normalize(chosen), p.normalize(open))) {
      return;
    }
    if (!File(p.join(chosen, 'pubspec.yaml')).existsSync()) return;
    unawaited(
      _workbench.openProject(
        chosen,
        trusted: services.ide.settings.isTrusted(chosen),
      ),
    );
  }

  void _licenceNotice() {
    final notice = services.licence.notice;
    if (notice == null || !mounted) return;
    services.licence.clearNotice();
    showIdeNotice(context, notice);
  }

  /// Studio pages navigate with `services.app.go`: show the page as a tab.
  void _onAppNavigation() {
    final current = session;
    if (current == null) return;
    final page = StudioPage.of(services.app.destination);
    if (page != StudioPage.overview ||
        current.editors.groups.first.indexOfKey(page.tab.key) >= 0) {
      current.editors.openView(page.tab);
    }
    final job = services.app.consoleJob;
    if (job != null && current.runSelection.value != job) {
      current.runSelection.value = job;
    }
  }

  void _onWorkbench() {
    final current = session;
    if (current != _registeredFor) {
      _registeredFor = current;
      _registerProjectActions();
      if (current != null) {
        for (final value in services.ide.environment.secretValues(
          current.root,
        )) {
          SecretRedactor.registerProcessSecret(value);
        }
        unawaited(_offerBackups(current));
      }
    }
    if (mounted) setState(() {});
  }

  /// Unsaved edits left by a session that did not close normally
  /// (spec 044 §4.4): offer to bring them back.
  Future<void> _offerBackups(ProjectSession current) async {
    final backups = current.backups;
    if (backups == null) return;
    final pending = <({String path, String text, DateTime saved})>[];
    for (final b in await backups.pending()) {
      if (!current.files.contains(b.path) || !File(b.path).existsSync()) {
        backups.forget(b.path);
        continue;
      }
      try {
        final disk = await current.files.read(b.path);
        if (disk.text == b.text) {
          backups.forget(b.path);
        } else {
          pending.add(b);
        }
      } on Object {
        // Unreadable now: keep the backup for next time.
      }
    }
    if (pending.isEmpty || !mounted || session != current) return;
    final restore = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        icon: const Icon(Icons.restore_page_outlined),
        title: const Text('Restore unsaved changes?'),
        content: SizedBox(
          width: 520,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'The last session closed with changes that were not saved:',
              ),
              const SizedBox(height: XSpace.s2),
              for (final b in pending)
                Text(
                  '• ${p.relative(b.path, from: current.root)} (${b.saved.toLocal().toString().substring(0, 16)})',
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Discard them'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Restore'),
          ),
        ],
      ),
    );
    if (restore == null || session != current) return;
    for (final b in pending) {
      if (restore) {
        final tab = await current.editors.openFile(b.path, focus: false);
        final doc = tab.document ?? await current.documents.open(b.path);
        final last = doc.controller.lineCount - 1;
        doc.applyEdits([
          TextRangeEdit(
            startLine: 0,
            startColumn: 0,
            endLine: last,
            endColumn: doc.controller.codeLines[last].length,
            newText: b.text,
          ),
        ]);
      } else {
        backups.forget(b.path);
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final current = session;
    switch (state) {
      case AppLifecycleState.inactive || AppLifecycleState.hidden:
        // spec 044 §3.1: save when the window loses focus.
        if (current != null && services.ide.settings.autoSave) {
          unawaited(current.documents.saveAll());
        }
      case AppLifecycleState.resumed:
        services.licence.onWindowFocused();
        if (widget.startupChecks) {
          services.setupCoordinator.windowFocused();
          services.studioUpdater?.check(ifStale: true);
        }
        if (current != null) {
          unawaited(current.documents.checkExternalChanges());
        }
      default:
        break;
    }
  }

  // ------------------------------------------------------------ keys

  bool _isShift(LogicalKeyboardKey key) =>
      key == LogicalKeyboardKey.shiftLeft ||
      key == LogicalKeyboardKey.shiftRight;

  KeyEventResult _onKey(FocusNode node, KeyEvent event) =>
      _handleKey(event) ? KeyEventResult.handled : KeyEventResult.ignored;

  /// The IDE keymap: returns whether [event] ran (or was refused by) an action.
  bool _handleKey(KeyEvent event) {
    final keymap = services.ide.keymap;
    if (_isShift(event.logicalKey)) {
      if (event is KeyUpEvent) {
        final now = DateTime.now();
        final last = _lastShiftUp;
        if (!_keySinceShift &&
            last != null &&
            now.difference(last) < const Duration(milliseconds: 400)) {
          _lastShiftUp = null;
          final id = keymap.doubleShiftAction;
          if (id != null) unawaited(services.ide.actions.perform(id));
          return true;
        }
        _lastShiftUp = now;
        _keySinceShift = false;
      }
      return false;
    }
    if (event is KeyDownEvent) _keySinceShift = true;
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return false;
    }
    final hk = HardwareKeyboard.instance;
    final id = keymap.actionForKey(
      event.logicalKey,
      control: hk.isControlPressed,
      shift: hk.isShiftPressed,
      alt: hk.isAltPressed,
      meta: hk.isMetaPressed,
    );
    if (id == null) return false;
    final action = services.ide.actions[id];
    if (action == null) return false;
    final reason = action.whyDisabled;
    if (reason != null) {
      showIdeNotice(context, reason);
      return true;
    }
    unawaited(Future<void>.sync(action.run));
    return true;
  }

  // --------------------------------------------------------- actions

  String? _needsProject() => session == null ? 'Open a project first.' : null;

  String? _needsEditor() =>
      _needsProject() ??
      (session!.editors.activeDocument == null
          ? 'Open a file in the editor first.'
          : null);

  String? _needsTrust() =>
      _needsProject() ??
      (session!.trusted ? null : ProjectSession.safeModeReason);

  String? _needsRepo() {
    final problem = _needsProject();
    if (problem != null) return problem;
    if (services.ide.environment.git == null) {
      return 'git was not found on this PC.';
    }
    return session!.git.isRepo
        ? null
        : 'This project is not in a git repository.';
  }

  void _openTool(String id) {
    final current = session;
    final spec = toolWindowById(id);
    if (current == null || spec == null) return;
    if (spec.page != null) {
      current.editors.openView(spec.page!.tab);
      return;
    }
    current.layout.toggle(id, current.layout.sideOf(id, spec.side));
  }

  void _registerActions() {
    final ide = services.ide;
    IdeAction a(
      String id,
      String title,
      FutureOr<void> Function() run, {
      String category = 'General',
      IconData? icon,
      String? Function()? disabled,
      List<String> keywords = const [],
    }) => IdeAction(
      id: id,
      title: title,
      run: run,
      category: category,
      icon: icon,
      disabledReason: disabled,
      keywords: keywords,
    );

    Future<void> withDoc(FutureOr<void> Function(ProjectSession s) f) async {
      final current = session;
      if (current != null) await f(current);
    }

    ide.actions.registerAll([
      // Navigation and search.
      a(
        IdeActionIds.searchEverywhere,
        'Search Everywhere',
        () => showSearchEverywhere(context, session: session),
        icon: Icons.search,
        category: 'Navigate',
      ),
      a(
        IdeActionIds.findAction,
        'Find action',
        () => showSearchEverywhere(
          context,
          session: session,
          mode: SearchMode.actions,
        ),
        icon: Icons.bolt_outlined,
        category: 'Navigate',
        keywords: const ['command palette'],
      ),
      a(
        IdeActionIds.goToFile,
        'Go to file',
        () => showSearchEverywhere(
          context,
          session: session,
          mode: SearchMode.files,
        ),
        icon: Icons.insert_drive_file_outlined,
        category: 'Navigate',
        disabled: _needsProject,
      ),
      a(
        IdeActionIds.goToSymbol,
        'Go to symbol',
        () => showSearchEverywhere(
          context,
          session: session,
          mode: SearchMode.symbols,
        ),
        icon: Icons.code,
        category: 'Navigate',
        disabled: _needsProject,
      ),
      a(
        IdeActionIds.recentFiles,
        'Recent files',
        () => showSearchEverywhere(
          context,
          session: session,
          mode: SearchMode.recent,
        ),
        icon: Icons.history,
        category: 'Navigate',
        disabled: _needsProject,
      ),
      a(
        IdeActionIds.recentLocations,
        'Recent locations',
        _recentLocations,
        icon: Icons.history_toggle_off,
        category: 'Navigate',
        disabled: _needsProject,
      ),
      a(
        IdeActionIds.navigateBack,
        'Back',
        () => withDoc((s) => s.editors.goBack()),
        icon: Icons.arrow_back,
        category: 'Navigate',
        disabled: () =>
            _needsProject() ??
            (session!.editors.canGoBack ? null : 'Nowhere to go back to.'),
      ),
      a(
        IdeActionIds.navigateForward,
        'Forward',
        () => withDoc((s) => s.editors.goForward()),
        icon: Icons.arrow_forward,
        category: 'Navigate',
        disabled: () =>
            _needsProject() ??
            (session!.editors.canGoForward
                ? null
                : 'Nowhere to go forward to.'),
      ),
      a(
        IdeActionIds.goToLine,
        'Go to line…',
        _goToLine,
        icon: Icons.format_list_numbered,
        category: 'Navigate',
        disabled: _needsEditor,
      ),
      a(
        IdeActionIds.fileStructure,
        'File structure',
        () => _openTool('structure'),
        icon: Icons.account_tree_outlined,
        category: 'Navigate',
        disabled: _needsProject,
      ),
      // Files.
      a(
        IdeActionIds.openProject,
        'Open project…',
        () => chooseAndOpenProject(context, _workbench),
        icon: Icons.folder_open,
        category: 'File',
      ),
      a(
        'file.newProject',
        'New Flutter project…',
        () => newFlutterProject(context, _workbench),
        icon: Icons.add_box_outlined,
        category: 'File',
      ),
      a(
        IdeActionIds.closeProject,
        'Close project',
        _closeProject,
        icon: Icons.close,
        category: 'File',
        disabled: _needsProject,
      ),
      a(
        IdeActionIds.newFile,
        'New file…',
        _newFile,
        icon: Icons.note_add_outlined,
        category: 'File',
        disabled: _needsProject,
      ),
      a(
        IdeActionIds.save,
        'Save',
        () => withDoc((s) async {
          final doc = s.editors.activeDocument;
          if (doc != null) await s.documents.save(doc);
        }),
        icon: Icons.save_outlined,
        category: 'File',
        disabled: _needsEditor,
      ),
      a(
        IdeActionIds.saveAll,
        'Save all',
        () => withDoc((s) => s.documents.saveAll()),
        icon: Icons.save,
        category: 'File',
        disabled: _needsProject,
      ),
      a(
        IdeActionIds.closeTab,
        'Close tab',
        () => withDoc((s) async {
          final tab = s.editors.activeTab;
          if (tab != null) {
            await s.editors.close(
              tab,
              confirm: (d) => confirmCloseDocument(context, d),
            );
          }
        }),
        category: 'File',
        disabled: () =>
            _needsProject() ??
            (session!.editors.activeTab == null ? 'No tab is open.' : null),
      ),
      a(
        IdeActionIds.reopenClosedTab,
        'Reopen closed tab',
        () => withDoc((s) => s.editors.reopenClosed()),
        category: 'File',
        disabled: () =>
            _needsProject() ??
            (session!.editors.canReopen ? null : 'No closed tabs.'),
      ),
      a(
        IdeActionIds.settings,
        'Settings…',
        () => showIdeSettings(context, session: session),
        icon: Icons.settings_outlined,
        category: 'File',
        keywords: const ['preferences', 'options'],
      ),
      a(
        IdeActionIds.localHistory,
        'Local history…',
        () => withDoc(
          (s) => showLocalHistory(context, s, s.editors.activeDocument!),
        ),
        icon: Icons.history,
        category: 'File',
        disabled: _needsEditor,
      ),
      a(
        IdeActionIds.revealInExplorer,
        'Reveal in Explorer',
        () => withDoc(
          (s) => services.launcher.openFolder(
            p.dirname(s.editors.activeDocument!.path),
          ),
        ),
        icon: Icons.folder_open_outlined,
        category: 'File',
        disabled: _needsEditor,
      ),
      // Edit.
      a(
        IdeActionIds.find,
        'Find…',
        () => session?.activeEditor?.find(),
        icon: Icons.search,
        category: 'Edit',
        disabled: _needsEditor,
      ),
      a(
        IdeActionIds.replace,
        'Replace…',
        () => session?.activeEditor?.find(replace: true),
        icon: Icons.find_replace,
        category: 'Edit',
        disabled: _needsEditor,
      ),
      a(
        IdeActionIds.findInFiles,
        'Find in files…',
        () => withDoc(
          (s) => openFindInPath(
            s,
            '',
            text: s.editors.activeDocument?.controller.selectedText ?? '',
          ),
        ),
        icon: Icons.manage_search,
        category: 'Edit',
        disabled: _needsProject,
      ),
      a(
        IdeActionIds.replaceInFiles,
        'Replace in files…',
        () => withDoc(
          (s) => openFindInPath(
            s,
            '',
            replace: true,
            text: s.editors.activeDocument?.controller.selectedText ?? '',
          ),
        ),
        icon: Icons.find_replace,
        category: 'Edit',
        disabled: _needsProject,
      ),
      a(
        IdeActionIds.commentLine,
        'Comment line',
        () => withDoc((s) => toggleLineComment(s.editors.activeDocument!)),
        icon: Icons.code_off,
        category: 'Edit',
        disabled: _needsEditor,
      ),
      a(
        IdeActionIds.duplicateLine,
        'Duplicate line',
        () => withDoc((s) => duplicateLines(s.editors.activeDocument!)),
        icon: Icons.content_copy,
        category: 'Edit',
        disabled: _needsEditor,
      ),
      a(
        IdeActionIds.deleteLine,
        'Delete line',
        () => withDoc(
          (s) => s.editors.activeDocument!.controller.deleteSelectionLines(),
        ),
        icon: Icons.backspace_outlined,
        category: 'Edit',
        disabled: _needsEditor,
      ),
      a(
        IdeActionIds.moveLineUp,
        'Move line up',
        () => withDoc(
          (s) => s.editors.activeDocument!.controller.moveSelectionLinesUp(),
        ),
        icon: Icons.arrow_upward,
        category: 'Edit',
        disabled: _needsEditor,
      ),
      a(
        IdeActionIds.moveLineDown,
        'Move line down',
        () => withDoc(
          (s) => s.editors.activeDocument!.controller.moveSelectionLinesDown(),
        ),
        icon: Icons.arrow_downward,
        category: 'Edit',
        disabled: _needsEditor,
      ),
      a(
        'edit.undo',
        'Undo',
        () => session?.editors.activeDocument?.controller.undo(),
        icon: Icons.undo,
        category: 'Edit',
        disabled: _needsEditor,
      ),
      a(
        'edit.redo',
        'Redo',
        () => session?.editors.activeDocument?.controller.redo(),
        icon: Icons.redo,
        category: 'Edit',
        disabled: _needsEditor,
      ),
      a(
        IdeActionIds.splitRight,
        'Split right',
        () => withDoc((s) => s.editors.split(Axis.horizontal)),
        icon: Icons.vertical_split_outlined,
        category: 'View',
        disabled: _needsProject,
      ),
      a(
        IdeActionIds.splitDown,
        'Split down',
        () => withDoc((s) => s.editors.split(Axis.vertical)),
        icon: Icons.horizontal_split_outlined,
        category: 'View',
        disabled: _needsProject,
      ),
      a(
        IdeActionIds.unsplit,
        'Unsplit',
        () => session?.editors.unsplit(),
        category: 'View',
        disabled: () =>
            _needsProject() ??
            (session!.editors.isSplit ? null : 'The editor is not split.'),
      ),
      // Code.
      a(
        IdeActionIds.completion,
        'Code completion',
        () => session?.activeEditor?.triggerCompletion(),
        icon: Icons.auto_awesome_outlined,
        category: 'Code',
        disabled: _needsEditor,
      ),
      a(
        IdeActionIds.quickFix,
        'Show context actions',
        () => session?.activeEditor?.quickFix(),
        icon: Icons.lightbulb_outline,
        category: 'Code',
        disabled: _needsEditor,
        keywords: const ['quick fix', 'intention', 'wrap with widget'],
      ),
      a(
        IdeActionIds.quickDoc,
        'Quick documentation',
        () => session?.activeEditor?.quickDoc(),
        icon: Icons.menu_book_outlined,
        category: 'Code',
        disabled: _needsEditor,
      ),
      a(
        IdeActionIds.parameterInfo,
        'Parameter info',
        () => session?.activeEditor?.parameterInfo(),
        icon: Icons.info_outline,
        category: 'Code',
        disabled: _needsEditor,
      ),
      a(
        IdeActionIds.goToDefinition,
        'Go to declaration',
        () => withDoc((s) => goToDefinition(context, s)),
        icon: Icons.north_east,
        category: 'Code',
        disabled: _needsEditor,
      ),
      a(
        IdeActionIds.findUsages,
        'Find usages',
        () => withDoc((s) => findUsages(context, s)),
        icon: Icons.manage_search,
        category: 'Code',
        disabled: _needsEditor,
      ),
      a(
        IdeActionIds.rename,
        'Rename…',
        () => withDoc((s) => renameSymbol(context, s)),
        icon: Icons.drive_file_rename_outline,
        category: 'Refactor',
        disabled: _needsEditor,
      ),
      a(
        IdeActionIds.format,
        'Reformat code',
        () => withDoc((s) => formatDocument(context, s)),
        icon: Icons.format_align_left,
        category: 'Code',
        disabled: _needsEditor,
      ),
      a(
        IdeActionIds.optimizeImports,
        'Optimize imports',
        () => withDoc((s) => organizeImports(context, s)),
        icon: Icons.sort,
        category: 'Code',
        disabled: _needsEditor,
      ),
      a(
        IdeActionIds.restartAnalysis,
        'Restart Dart analysis server',
        () => session?.language.restart(),
        icon: Icons.restart_alt,
        category: 'Code',
        disabled: _needsTrust,
      ),
      // Run.
      a(
        IdeActionIds.run,
        'Run',
        () => withDoc((s) => RunControls.run(context, s)),
        icon: Icons.play_arrow,
        category: 'Run',
        disabled: () => session == null ? 'Open a project first.' : null,
      ),
      a(
        IdeActionIds.debug,
        'Debug',
        () => withDoc((s) => RunControls.run(context, s, debug: true)),
        icon: Icons.bug_report_outlined,
        category: 'Run',
        disabled: _needsProject,
      ),
      a(
        IdeActionIds.stop,
        'Stop',
        () => withDoc(RunControls.stop),
        icon: Icons.stop,
        category: 'Run',
        disabled: () =>
            _needsProject() ??
            (RunControls.currentRun(session!) == null
                ? 'Nothing is running.'
                : null),
      ),
      a(
        IdeActionIds.hotReload,
        'Hot reload',
        () => withDoc((s) => RunControls.hotReload(context, s)),
        icon: Icons.bolt,
        category: 'Run',
        disabled: _needsProject,
      ),
      a(
        IdeActionIds.hotRestart,
        'Hot restart',
        () => withDoc((s) => RunControls.hotRestart(context, s)),
        icon: Icons.restart_alt,
        category: 'Run',
        disabled: _needsProject,
      ),
      a(
        IdeActionIds.editRunConfigurations,
        'Edit run configurations…',
        () => withDoc((s) => showRunConfigurations(context, s)),
        icon: Icons.tune,
        category: 'Run',
        disabled: _needsProject,
      ),
      a(
        IdeActionIds.runTests,
        'Run all tests',
        () => withDoc((s) => runTests(context, s)),
        icon: Icons.science_outlined,
        category: 'Run',
        disabled: _needsTrust,
      ),
      a(
        IdeActionIds.pubGet,
        'Pub get',
        () => withDoc((s) => runPubCommand(context, s, 'get')),
        icon: Icons.download,
        category: 'Tools',
        disabled: _needsTrust,
      ),
      a(
        IdeActionIds.pubUpgrade,
        'Pub upgrade',
        () => withDoc((s) => runPubCommand(context, s, 'upgrade')),
        icon: Icons.upgrade,
        category: 'Tools',
        disabled: _needsTrust,
      ),
      a(
        IdeActionIds.pubOutdated,
        'Pub outdated',
        () => withDoc((s) => runPubCommand(context, s, 'outdated')),
        icon: Icons.update,
        category: 'Tools',
        disabled: _needsTrust,
      ),
      // Git.
      a(
        IdeActionIds.commit,
        'Commit…',
        () => session?.layout.open(
          'commit',
          session!.layout.sideOf('commit', ToolWindowSide.left),
        ),
        icon: Icons.commit,
        category: 'Git',
        disabled: _needsRepo,
      ),
      a(
        IdeActionIds.push,
        'Push…',
        () => withDoc((s) => pushDialog(context, s)),
        icon: Icons.upload,
        category: 'Git',
        disabled: _needsRepo,
      ),
      a(
        IdeActionIds.updateProject,
        'Update project (pull)',
        () => withDoc((s) => updateProject(context, s)),
        icon: Icons.download,
        category: 'Git',
        disabled: _needsRepo,
        keywords: const ['pull', 'fetch'],
      ),
      a(
        IdeActionIds.branches,
        'Branches…',
        () => withDoc((s) => showBranchesPopup(context, s)),
        icon: Icons.call_split,
        category: 'Git',
        disabled: _needsRepo,
        keywords: const ['checkout', 'merge', 'rebase'],
      ),
      a(
        IdeActionIds.gitLog,
        'Show git log',
        () => session?.layout.open('git', ToolWindowSide.bottom),
        icon: Icons.account_tree,
        category: 'Git',
        disabled: _needsRepo,
      ),
      a(
        IdeActionIds.annotate,
        'Annotate with git blame',
        () => session?.activeEditor?.toggleAnnotate(),
        icon: Icons.person_search_outlined,
        category: 'Git',
        disabled: () => _needsRepo() ?? _needsEditor(),
        keywords: const ['blame'],
      ),
      a(
        IdeActionIds.stash,
        'Stash…',
        () => withDoc((s) => stashDialog(context, s)),
        icon: Icons.inventory_2_outlined,
        category: 'Git',
        disabled: _needsRepo,
      ),
      a(
        IdeActionIds.showFileHistory,
        'Show history for this file',
        () => withDoc(
          (s) => openGitLogForFile(s, s.editors.activeDocument!.path),
        ),
        icon: Icons.history,
        category: 'Git',
        disabled: () => _needsRepo() ?? _needsEditor(),
      ),
      a(
        IdeActionIds.resolveConflicts,
        'Resolve conflicts…',
        _resolveConflicts,
        icon: Icons.call_merge,
        category: 'Git',
        disabled: () =>
            _needsRepo() ??
            (session!.git.status.hasConflicts
                ? null
                : 'There are no conflicts.'),
      ),
      a(
        IdeActionIds.cloneRepository,
        'Clone repository…',
        () => cloneAndOpen(context, _workbench),
        icon: Icons.download_outlined,
        category: 'Git',
      ),
      a(
        IdeActionIds.initRepository,
        'Create git repository',
        () => withDoc((s) => initRepository(context, s)),
        icon: Icons.create_new_folder_outlined,
        category: 'Git',
        disabled: () =>
            _needsProject() ??
            (session!.git.isRepo
                ? 'This project already has a repository.'
                : null),
      ),
      // Windows and pages.
      a(
        IdeActionIds.hideAllToolWindows,
        'Hide all tool windows',
        _toggleAllToolWindows,
        category: 'Window',
        disabled: _needsProject,
      ),
      for (final spec in builtInToolWindows)
        a(
          IdeActionIds.toolWindow(spec.id),
          spec.title,
          () => _openTool(spec.id),
          icon: spec.icon,
          category: 'Window',
          disabled: _needsProject,
        ),
      for (final page in StudioPage.values)
        a(
          'page.${page.name}',
          page.title,
          () => session?.editors.openView(page.tab),
          icon: page.icon,
          category: 'Studio',
          disabled: _needsProject,
        ),
      a(
        'view.classicLayout',
        'Switch to the classic page layout',
        () => ide.settings.layout = WindowLayout.classic,
        icon: Icons.view_sidebar_outlined,
        category: 'View',
      ),
      a(
        'help.requirements',
        'Requirements checklist',
        _openRequirements,
        icon: Icons.checklist_rtl_outlined,
        category: 'Help',
      ),
      a(
        'tools.doctor',
        'Run checks (flutter doctor)',
        () => services.readiness.runDoctor(),
        icon: Icons.health_and_safety_outlined,
        category: 'Tools',
      ),
      a(
        'tools.refreshDevices',
        'Refresh devices',
        () => services.devices.refresh(),
        icon: Icons.refresh,
        category: 'Tools',
      ),
      a(
        'tools.trust',
        'Trust this project',
        () => session?.trust(),
        icon: Icons.verified_user_outlined,
        category: 'File',
        disabled: () =>
            _needsProject() ??
            (session!.trusted ? 'This project is already trusted.' : null),
      ),
      a(
        'tools.terminal',
        'New terminal',
        () {
          session?.terminals.open();
          session?.layout.open('terminal', ToolWindowSide.bottom);
        },
        icon: Icons.terminal,
        category: 'Tools',
        disabled: _needsTrust,
      ),
      a(
        'tools.externalTools',
        'Configure external tools…',
        () => showIdeSettings(
          context,
          session: session,
          page: SettingsPage.tools,
        ),
        icon: Icons.build_outlined,
        category: 'Tools',
      ),
      a(
        'tools.environment',
        'Environment and SDKs…',
        () => showIdeSettings(
          context,
          session: session,
          page: SettingsPage.environment,
        ),
        icon: Icons.terminal,
        category: 'Tools',
        keywords: const ['flutter sdk', 'git', 'variables'],
      ),
      a(
        'tools.openVsCode',
        'Open in VS Code',
        () => withDoc((s) => openInOtherIde(context, s, vsCode: true)),
        icon: Icons.open_in_new,
        category: 'Tools',
        disabled: () =>
            _needsProject() ??
            (ide.environment.vsCode == null
                ? 'VS Code was not found on PATH.'
                : null),
      ),
      a(
        'tools.openAndroidStudio',
        'Open in Android Studio',
        () => withDoc((s) => openInOtherIde(context, s, vsCode: false)),
        icon: Icons.open_in_new,
        category: 'Tools',
        disabled: () =>
            _needsProject() ??
            (ide.environment.androidStudio == null
                ? 'Android Studio was not found.'
                : null),
      ),
      for (final task in builtInTasks)
        if (!task.id.startsWith('pub.'))
          a(
            'task.${task.id}',
            task.title,
            () => withDoc((s) => runTask(context, s, task)),
            icon: Icons.play_circle_outline,
            category: 'Tools',
            disabled: _needsTrust,
          ),
    ]);
  }

  /// Project scripts and external tools change with the project.
  void _registerProjectActions() {
    final registry = services.ide.actions;
    for (final action in registry.all.toList()) {
      if (action.id.startsWith('project.') || action.id.startsWith('tool.')) {
        registry.unregister(action.id);
      }
    }
    final current = session;
    if (current == null) return;
    unawaited(
      Future<void>.delayed(const Duration(seconds: 1), () {
        if (session != current) return;
        registry.registerAll([
          for (final task in current.projectTasks)
            IdeAction(
              id: 'project.${task.id}',
              title: task.title,
              category: 'Project scripts',
              icon: Icons.play_circle_outline,
              run: () => runTask(context, current, task),
              disabledReason: _needsTrust,
            ),
          for (final tool in externalToolsOf(current))
            IdeAction(
              id: 'tool.${tool.name}',
              title: tool.name,
              category: 'External tools',
              icon: Icons.build_outlined,
              run: () => runExternalTool(context, current, tool),
              disabledReason: _needsTrust,
            ),
        ]);
      }),
    );
  }

  Future<void> _closeProject() async {
    final current = session;
    if (current == null) return;
    final dirty = current.documents.dirtyDocuments;
    if (dirty.isNotEmpty) {
      final answer = await showSaveChangesDialog(
        context,
        dirty.length == 1 ? dirty.single.name : '${dirty.length} files',
      );
      if (answer == null) return;
      if (answer) await current.documents.saveAll();
    }
    await _workbench.closeProject();
  }

  Future<void> _newFile() async {
    final current = session;
    if (current == null) return;
    final active = current.editors.activeDocument?.path;
    final dir = active == null ? current.root : p.dirname(active);
    final name = await showTextPrompt(
      context,
      title: 'New file',
      label:
          'Name (relative to ${p.relative(dir, from: current.root) == '.' ? 'the project' : p.relative(dir, from: current.root)})',
      hint: 'widget.dart',
      okLabel: 'Create',
    );
    if (name == null || name.trim().isEmpty || !mounted) return;
    try {
      final path = await current.files.createFile(dir, name);
      current.index.scheduleRefresh();
      current.treeVersion.value++;
      await current.editors.openFile(path);
    } on Object catch (e) {
      if (mounted) showIdeNotice(context, '$e');
    }
  }

  Future<void> _goToLine() async {
    final doc = session?.editors.activeDocument;
    if (doc == null) return;
    final caret = doc.caret;
    final text = await showTextPrompt(
      context,
      title: 'Go to line',
      label: 'Line[:column] (1 to ${doc.controller.lineCount})',
      initial: '${caret.line + 1}:${caret.column + 1}',
      okLabel: 'Go',
      validate: (v) => RegExp(r'^\s*\d+(\s*:\s*\d+)?\s*$').hasMatch(v)
          ? null
          : 'Type a line number, like 42 or 42:7.',
    );
    if (text == null) return;
    final parts = text.split(':');
    final line = int.parse(parts[0].trim()) - 1;
    final column = parts.length > 1 ? int.parse(parts[1].trim()) - 1 : 0;
    await session!.editors.openFile(doc.path, line: line, column: column);
  }

  Future<void> _recentLocations() async {
    final current = session;
    if (current == null) return;
    final locations = current.editors.recentLocations;
    final chosen = await showDialog<int>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('Recent locations'),
        children: [
          for (var i = 0; i < locations.length; i++)
            SimpleDialogOption(
              onPressed: () => Navigator.of(context).pop(i),
              child: Text(
                '${p.relative(locations[i].path, from: current.root)}:${locations[i].line + 1}',
              ),
            ),
        ],
      ),
    );
    if (chosen == null) return;
    final l = locations[chosen];
    await current.editors.openFile(l.path, line: l.line, column: l.column);
  }

  void _resolveConflicts() {
    final current = session;
    if (current == null) return;
    final conflicted = current.git.status.files
        .where((f) => f.conflict)
        .toList();
    if (conflicted.isEmpty) return;
    openMergeTab(current, current.git.absolute(conflicted.first.path));
    current.layout.open(
      'commit',
      current.layout.sideOf('commit', ToolWindowSide.left),
    );
  }

  void _toggleAllToolWindows() {
    final current = session;
    if (current == null) return;
    final hidden = _hiddenWindows;
    if (hidden != null) {
      current.layout.restore(hidden);
      _hiddenWindows = null;
    } else {
      _hiddenWindows = current.layout.hideAll();
    }
  }

  // ----------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    final theme = Theme.of(context);
    final width = MediaQuery.sizeOf(context).width;
    return Focus(
      focusNode: _rootFocus,
      autofocus: true,
      onKeyEvent: _onKey,
      child: Listener(
        // A click anywhere brings the keyboard focus back to the IDE.
        onPointerDown: (_) {
          if (_focusLost) _restoreFocus();
        },
        // Notices pop up at the bottom right above the status bar, like
        // Android Studio's balloons, instead of covering it.
        child: Theme(
          data: theme.copyWith(
            snackBarTheme: theme.snackBarTheme.copyWith(
              behavior: SnackBarBehavior.floating,
              insetPadding: EdgeInsets.fromLTRB(
                width > 520 ? width - 460 : 16,
                0,
                16,
                36,
              ),
            ),
          ),
          child: Scaffold(
            backgroundColor: c.canvas,
            body: ListenableBuilder(
              listenable: Listenable.merge([
                _workbench,
                services.requirements,
                services.jobs,
                services.ide.keymapNotifier,
              ]),
              builder: (context, _) {
                final current = session;
                return Column(
                  children: [
                    _MenuBar(services: services, session: current),
                    MainToolbar(workbench: _workbench),
                    // A newer engine is released: one click to update (it
                    // locks builds and uploads until then, as in the classic
                    // layout).
                    EngineUpdateBanner(
                      requirements: services.requirements,
                      taskRunning: services.jobs.anyRunning,
                    ),
                    StudioUpdateBanner(updater: services.studioUpdater),
                    Expanded(
                      child: current == null
                          ? WelcomeScreen(workbench: _workbench)
                          : _Workspace(
                              key: ObjectKey(current),
                              session: current,
                            ),
                    ),
                    IdeStatusBar(workbench: _workbench),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// Stripes, panels and the editor area of an open project.
class _Workspace extends StatelessWidget {
  const _Workspace({super.key, required this.session});

  final ProjectSession session;

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    final layout = session.layout;
    return ListenableBuilder(
      listenable: layout,
      builder: (context, _) {
        List<ToolWindowSpec> on(ToolWindowSide side) => builtInToolWindows
            .where((t) => layout.sideOf(t.id, t.side) == side)
            .toList();
        Widget? panel(ToolWindowSide side) {
          final id = layout.activeOn(side);
          final spec = id == null ? null : toolWindowById(id);
          if (spec?.builder == null) return null;
          return KeyedSubtree(
            key: ValueKey('tool:$id'),
            child: Container(
              color: c.navigator,
              child: spec!.builder!(context, session),
            ),
          );
        }

        final left = panel(ToolWindowSide.left);
        final right = panel(ToolWindowSide.right);
        final bottom = panel(ToolWindowSide.bottom);
        return Row(
          children: [
            _Stripe(
              session: session,
              side: ToolWindowSide.left,
              specs: on(ToolWindowSide.left),
              bottomSpecs: on(ToolWindowSide.bottom),
            ),
            if (left != null) ...[
              SizedBox(width: layout.sizeOf(ToolWindowSide.left), child: left),
              Splitter(
                axis: Axis.horizontal,
                onDrag: (d) => layout.resize(
                  ToolWindowSide.left,
                  layout.sizeOf(ToolWindowSide.left) + d,
                ),
              ),
            ],
            Expanded(
              child: Column(
                children: [
                  if (!session.trusted) _SafeModeBanner(session: session),
                  Expanded(child: EditorAreaView(session: session)),
                  if (bottom != null) ...[
                    Splitter(
                      axis: Axis.vertical,
                      onDrag: (d) => layout.resize(
                        ToolWindowSide.bottom,
                        layout.sizeOf(ToolWindowSide.bottom) - d,
                      ),
                    ),
                    SizedBox(
                      height: layout.sizeOf(ToolWindowSide.bottom),
                      child: Column(
                        children: [
                          _BottomHeader(session: session),
                          Expanded(child: bottom),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (right != null) ...[
              Splitter(
                axis: Axis.horizontal,
                onDrag: (d) => layout.resize(
                  ToolWindowSide.right,
                  layout.sizeOf(ToolWindowSide.right) - d,
                ),
              ),
              SizedBox(
                width: layout.sizeOf(ToolWindowSide.right),
                child: right,
              ),
            ],
            _Stripe(
              session: session,
              side: ToolWindowSide.right,
              specs: on(ToolWindowSide.right),
            ),
          ],
        );
      },
    );
  }
}

class _SafeModeBanner extends StatelessWidget {
  const _SafeModeBanner({required this.session});
  final ProjectSession session;

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    return Container(
      color: c.warning.withValues(alpha: 0.14),
      padding: const EdgeInsets.symmetric(horizontal: XSpace.s3, vertical: 2),
      child: Row(
        children: [
          Icon(Icons.shield_outlined, size: 16, color: c.warning),
          const SizedBox(width: XSpace.s2),
          const Expanded(
            child: Text(
              'Safe mode: you can read and edit files. Tools, the terminal and code analysis are off until you trust the project.',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          TextButton(
            onPressed: session.trust,
            child: const Text('Trust project'),
          ),
        ],
      ),
    );
  }
}

/// The title row of the bottom panel: its tool windows as tabs.
class _BottomHeader extends StatelessWidget {
  const _BottomHeader({required this.session});
  final ProjectSession session;

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    final layout = session.layout;
    final specs = builtInToolWindows.where(
      (t) =>
          layout.sideOf(t.id, t.side) == ToolWindowSide.bottom &&
          t.builder != null,
    );
    final active = layout.activeOn(ToolWindowSide.bottom);
    return Container(
      height: 30,
      decoration: BoxDecoration(
        color: c.toolbar,
        border: Border(bottom: BorderSide(color: c.border)),
      ),
      child: Row(
        children: [
          for (final spec in specs)
            InkWell(
              onTap: () => layout.open(spec.id, ToolWindowSide.bottom),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: XSpace.s3),
                decoration: BoxDecoration(
                  border: Border(
                    bottom: BorderSide(
                      color: spec.id == active ? c.primary : Colors.transparent,
                      width: 2,
                    ),
                  ),
                ),
                alignment: Alignment.center,
                child: Text(
                  spec.title,
                  style: XType.toolbar.copyWith(
                    color: spec.id == active ? c.textPrimary : c.textSecondary,
                  ),
                ),
              ),
            ),
          const Spacer(),
          IdeIconButton(
            icon: Icons.remove,
            tooltip: 'Hide',
            onPressed: () => layout.hide(ToolWindowSide.bottom),
          ),
        ],
      ),
    );
  }
}

/// A tool-window stripe (spec 044 §1). The left stripe also holds the
/// bottom windows' buttons at its foot, as in Android Studio.
class _Stripe extends StatelessWidget {
  const _Stripe({
    required this.session,
    required this.side,
    required this.specs,
    this.bottomSpecs = const [],
  });

  final ProjectSession session;
  final ToolWindowSide side;
  final List<ToolWindowSpec> specs;
  final List<ToolWindowSpec> bottomSpecs;

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    final services = Services.of(context);
    final keymap = services.ide.keymap;
    Widget button(ToolWindowSpec spec, ToolWindowSide where) {
      final active = session.layout.activeOn(where) == spec.id;
      final count = spec.badge?.call(session) ?? 0;
      final key = keymap.labelOf(IdeActionIds.toolWindow(spec.id));
      return GestureDetector(
        onSecondaryTapUp: (d) async {
          final choice = await showIdeMenu<ToolWindowSide>(
            context,
            d.globalPosition,
            [
              for (final s in ToolWindowSide.values)
                if (s != where) ideMenuItem(s, 'Move to the ${s.name}'),
            ],
          );
          if (choice != null) session.layout.move(spec.id, where, choice);
        },
        child: Stack(
          children: [
            IdeIconButton(
              icon: spec.icon,
              size: 34,
              iconSize: 18,
              active: active,
              tooltip: key == null ? spec.title : '${spec.title} ($key)',
              onPressed: () {
                if (spec.page != null) {
                  session.editors.openView(spec.page!.tab);
                } else {
                  session.layout.toggle(spec.id, where);
                }
              },
            ),
            if (count > 0)
              Positioned(
                right: 2,
                top: 2,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  decoration: BoxDecoration(
                    color: spec.id == 'problems' ? c.error : c.primary,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    count > 99 ? '99+' : '$count',
                    style: const TextStyle(fontSize: 9, color: Colors.white),
                  ),
                ),
              ),
          ],
        ),
      );
    }

    return ListenableBuilder(
      listenable: Listenable.merge([session.git, session.language]),
      builder: (context, _) => Container(
        width: 42,
        decoration: BoxDecoration(
          color: c.toolbar,
          border: Border(
            right: side == ToolWindowSide.left
                ? BorderSide(color: c.border)
                : BorderSide.none,
            left: side == ToolWindowSide.right
                ? BorderSide(color: c.border)
                : BorderSide.none,
          ),
        ),
        padding: const EdgeInsets.symmetric(vertical: XSpace.s1),
        child: Column(
          children: [
            for (final spec in specs)
              Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: button(spec, side),
              ),
            const Spacer(),
            for (final spec in bottomSpecs)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: button(spec, ToolWindowSide.bottom),
              ),
          ],
        ),
      ),
    );
  }
}

/// The menu bar: File, Edit, View, Navigate, Code, Refactor, Build, Run,
/// Git, Tools, Window, Help (spec 044 §3.9). Items are actions.
class _MenuBar extends StatefulWidget {
  const _MenuBar({required this.services, required this.session});

  final StudioServices services;
  final ProjectSession? session;

  @override
  State<_MenuBar> createState() => _MenuBarState();
}

class _MenuBarState extends State<_MenuBar> {
  StudioServices get services => widget.services;
  ProjectSession? get session => widget.session;

  final MenuController _controller = MenuController();
  int _openMenus = 0;

  // The menu bar on screen, for Esc (see [closeOpenMenus]).
  static _MenuBarState? _shown;

  /// Closes an open menu; false when none is open. A menu opened with the
  /// mouse leaves the keyboard where it was (the terminal, say), so Esc
  /// would not reach it otherwise.
  static bool closeOpenMenus() {
    final bar = _shown;
    if (bar == null || !bar.mounted || bar._openMenus <= 0) return false;
    bar._controller.close();
    bar._openMenus = 0;
    return true;
  }

  @override
  void initState() {
    super.initState();
    _shown = this;
  }

  @override
  void dispose() {
    if (_shown == this) _shown = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    final ide = services.ide;
    Widget item(String id, {String? label}) {
      final action = ide.actions[id];
      if (action == null) return const SizedBox.shrink();
      final shortcut = ide.keymap.labelOf(id);
      return MenuItemButton(
        // Compact rows like Android Studio's menus, so long menus fit.
        style: MenuItemButton.styleFrom(
          minimumSize: const Size(200, 28),
          maximumSize: const Size(double.infinity, 28),
          visualDensity: VisualDensity.compact,
          padding: const EdgeInsets.symmetric(horizontal: XSpace.s3),
          textStyle: XType.body,
        ),
        // Checked again on click: the state may have changed meanwhile.
        onPressed: action.enabled
            ? () => unawaited(runIdeAction(context, id))
            : null,
        leadingIcon: Icon(action.icon ?? Icons.circle_outlined, size: 16),
        trailingIcon: shortcut == null
            ? null
            : Text(
                shortcut,
                style: XType.statusMeta.copyWith(color: c.textMuted),
              ),
        child: Text(label ?? action.title),
      );
    }

    // Rebuilt when a menu opens, so greyed items match what is open now.
    Widget menu(String title, List<Widget> children) => SubmenuButton(
      onOpen: () => setState(() => _openMenus++),
      onClose: () => _openMenus = math.max(0, _openMenus - 1),
      menuChildren: children,
      child: Text(title, style: XType.toolbar.copyWith(color: c.textPrimary)),
    );

    const divider = Divider(height: 1);
    final current = session;
    final tasks = current?.projectTasks ?? const <TaskDefinition>[];
    return Container(
      height: 30,
      color: c.toolbar,
      child: Row(
        children: [
          Expanded(
            child: MenuBar(
              controller: _controller,
              style: MenuStyle(
                backgroundColor: WidgetStatePropertyAll(c.toolbar),
                elevation: const WidgetStatePropertyAll(0),
                padding: const WidgetStatePropertyAll(EdgeInsets.zero),
              ),
              children: [
                menu('File', [
                  item(IdeActionIds.openProject),
                  item('file.newProject'),
                  item(IdeActionIds.cloneRepository),
                  item(IdeActionIds.newFile),
                  divider,
                  item(IdeActionIds.save),
                  item(IdeActionIds.saveAll),
                  item(IdeActionIds.closeTab),
                  item(IdeActionIds.reopenClosedTab),
                  divider,
                  item(IdeActionIds.localHistory),
                  item(IdeActionIds.revealInExplorer),
                  item('tools.trust'),
                  divider,
                  item(IdeActionIds.settings),
                  divider,
                  item(IdeActionIds.closeProject),
                ]),
                menu('Edit', [
                  item('edit.undo'),
                  item('edit.redo'),
                  divider,
                  item(IdeActionIds.find),
                  item(IdeActionIds.replace),
                  item(IdeActionIds.findInFiles),
                  item(IdeActionIds.replaceInFiles),
                  divider,
                  item(IdeActionIds.commentLine),
                  item(IdeActionIds.duplicateLine),
                  item(IdeActionIds.deleteLine),
                  item(IdeActionIds.moveLineUp),
                  item(IdeActionIds.moveLineDown),
                ]),
                menu('View', [
                  for (final spec in builtInToolWindows)
                    item(IdeActionIds.toolWindow(spec.id)),
                  divider,
                  item(IdeActionIds.hideAllToolWindows),
                  item(IdeActionIds.splitRight),
                  item(IdeActionIds.splitDown),
                  item(IdeActionIds.unsplit),
                  divider,
                  item('view.classicLayout'),
                ]),
                menu('Navigate', [
                  item(IdeActionIds.searchEverywhere),
                  item(IdeActionIds.findAction),
                  item(IdeActionIds.goToFile),
                  item(IdeActionIds.goToSymbol),
                  item(IdeActionIds.recentFiles),
                  item(IdeActionIds.recentLocations),
                  divider,
                  item(IdeActionIds.goToLine),
                  item(IdeActionIds.fileStructure),
                  item(IdeActionIds.navigateBack),
                  item(IdeActionIds.navigateForward),
                ]),
                menu('Code', [
                  item(IdeActionIds.completion),
                  item(IdeActionIds.quickFix),
                  item(IdeActionIds.quickDoc),
                  item(IdeActionIds.parameterInfo),
                  divider,
                  item(IdeActionIds.goToDefinition),
                  item(IdeActionIds.findUsages),
                  divider,
                  item(IdeActionIds.format),
                  item(IdeActionIds.optimizeImports),
                  divider,
                  item(IdeActionIds.restartAnalysis),
                ]),
                menu('Refactor', [
                  item(IdeActionIds.rename),
                  item(
                    IdeActionIds.quickFix,
                    label: 'Wrap, extract and other actions…',
                  ),
                ]),
                menu('Build', [
                  item('page.${StudioPage.buildRun.name}'),
                  item('page.${StudioPage.signing.name}'),
                  item('page.${StudioPage.iosSettings.name}'),
                  item('page.${StudioPage.appIcon.name}'),
                  item('page.${StudioPage.setupCheck.name}'),
                  divider,
                  item(
                    'page.${StudioPage.release.name}',
                    label: 'Release to App Store…',
                  ),
                  item('page.${StudioPage.archives.name}'),
                  divider,
                  item('task.flutter.clean'),
                  item('task.build_runner.build'),
                  item('task.gen-l10n'),
                ]),
                menu('Run', [
                  item(IdeActionIds.run),
                  item(IdeActionIds.debug),
                  item(IdeActionIds.hotReload),
                  item(IdeActionIds.hotRestart),
                  item(IdeActionIds.stop),
                  divider,
                  item(IdeActionIds.editRunConfigurations),
                  item(IdeActionIds.runTests),
                  divider,
                  item('page.${StudioPage.logs.name}'),
                  item('tools.refreshDevices'),
                ]),
                menu('Git', [
                  item(IdeActionIds.commit),
                  item(IdeActionIds.push),
                  item(IdeActionIds.updateProject),
                  item(IdeActionIds.branches),
                  divider,
                  item(IdeActionIds.gitLog),
                  item(IdeActionIds.showFileHistory),
                  item(IdeActionIds.annotate),
                  item(IdeActionIds.stash),
                  item(IdeActionIds.resolveConflicts),
                  divider,
                  item(IdeActionIds.cloneRepository),
                  item(IdeActionIds.initRepository),
                ]),
                menu('Tools', [
                  item(IdeActionIds.pubGet),
                  item(IdeActionIds.pubUpgrade),
                  item(IdeActionIds.pubOutdated),
                  item('task.dart.fix'),
                  item('task.dart.format'),
                  item('task.flutter.analyze'),
                  item('task.flutter.doctor'),
                  if (tasks.isNotEmpty) ...[
                    divider,
                    SubmenuButton(
                      menuChildren: [
                        for (final t in tasks) item('project.${t.id}'),
                      ],
                      child: const Text('Project scripts'),
                    ),
                  ],
                  if (current != null && externalToolsOf(current).isNotEmpty)
                    SubmenuButton(
                      menuChildren: [
                        for (final t in externalToolsOf(current))
                          item('tool.${t.name}'),
                      ],
                      child: const Text('External tools'),
                    ),
                  divider,
                  item('tools.terminal'),
                  item('tools.openVsCode'),
                  item('tools.openAndroidStudio'),
                  item('tools.externalTools'),
                  item('tools.environment'),
                  item('tools.doctor'),
                ]),
                menu('Window', [
                  item('page.${StudioPage.overview.name}'),
                  item('page.${StudioPage.studioSettings.name}'),
                ]),
                menu('Help', [
                  item('help.requirements'),
                  item(IdeActionIds.findAction, label: 'Find any action…'),
                ]),
              ],
            ),
          ),
          if (current != null)
            Padding(
              padding: const EdgeInsets.only(right: XSpace.s3),
              child: Text(
                '${current.name} – ${p.basename(current.root) == current.name ? current.root : current.name}',
                style: XType.statusMeta.copyWith(color: c.textMuted),
              ),
            ),
        ],
      ),
    );
  }
}

/// Re-export for the classic layout's Destination mapping (tests).
StudioPage pageForDestination(Destination destination) =>
    StudioPage.of(destination);
