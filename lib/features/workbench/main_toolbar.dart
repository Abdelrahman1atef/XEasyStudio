import 'dart:async';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../app/services.dart';
import '../../design_system/design_system.dart';
import '../../src/state/job.dart';
import '../../src/workbench/actions.dart';
import '../run/run_config_dialog.dart';
import '../run/run_controls.dart';
import '../tickets/feedback_dialog.dart';
import '../vcs/vcs_actions.dart';
import 'ide_widgets.dart';
import 'project_session.dart';
import 'welcome_screen.dart';
import 'workbench.dart';

/// The main toolbar (spec 044 §1): project, branch, run configuration,
/// iPhone, Run / Debug / Hot reload / Hot restart / Stop, search, settings.
class MainToolbar extends StatelessWidget {
  const MainToolbar({super.key, required this.workbench});

  final Workbench workbench;

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final c = XTheme.of(context).colors;
    final session = workbench.session;
    final keymap = services.ide.keymap;
    String tip(String title, String id) {
      final key = keymap.labelOf(id);
      return key == null ? title : '$title ($key)';
    }

    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: XSpace.s2),
      decoration: BoxDecoration(
        color: c.toolbar,
        border: Border(bottom: BorderSide(color: c.border)),
      ),
      child: Row(
        children: [
          const XBrand(showName: false),
          const SizedBox(width: XSpace.s2),
          _ProjectButton(workbench: workbench),
          if (session != null) _BranchButton(session: session),
          const Spacer(),
          if (services.requirements.incomplete)
            Padding(
              padding: const EdgeInsets.only(right: XSpace.s2),
              child: TextButton.icon(
                onPressed: () => services.app.openWizard?.call(),
                icon: Icon(
                  Icons.warning_amber_rounded,
                  size: 16,
                  color: c.warning,
                ),
                label: const Text('Setup incomplete'),
              ),
            ),
          if (session != null) ...[
            _RunConfigButton(session: session),
            const SizedBox(width: XSpace.s1),
            const _DeviceButton(),
            const SizedBox(width: XSpace.s2),
            ListenableBuilder(
              listenable: services.jobs,
              builder: (context, _) {
                final running = RunControls.currentRun(session);
                final devTools = RunControls.devToolsUrl(session);
                return Row(
                  children: [
                    IdeIconButton(
                      icon: Icons.play_arrow_rounded,
                      iconSize: 20,
                      color: c.success,
                      tooltip: tip(
                        running == null ? 'Run' : 'Rerun',
                        IdeActionIds.run,
                      ),
                      onPressed: () => runIdeAction(context, IdeActionIds.run),
                    ),
                    IdeIconButton(
                      icon: Icons.bug_report_outlined,
                      tooltip: tip('Debug', IdeActionIds.debug),
                      onPressed: () =>
                          runIdeAction(context, IdeActionIds.debug),
                    ),
                    IdeIconButton(
                      icon: Icons.bolt,
                      color: running == null ? null : c.warning,
                      tooltip: tip('Hot reload', IdeActionIds.hotReload),
                      onPressed: running == null
                          ? null
                          : () => runIdeAction(context, IdeActionIds.hotReload),
                    ),
                    IdeIconButton(
                      icon: Icons.restart_alt,
                      tooltip: tip('Hot restart', IdeActionIds.hotRestart),
                      onPressed: running == null
                          ? null
                          : () =>
                                runIdeAction(context, IdeActionIds.hotRestart),
                    ),
                    IdeIconButton(
                      icon: Icons.stop_rounded,
                      color: running == null ? null : c.error,
                      tooltip: tip('Stop', IdeActionIds.stop),
                      onPressed: running == null
                          ? null
                          : () => runIdeAction(context, IdeActionIds.stop),
                    ),
                    if (devTools != null)
                      IdeIconButton(
                        icon: Icons.insights,
                        tooltip: 'Open Flutter DevTools (debugger, inspector, performance)',
                        onPressed: () => services.launcher.openUrl(devTools),
                      ),
                  ],
                );
              },
            ),
            const SizedBox(width: XSpace.s2),
            Container(width: 1, height: 22, color: c.border),
            const SizedBox(width: XSpace.s2),
          ],
          // spec 047: a problem, a feature idea or a note for the developer.
          if (services.tickets case final sender?)
            IdeIconButton(
              key: const ValueKey('ide-send-feedback'),
              icon: Icons.feedback_outlined,
              tooltip: 'Send feedback: a problem, an idea or a note',
              onPressed: () => showFeedbackDialog(context, sender: sender),
            ),
          IdeIconButton(
            icon: Icons.search,
            tooltip: tip('Search Everywhere', IdeActionIds.searchEverywhere),
            onPressed: () =>
                runIdeAction(context, IdeActionIds.searchEverywhere),
          ),
          IdeIconButton(
            icon: Icons.settings_outlined,
            tooltip: tip('Settings', IdeActionIds.settings),
            onPressed: () => runIdeAction(context, IdeActionIds.settings),
          ),
        ],
      ),
    );
  }
}

