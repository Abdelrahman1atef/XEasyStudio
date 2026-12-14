import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../design_system/design_system.dart';
import '../features/build/build_run_page.dart';
import '../features/common/job_views.dart';
import '../features/common/project_folder.dart';
import '../features/common/readiness_views.dart';
import '../features/devices/device_screen_panel.dart';
import '../features/devices/phone_mode_switch.dart';
import '../features/icons/icons_page.dart';
import '../features/licence/licence_views.dart';
import '../features/logs/logs_debug_page.dart';
import '../features/onboarding/engine_update_banner.dart';
import '../features/onboarding/requirements_checklist.dart';
import '../features/onboarding/studio_update_banner.dart';
import '../features/overview/overview_page.dart';
import '../features/project/project_page.dart';
import '../features/release/archives_page.dart';
import '../features/release/release_page.dart';
import '../features/settings/settings_page.dart';
import '../features/signing/signing_page.dart';
import '../features/tickets/feedback_dialog.dart';
import '../src/licence/entitlements.dart';
import '../src/state/job.dart';
import '../src/state/readiness.dart';
import 'app_controller.dart';
import 'quick_commands.dart';
import 'services.dart';

/// Label, icon and shortcut of each destination.
extension DestinationLook on Destination {
  String get label => switch (this) {
    Destination.overview => 'Overview',
    Destination.build => 'Build & Run',
    Destination.signing => 'Signing',
    Destination.logs => 'Logs & Debug',
    Destination.project => 'Project',
    Destination.icons => 'App icon',
    Destination.release => 'Release',
    Destination.archives => 'Archives',
    Destination.settings => 'Settings',
  };

  IconData get icon => switch (this) {
    Destination.overview => Icons.space_dashboard_outlined,
    Destination.build => Icons.play_circle_outline,
    Destination.signing => Icons.verified_user_outlined,
    Destination.logs => Icons.receipt_long_outlined,
    Destination.project => Icons.tune_outlined,
    Destination.icons => Icons.apps,
    Destination.release => Icons.rocket_launch_outlined,
    Destination.archives => Icons.archive_outlined,
    Destination.settings => Icons.settings_outlined,
  };

  String get shortcut => switch (this) {
    Destination.logs => 'Ctrl+L',
    Destination.settings => 'Ctrl+,',
    _ => 'Ctrl+${index + 1}',
  };
}

/// The XCross Studio window (design system Â§5).
class StudioShell extends StatefulWidget {
  const StudioShell({super.key, this.startupChecks = true});

  /// Run the doctor, read the version and list devices on start.
  final bool startupChecks;

  /// Below this width the sidebar becomes an icon rail (Â§5.2).
  static const wideBreakpoint = 1100.0;

  @override
  State<StudioShell> createState() => _StudioShellState();
}