class _ToolbarChip extends StatelessWidget {
  const _ToolbarChip({
    required this.icon,
    required this.label,
    this.trailing,
    this.iconColor,
  });

  final IconData icon;
  final String label;
  final Widget? trailing;
  final Color? iconColor;

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    return Container(
      height: 30,
      padding: const EdgeInsets.symmetric(horizontal: XSpace.s2),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(XRadius.sm),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 16, color: iconColor ?? c.textSecondary),
          const SizedBox(width: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 200),
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: XType.toolbar.copyWith(color: c.textPrimary),
            ),
          ),
          ?trailing,
          Icon(Icons.expand_more, size: 16, color: c.textMuted),
        ],
      ),
    );
  }
}

class _ProjectButton extends StatelessWidget {
  const _ProjectButton({required this.workbench});
  final Workbench workbench;

  @override
  Widget build(BuildContext context) {
    final settings = workbench.ide.settings;
    final session = workbench.session;
    return PopupMenuButton<String>(
      tooltip: session?.root ?? 'Open a project',
      onSelected: (value) async {
        switch (value) {
          case '_open':
            await chooseAndOpenProject(context, workbench);
          case '_clone':
            await cloneAndOpen(context, workbench);
          case '_new':
            await newFlutterProject(context, workbench);
          case '_close':
            await workbench.ide.actions.perform(IdeActionIds.closeProject);
          default:
            await openProjectWithTrust(context, workbench, value);
        }
      },
      itemBuilder: (context) => [
        for (final root in settings.recentProjects.take(10))
          if (session == null || root != session.root)
            PopupMenuItem(
              value: root,
              child: Text(
                '${p.basename(root)}   ${p.dirname(root)}',
                overflow: TextOverflow.ellipsis,
              ),
            ),
        const PopupMenuDivider(),
        const PopupMenuItem(value: '_open', child: Text('Open…')),
        const PopupMenuItem(value: '_clone', child: Text('Clone repository…')),
        const PopupMenuItem(value: '_new', child: Text('New Flutter project…')),
        if (session != null)
          const PopupMenuItem(value: '_close', child: Text('Close project')),
      ],
      child: _ToolbarChip(
        icon: session == null
            ? Icons.folder_open
            : (session.trusted ? Icons.folder : Icons.shield_outlined),
        label: session?.name ?? 'No project',
      ),
    );
  }
}