class _StudioShellState extends State<StudioShell> with WidgetsBindingObserver {
  late StudioServices _services;
  StudioServices? _servicesOrNull;
  void _licenceNotice() {
    final notice = _services.licence.notice;
    if (notice == null || !mounted) return;
    _services.licence.clearNotice();
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(notice),
        action: SnackBarAction(
          label: 'Licence',
          onPressed: () => _go(Destination.settings),
        ),
      ),
    );
  }
  // pass right away instead of waiting for the next scheduled check.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _servicesOrNull?.licence.onWindowFocused();
      // Back at the window: a newer engine may have been released meanwhile.
      if (widget.startupChecks) {
        _servicesOrNull?.setupCoordinator.windowFocused();
        _servicesOrNull?.studioUpdater?.check(ifStale: true);
      }
    }
  }

  @override
  void dispose() {
    _servicesOrNull?.setupCoordinator.stop();
    WidgetsBinding.instance.removeObserver(this);
    _servicesOrNull?.licence.removeListener(_licenceNotice);
    _servicesOrNull?.deviceScreen.removeListener(_onDeviceScreen);
    super.dispose();
  }

  int _screenRequests = 0;

  /// Feature 048: an iPhone connected and the setting is on: show its screen.
  void _onDeviceScreen() {
    final requests = _services.deviceScreen.openRequests;
    if (requests == _screenRequests) return;
    _screenRequests = requests;
    final screen = _services.deviceScreen;
    // A narrow window has no room for the dock: use the screen's own window.
    if (MediaQuery.sizeOf(context).width < 1100 && screen.windows != null) {
      unawaited(screen.popOut());
    } else {
      screen.panelOpen.value = true;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final previous = _servicesOrNull;
    _services = Services.of(context);
    _servicesOrNull = _services;
    if (previous != _services) {
      previous?.licence.removeListener(_licenceNotice);
      _services.licence.addListener(_licenceNotice);
      previous?.deviceScreen.removeListener(_onDeviceScreen);
      _screenRequests = _services.deviceScreen.openRequests;
      _services.deviceScreen.addListener(_onDeviceScreen);
    }
    _services.app.openWizard = () => showRequirementsChecklist(context);
    _services.app.openConsole = () {
      if (!_services.settings.consoleOpen) {
        _services.settings.update((s) => s.consoleOpen = true);
      }
    };
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !widget.startupChecks) return;
      final services = Services.of(context);
      // spec 045: checks, the setup page and engine updates, shared with the
      // IDE layout.
      unawaited(
        services.setupCoordinator.start(
          startupChecks: widget.startupChecks,
          openSetup: () async {
            if (mounted) await showRequirementsChecklist(context);
          },
        ),
      );
      unawaited(services.studioUpdater?.check());
    });
  }

  void _go(Destination destination) => _services.app.go(destination);

  void _toggleConsole() =>
      _services.settings.update((s) => s.consoleOpen = !s.consoleOpen);

  List<QuickCommand> _quickCommands() {
    final services = _services;
    return [
      for (final d in Destination.values)
        QuickCommand('Go to ${d.label}', d.icon, () => _go(d)),
      QuickCommand(
        'Run checks (flutter doctor)',
        Icons.health_and_safety_outlined,
        services.readiness.runDoctor,
      ),
      QuickCommand('Refresh devices', Icons.refresh, services.devices.refresh),
      QuickCommand(
        'Open requirements',
        Icons.checklist_rtl_outlined,
        () => showRequirementsChecklist(context),
      ),
      QuickCommand('Show or hide the console', Icons.terminal, _toggleConsole),
      if (services.tickets case final sender?)
        QuickCommand(
          'Send feedback (problem, idea or note)',
          Icons.feedback_outlined,
          () => showFeedbackDialog(context, sender: sender),
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.comma, control: true): () =>
            _go(Destination.settings),
        const SingleActivator(LogicalKeyboardKey.keyL, control: true): () =>
            _go(Destination.logs),
        const SingleActivator(LogicalKeyboardKey.keyJ, control: true):
            _toggleConsole,
        const SingleActivator(LogicalKeyboardKey.keyK, control: true): () =>
            showQuickCommands(context, _quickCommands()),
        for (final (i, key) in [
          LogicalKeyboardKey.digit1,
          LogicalKeyboardKey.digit2,
          LogicalKeyboardKey.digit3,
          LogicalKeyboardKey.digit4,
          LogicalKeyboardKey.digit5,
          LogicalKeyboardKey.digit6,
          LogicalKeyboardKey.digit7,
          LogicalKeyboardKey.digit8,
          LogicalKeyboardKey.digit9,
        ].indexed)
          SingleActivator(key, control: true): () => _go(Destination.values[i]),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          body: ListenableBuilder(
            listenable: Listenable.merge([
              services.app,
              services.settings,
              services.readiness,
              services.jobs,
              services.devices,
              services.projectHealth,
              services.licence,
              services.requirements,
            ]),
            builder: (context, _) => LayoutBuilder(
              builder: (context, constraints) {
                final wide = constraints.maxWidth >= StudioShell.wideBreakpoint;
                return XAppShell(
                  topBar: _TopBar(
                    compact: !wide,
                    onQuickCommands: () =>
                        showQuickCommands(context, _quickCommands()),
                  ),
                  sidebar: _Sidebar(compact: !wide),
                  // refused after the click. Every Pro feature unlocks together
                  // (Entitlements.allows is by tier), so one reason covers all.
                  // Feature 048: the Device screen docks on the right.
                  body: DeviceScreenDock(
                    child: Column(
                      children: [
                        // A newer engine is released: one click to update.
                        EngineUpdateBanner(
                          requirements: services.requirements,
                          taskRunning: services.jobs.anyRunning,
                        ),
                        StudioUpdateBanner(updater: services.studioUpdater),
                        Expanded(
                          child: XLockScope(
                            // An engine the app may not use, or one with a
                            // newer release, also locks these actions, with
                            // its reason (the jobs refuse them too).
                            reason:
                                proReason(
                                  services.licence,
                                  ProFeature.buildRun,
                                ) ??
                                services.readiness.engineProblem ??
                                services.requirements.engineUpdateReason,
                            child: IndexedStack(
                              index: services.app.destination.index,
                              children: [
                                const OverviewPage(),
                                const BuildRunPage(),
                                const SigningPage(),
                                const LogsDebugPage(),
                                const ProjectPage(),
                                const IconsPage(),
                                const ReleasePage(),
                                const ArchivesPage(),
                                const SettingsPage(),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  dock: _ConsoleDock(maxHeight: constraints.maxHeight * 0.6),
                  statusBar: _StatusBar(compact: !wide),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({required this.onQuickCommands, required this.compact});

  final VoidCallback onQuickCommands;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final c = XTheme.of(context).colors;
    final project = services.settings.projectPath;
    final device = services.devices.selected;
    final devices = services.devices.devices ?? const [];
    final projectName = project == null
        ? 'No project'
        : project.split(RegExp(r'[\\/]')).where((s) => s.isNotEmpty).last;
    return Container(
      height: 52,
      color: c.surface,
      padding: const EdgeInsets.symmetric(horizontal: XSpace.s4),
      child: Row(
        children: [
          XBrand(showName: !compact),
          SizedBox(width: compact ? XSpace.s3 : XSpace.s6),
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: Tooltip(
                    message: project == null
                        ? 'Choose the Flutter project folder'
                        : '$project\nClick to choose another folder',
                    child: ActionChip(
                      key: const ValueKey('project-chip'),
                      avatar: const Icon(Icons.folder_outlined, size: 16),
                      label: Text(
                        'Project: $projectName',
                        overflow: TextOverflow.ellipsis,
                      ),
                      onPressed: () => chooseProject(services),
                    ),
                  ),
                ),
                if (services.projectHealth.count > 0) ...[
                  const SizedBox(width: XSpace.s2),
                  Tooltip(
                    message: services.projectHealth.items.first.title,
                    child: ActionChip(
                      key: const ValueKey('todo-chip'),
                      avatar: Icon(
                        Icons.error_outline,
                        size: 16,
                        color: c.warning,
                      ),
                      label: Text('${services.projectHealth.count} to do'),
                      onPressed: () => services.app.goProject(
                        services.projectHealth.items.first.tab,
                      ),
                    ),
                  ),
                ],
                const SizedBox(width: XSpace.s2),
                Flexible(
                  child: PopupMenuButton<String>(
                    tooltip: 'Choose the iPhone',
                    onSelected: (udid) {
                      if (udid == '_refresh') {
                        services.devices.refresh();
                      } else if (udid == '_devices') {
                        services.app.go(Destination.build);
                      } else if (udid == '_screen') {
                        showDeviceScreen(context);
                      } else {
                        services.devices.select(udid);
                      }
                    },
                    itemBuilder: (context) => [
                      for (final d in devices)
                        PopupMenuItem(
                          value: d.udid,
                          child: Text('${d.name} Â· iOS ${d.osVersion ?? '?'}'),
                        ),
                      const PopupMenuItem(
                        value: '_refresh',
                        child: Text('Refresh'),
                      ),
                      const PopupMenuItem(
                        value: '_devices',
                        child: Text('Open iPhones (Build & Run)'),
                      ),
                      const PopupMenuItem(
                        value: '_screen',
                        child: Text('Show iPhone screen'),
                      ),
                    ],
                    // Feature 017: a live badge (green: connected, grey:
                    // none, warning: the device service is down).
                    // Feature 048: an iPhone in Smooth mode is not listed by
                    // Apple's device service; the screen helper finds it.
                    child: ListenableBuilder(
                      listenable: services.deviceScreen,
                      builder: (context, _) {
                        final smooth =
                            device == null &&
                            services.deviceScreen.smoothDevices.isNotEmpty;
                        return Chip(
                          key: const ValueKey('device-badge'),
                          avatar: Icon(
                            services.devices.serviceDown && !smooth
                                ? Icons.usb_off
                                : Icons.phone_iphone,
                            size: 16,
                            color: services.devices.serviceDown && !smooth
                                ? c.warning
                                : device == null && !smooth
                                ? c.textMuted
                                : c.success,
                          ),
                          label: Text(
                            services.devices.serviceDown && !smooth
                                ? 'Device service not reachable'
                                : device != null
                                ? 'iPhone: ${device.name}'
                                : smooth
                                ? 'iPhone (Smooth mirror)'
                                : services.devices.refreshing
                                ? 'iPhone: lookingâ€¦'
                                : 'Plug in an iPhone',
                            overflow: TextOverflow.ellipsis,
                          ),
                        );
                      },
                    ),
                  ),
                ),
                // Standard or Smooth mirror: the one place the driver changes.
                const SizedBox(width: XSpace.s2),
                const PhoneModeSwitch(),
              ],
            ),
          ),
          if (services.requirements.incomplete)
            Padding(
              padding: const EdgeInsets.only(right: XSpace.s2),
              child: compact
                  ? XIconButton(
                      icon: Icons.warning_amber_rounded,
                      tooltip: 'Setup incomplete: open Requirements',
                      destructive: true,
                      onPressed: () => services.app.openWizard?.call(),
                    )
                  : XButton(
                      label: 'Setup incomplete',
                      icon: Icons.warning_amber_rounded,
                      variant: XButtonVariant.text,
                      disabledReason: 'Open Requirements to finish setup.',
                      onPressed: () => services.app.openWizard?.call(),
                    ),
            ),
          // spec 047: a problem, a feature idea or a note for the developer.
          if (services.tickets case final sender?)
            Padding(
              padding: const EdgeInsets.only(right: XSpace.s2),
              child: XIconButton(
                key: const ValueKey('send-feedback'),
                icon: Icons.feedback_outlined,
                tooltip: 'Send feedback: a problem, an idea or a note',
                onPressed: () => showFeedbackDialog(context, sender: sender),
              ),
            ),
          if (compact)
            XIconButton(
              icon: Icons.bolt_outlined,
              tooltip: 'Quick commands (Ctrl+K)',
              onPressed: onQuickCommands,
            )
          else
            XButton(
              label: 'Quick commands  Ctrl+K',
              icon: Icons.bolt_outlined,
              variant: XButtonVariant.secondary,
              onPressed: onQuickCommands,
            ),
        ],
      ),
    );
  }
}

class _Sidebar extends StatelessWidget {
  const _Sidebar({required this.compact});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final c = XTheme.of(context).colors;
    return Container(
      width: compact ? 68 : 224,
      color: c.surface,
      padding: const EdgeInsets.symmetric(
        horizontal: XSpace.s2,
        vertical: XSpace.s3,
      ),
      child: Column(
        children: [
          for (final d in Destination.values)
            Padding(
              padding: const EdgeInsets.only(bottom: XSpace.s1),
              child: XSidebarItem(
                icon: d.icon,
                label: d.label,
                compact: compact,
                shortcut: d.shortcut,
                badge: d == Destination.project
                    ? services.projectHealth.count
                    : 0,
                selected: services.app.destination == d,
                onTap: () => services.app.go(d),
              ),
            ),
        ],
      ),
    );
  }
}

class _ConsoleDock extends StatelessWidget {
  const _ConsoleDock({required this.maxHeight});

  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final settings = services.settings;
    final jobs = services.jobs.jobs;
    final chosen = services.app.consoleJob;
    final Job? job = jobs.contains(chosen) ? chosen : jobs.lastOrNull;
    final running = jobs.where((j) => j.isRunning).length;
    return XConsoleDock(
      open: settings.consoleOpen,
      height: settings.consoleHeight,
      maxHeight: maxHeight < 160 ? 160 : maxHeight,
      onToggle: () => settings.update((s) => s.consoleOpen = !s.consoleOpen),
      onResize: (h) => settings.update((s) => s.consoleHeight = h),
      title: Row(
        children: [
          const Text('Console'),
          const SizedBox(width: XSpace.s3),
          if (job != null) ...[
            XStatusBadge(
              status: statusOf(job),
              compact: true,
              label: job.title,
            ),
            if (running > 0) ...[
              const SizedBox(width: XSpace.s3),
              Text('$running running'),
            ],
          ] else
            const Text('No commands yet'),
        ],
      ),
      actions: [
        if (job != null && job.isRunning)
          XIconButton(
            icon: Icons.stop_circle_outlined,
            tooltip: 'Stop ${job.title}',
            destructive: true,
            onPressed: job.cancel,
          ),
        if (job != null)
          XIconButton(
            icon: Icons.copy,
            tooltip: 'Copy output',
            onPressed: () => Clipboard.setData(
              ClipboardData(
                text: [for (final l in job.lines) l.text].join('\n'),
              ),
            ),
          ),
        if (jobs.length > 1)
          PopupMenuButton<Job>(
            tooltip: 'Choose a command',
            icon: const Icon(Icons.list, size: 18),
            onSelected: (j) => services.app.showJob(j),
            itemBuilder: (context) => [
              for (final j in jobs.reversed.take(20))
                PopupMenuItem(value: j, child: Text(j.title)),
            ],
          ),
        XIconButton(
          icon: Icons.open_in_new,
          tooltip: 'Open in Logs & Debug',
          onPressed: () => services.app.go(Destination.logs),
        ),
      ],
      child: job == null
          ? const Center(
              child: XNote('Commands you start appear here with their output.'),
            )
          : JobConsole(
              job: job,
              height: null,
              input: true,
              showTitle: false,
              showHeader: false,
            ),
    );
  }
}

class _StatusBar extends StatelessWidget {
  const _StatusBar({required this.compact});

  final bool compact;

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final c = XTheme.of(context).colors;
    final readiness = services.readiness;
    final running = services.jobs.jobs.where((j) => j.isRunning).length;
    XStatusBadge badge(String name, AreaHealth area) => XStatusBadge(
      compact: true,
      status: statusOfHealth(area.health),
      label:
          '$name ${switch (area.health) {
            Health.ok => 'ready',
            Health.warning => 'needs attention',
            Health.failed => 'failed',
            Health.checking => 'checking',
            Health.unknown => 'not checked',
          }}',
    );
    return Container(
      height: 30,
      color: c.surface,
      padding: const EdgeInsets.symmetric(horizontal: XSpace.s4),
      child: Row(
        children: [
          Expanded(
            child: Row(
              children: [
                Flexible(child: badge('Toolchain', readiness.toolchain)),
                const SizedBox(width: XSpace.s4),
                Flexible(child: badge('Signing', readiness.signing)),
                const SizedBox(width: XSpace.s4),
                Flexible(child: badge('Device', readiness.device)),
              ],
            ),
          ),
          Tooltip(
            message: 'Licence',
            child: InkWell(
              onTap: () => services.app.go(Destination.settings),
              child: XStatusBadge(
                compact: true,
                status: licenceBadgeStatus(services.licence.effective),
                label: licenceBadgeLabel(
                  services.licence.effective,
                  DateTime.now().toUtc(),
                ),
              ),
            ),
          ),
          const SizedBox(width: XSpace.s4),
          if (running > 0) ...[
            Flexible(
              child: XStatusBadge(
                compact: true,
                status: XStatus.running,
                label: '$running task${running == 1 ? '' : 's'} running',
              ),
            ),
            const SizedBox(width: XSpace.s4),
          ],
          if (!compact)
            Text(
              readiness.cliVersion ?? 'xcross version unknown',
              overflow: TextOverflow.ellipsis,
              style: XType.support.copyWith(color: c.textMuted),
            ),
        ],
      ),
    );
  }
}