class _BranchButton extends StatelessWidget {
  const _BranchButton({required this.session});
  final ProjectSession session;

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    return ListenableBuilder(
      listenable: session.git,
      builder: (context, _) {
        final git = session.git;
        if (!git.isRepo) {
          return TextButton(
            onPressed: () => initRepository(context, session),
            child: Text(
              git.gitMissing ? 'git not found' : 'Version control…',
              style: XType.toolbar.copyWith(color: c.textSecondary),
            ),
          );
        }
        final status = git.status;
        final name =
            status.branch ??
            (status.oid == null
                ? 'no commits'
                : 'detached ${status.oid!.substring(0, 7)}');
        final keymap = Services.of(context).ide.keymap;
        String tip(String title, String id) {
          final key = keymap.labelOf(id);
          return key == null ? title : '$title ($key)';
        }

        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Tooltip(
              message: 'Git branches and actions',
              waitDuration: const Duration(milliseconds: 500),
              child: InkWell(
                onTap: () => showBranchesPopup(context, session),
                borderRadius: BorderRadius.circular(XRadius.sm),
                child: _ToolbarChip(
                  icon: Icons.call_split,
                  label: name,
                  iconColor: git.operationInProgress != null ? c.warning : null,
                  trailing: status.ahead + status.behind == 0
                      ? null
                      : Padding(
                          padding: const EdgeInsets.only(left: 6),
                          child: Text(
                            '${status.ahead > 0 ? '↑${status.ahead}' : ''}${status.behind > 0 ? ' ↓${status.behind}' : ''}',
                            style: XType.statusMeta.copyWith(color: c.info),
                          ),
                        ),
                ),
              ),
            ),
            // Android Studio's quick git buttons: Update, Commit, Push.
            IdeIconButton(
              icon: Icons.south_west,
              color: c.info,
              tooltip: tip('Update Project', IdeActionIds.updateProject),
              onPressed: () =>
                  runIdeAction(context, IdeActionIds.updateProject),
            ),
            IdeIconButton(
              icon: Icons.check,
              color: c.success,
              tooltip: tip('Commit', IdeActionIds.commit),
              onPressed: () => runIdeAction(context, IdeActionIds.commit),
            ),
            IdeIconButton(
              icon: Icons.north_east,
              color: c.success,
              tooltip: tip('Push', IdeActionIds.push),
              onPressed: () => runIdeAction(context, IdeActionIds.push),
            ),
          ],
        );
      },
    );
  }
}

class _RunConfigButton extends StatelessWidget {
  const _RunConfigButton({required this.session});
  final ProjectSession session;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session.runConfigs,
    builder: (context, _) {
      final store = session.runConfigs;
      final selected = store.selected;
      return PopupMenuButton<String>(
        tooltip: 'Run configuration',
        onSelected: (value) {
          if (value == '_edit') {
            unawaited(showRunConfigurations(context, session));
          } else {
            store.select(value);
          }
        },
        itemBuilder: (context) => [
          for (final cfg in store.configurations)
            PopupMenuItem(
              value: cfg.name,
              child: Text(
                '${cfg.name}  (${cfg.mode.name}${cfg.flavor == null ? '' : ', ${cfg.flavor}'})',
              ),
            ),
          const PopupMenuDivider(),
          const PopupMenuItem(
            value: '_edit',
            child: Text('Edit configurations…'),
          ),
        ],
        child: _ToolbarChip(
          icon: Icons.flutter_dash,
          label: selected == null
              ? 'Add configuration'
              : '${selected.name} (${selected.mode.name})',
        ),
      );
    },
  );
}

class _DeviceButton extends StatelessWidget {
  const _DeviceButton();

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final c = XTheme.of(context).colors;
    return ListenableBuilder(
      listenable: Listenable.merge([services.devices, services.settings]),
      builder: (context, _) {
        final devices = services.devices;
        final selected = devices.selected;
        return PopupMenuButton<String>(
          tooltip: 'iPhone to run on',
          onSelected: (udid) =>
              udid == '_refresh' ? devices.refresh() : devices.select(udid),
          itemBuilder: (context) => [
            for (final d in devices.devices ?? const [])
              PopupMenuItem(
                value: d.udid,
                child: Text('${d.name} · iOS ${d.osVersion ?? '?'}'),
              ),
            const PopupMenuDivider(),
            const PopupMenuItem(value: '_refresh', child: Text('Refresh')),
          ],
          child: _ToolbarChip(
            icon: devices.serviceDown ? Icons.usb_off : Icons.phone_iphone,
            iconColor: devices.serviceDown
                ? c.warning
                : (selected == null ? c.textMuted : c.success),
            label:
                selected?.name ??
                (devices.refreshing ? 'Looking…' : 'No iPhone'),
          ),
        );
      },
    );
  }
}

/// Whether a job is the toolbar's run (for the status bar).
bool isRunJob(Job job) =>
    job.title.startsWith('Run ') || job.title.startsWith('Debug ');
