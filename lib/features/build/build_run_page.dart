import '../licence/licence_views.dart';
import '../../src/licence/entitlements.dart';

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../../app/services.dart';
import '../devices/device_panels.dart';
import '../../design_system/design_system.dart';
import '../../src/cli/xcross_commands.dart';
import '../../src/cli/xcross_events.dart';
import '../../src/state/job.dart';
import '../../src/state/project_info.dart';
import '../../app/app_controller.dart';
import '../common/attention_widgets.dart';
import '../common/flutter_sdk_fix.dart';
import '../common/job_views.dart';
import '../signing/team_key.dart';

/// Build & Run (Â§6.2, with the Devices page merged in): the iPhone, then
/// build, sign, install and launch with every step the CLI reports visible,
/// then installing an .ipa and the apps on the iPhone.
class BuildRunPage extends StatefulWidget {
  const BuildRunPage({super.key});

  @override
  State<BuildRunPage> createState() => _BuildRunPageState();
}

class _BuildRunPageState extends State<BuildRunPage> {
  ProjectInfo? _info;
  String? _loadedFor;
  Job? _job;
  Job? _check;
  Job? _iconCheck;
  IconsCheckReport? _iconReport;
  String? _iconCheckedFor;

  /// Installing the .ipa the last build made, from its result.
  Job? _installBuilt;

  /// Starts a build or run job; a build that makes an .ipa makes it the one
  /// "Install an app" offers.
  Job _start(String title, List<String> command, String? project) {
    final services = Services.of(context);
    final job = services.jobs.run(
      title,
      command,
      workingDirectory: project,
      structured: true,
    );
    _installBuilt = null;
    unawaited(
      job.done.then((status) {
        if (status != JobStatus.succeeded || !mounted) return;
        final ipa = job.artifact('ipa') ?? _newestIpa();
        if (ipa != null) services.settings.update((s) => s.lastIpa = ipa);
      }),
    );
    return job;
  }

  BuildMode _mode = BuildMode.release;
  bool _ipa = true;
  final _buildName = TextEditingController();
  final _buildNumber = TextEditingController();

  @override
  void dispose() {
    _buildName.dispose();
    _buildNumber.dispose();
    super.dispose();
  }

  Future<void> _load(String? path) async {
    _loadedFor = path;
    if (path == null) {
      setState(() => _info = null);
      return;
    }
    final info = await ProjectInfo.read(path);
    if (mounted && _loadedFor == path) setState(() => _info = info);
  }

  Future<void> _checkIcons(String? path) async {
    _iconCheckedFor = path;
    _iconReport = null;
    if (path == null) {
      if (mounted) setState(() => _iconCheck = null);
      return;
    }
    IconsCheckReport? report;
    final job = Services.of(context).jobs.run(
      'Check the app icon before building',
      XcrossCommands.iconsCheck(),
      workingDirectory: path,
      onEvent: (event) {
        if (event is IconsCheckReport) report = event;
      },
    );
    if (mounted && _loadedFor == path) setState(() => _iconCheck = job);
    await job.done;
    if (!mounted || _loadedFor != path) return;
    setState(() => _iconReport = report);
  }

  /// Newest `.ipa` in the output folder (for CLIs without `artifact` events).
  String? _newestIpa() {
    final info = _info;
    if (info == null) return null;
    final dir = Directory(info.outputDirectory);
    if (!dir.existsSync()) return null;
    final ipas = dir.listSync().whereType<File>().where(
      (f) => f.path.endsWith('.ipa'),
    );
    if (ipas.isEmpty) return null;
    return (ipas.toList()..sort(
          (a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()),
        ))
        .first
        .path;
  }

  List<String> _runCommand(String? udid) =>
      XcrossCommands.run(mode: _mode, udid: udid);

  List<String> _buildCommand() => XcrossCommands.build(
    mode: _mode,
    ipa: _ipa,
    buildName: _buildName.text,
    buildNumber: _buildNumber.text,
  );

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final settings = services.settings;
    return ListenableBuilder(
      // services.app: Overview's "Build & Run" asks this page to start a run.
      // The jobs: their buttons show "running" until the job ends.
      listenable: Listenable.merge([
        settings,
        services.devices,
        services.app,
        ?_job,
        ?_check,
        ?_installBuilt,
      ]),
      builder: (context, _) {
        if (_loadedFor != settings.projectPath) _load(settings.projectPath);
        final info = _info;
        final project = settings.projectPath;
        if (project != _iconCheckedFor) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && project != _iconCheckedFor) {
              unawaited(_checkIcons(project));
            }
          });
        }
        final ready = info?.isFlutterProject ?? false;
        final device = services.devices.selected;
        final legacy = device?.legacy ?? false;
        if (legacy && _mode == BuildMode.debug) _mode = BuildMode.release;
        final running = _job?.isRunning ?? false;
        final reason = !ready
            ? 'Open a Flutter project first (Overview).'
            : (running ? 'A build is running.' : null);
        final teamKey = teamKeyMissingReason(services.readiness.savedSignIn);
        // knows the project; with something missing it only shows the reasons.
        if (services.app.buildRunRequested &&
            (project == null || info != null)) {
          services.app.buildRunRequested = false;
          if (reason == null && teamKey == null && device != null) {
            final mode = _mode;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              setState(
                () => _job = _start(
                  'Run (${mode.name})',
                  _runCommand(settings.udid),
                  project,
                ),
              );
            });
          }
        }
        return WorkspaceLayout(
          title: 'Build & Run',
          banner: const ProUpgradeCallout(
            feature: ProFeature.buildRun,
            what: 'Build & Run',
          ),
          subtitle:
              'Your iPhone, and building, installing and launching your '
              'Flutter app on it.',
          actions: [
            XButton(
              label: 'Refresh iPhones',
              icon: Icons.refresh,
              variant: XButtonVariant.secondary,
              loading: services.devices.refreshing,
              loadingLabel: 'Lookingâ€¦',
              onPressed: services.devices.refresh,
            ),
            XButton(
              label: 'Check project',
              icon: Icons.fact_check_outlined,
              variant: XButtonVariant.text,
              loading: _check?.isRunning ?? false,
              loadingLabel: 'Checkingâ€¦',
              disabledReason: 'Open a Flutter project first.',
              onPressed: !ready
                  ? null
                  : () => setState(
                      () => _check = services.jobs.run(
                        'Flutter doctor',
                        XcrossCommands.flutterDoctor(),
                        workingDirectory: project,
                        structured: true,
                      ),
                    ),
            ),
          ],
          children: [
            // Features 027 and 028: what to settle before building.
            const AttentionList(title: 'Before you build'),
            _IconPreflight(
              job: _iconCheck,
              report: _iconReport,
              onCheck: project == null
                  ? null
                  : () => unawaited(_checkIcons(project)),
              onOpen: () => services.app.go(Destination.icons),
            ),
            const XSectionTitle('iPhone'),
            const IPhoneSection(),
            const XSectionTitle('Build'),
            XCard(
              title: 'Project',
              child: XFilePickerField(
                label: 'Flutter project folder',
                value: project,
                error: info != null && !info.isFlutterProject
                    ? 'Not a Flutter project with an ios/ folder.'
                    : null,
                hint: info?.name == null
                    ? null
                    : '${info!.name} ${info.version ?? ''} Â· '
                          '${info.bundleId ?? 'bundle id not found'}',
                onChanged: (path) =>
                    settings.update((s) => s.projectPath = path),
              ),
            ),
            XCard(
              title: 'Options',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Wrap(
                    spacing: XSpace.s4,
                    runSpacing: XSpace.s3,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      SegmentedButton<BuildMode>(
                        segments: [
                          ButtonSegment(
                            value: BuildMode.debug,
                            label: const Text('Debug'),
                            enabled: !legacy,
                            tooltip: legacy
                                ? 'iOS 15/16: debug needs a debugger'
                                : null,
                          ),
                          const ButtonSegment(
                            value: BuildMode.profile,
                            label: Text('Profile'),
                          ),
                          const ButtonSegment(
                            value: BuildMode.release,
                            label: Text('Release'),
                          ),
                        ],
                        selected: {_mode},
                        onSelectionChanged: (m) =>
                            setState(() => _mode = m.first),
                      ),
                      FilterChip(
                        label: const Text('.ipa file'),
                        selected: _ipa,
                        onSelected: (v) => setState(() => _ipa = v),
                      ),
                      XTextField(
                        controller: _buildName,
                        label: 'Version (optional)',
                        width: 170,
                        onChanged: (_) => setState(() {}),
                      ),
                      XTextField(
                        controller: _buildNumber,
                        label: 'Build no. (optional)',
                        width: 160,
                        onChanged: (_) => setState(() {}),
                      ),
                    ],
                  ),
                  const SizedBox(height: XSpace.s3),
                  XCheckRow(
                    status: device == null
                        ? XStatus.warning
                        : (legacy ? XStatus.warning : XStatus.ready),
                    label: device == null
                        ? 'No iPhone selected'
                        : 'iPhone: ${device.name}',
                    detail: device == null
                        ? 'Build works without one; Build & Run needs it '
                              '(iPhone, above).'
                        : 'iOS ${device.osVersion ?? '?'} Â· '
                              '${device.connection.toUpperCase()}'
                              '${legacy ? ' Â· release/profile only (no '
                                        'debugger on iOS 15/16)' : ''}',
                  ),
                  const SizedBox(height: XSpace.s3),
                  XCommandPreview(
                    label: 'Build & Run',
                    arguments: _runCommand(settings.udid),
                    workingDirectory: project,
                  ),
                  const SizedBox(height: XSpace.s2),
                  XCommandPreview(
                    label: _ipa ? 'Build IPA' : 'Build .app',
                    arguments: _buildCommand(),
                    workingDirectory: project,
                  ),
                  const SizedBox(height: XSpace.s4),
                  Wrap(
                    spacing: XSpace.s2,
                    runSpacing: XSpace.s2,
                    children: [
                      XButton(
                        label: 'Build & Run',
                        gated: true,
                        icon: Icons.play_arrow,
                        loading: running && _job!.title.startsWith('Run'),
                        loadingLabel: 'Runningâ€¦',
                        disabledReason:
                            reason ??
                            teamKey ??
                            (device == null ? 'Select an iPhone first.' : null),
                        onPressed:
                            reason != null || teamKey != null || device == null
                            ? null
                            : () => setState(
                                () => _job = _start(
                                  'Run (${_mode.name})',
                                  _runCommand(settings.udid),
                                  project,
                                ),
                              ),
                      ),
                      XButton(
                        gated: true,
                        label: _ipa ? 'Build IPA' : 'Build .app',
                        icon: Icons.build_outlined,
                        variant: XButtonVariant.secondary,
                        loading: running && _job!.title.startsWith('Build'),
                        loadingLabel: 'Buildingâ€¦',
                        disabledReason: reason,
                        onPressed: reason != null
                            ? null
                            : () => setState(
                                () => _job = _start(
                                  'Build (${_mode.name})',
                                  _buildCommand(),
                                  project,
                                ),
                              ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (_check != null)
              XCard(
                title: 'Project check',
                child: JobPanel(job: _check!, consoleHeight: 180),
              ),
            if (_job != null) _jobCard(context, _job!, legacy),
            const XSectionTitle('Install and apps'),
            const InstallIpaCard(),
            const InstalledAppsCard(),
          ],
        );
      },
    );
  }

  /// Signs the .ipa just built and installs it on the selected iPhone.
  Widget _installBuiltButton(String ipa) {
    final services = Services.of(context);
    final settings = services.settings;
    final teamKey = teamKeyMissingReason(services.readiness.savedSignIn);
    final device = services.devices.selected;
    final running = _installBuilt?.isRunning ?? false;
    return XButton(
      key: const ValueKey('install-built'),
      label: 'Install ${p.basename(ipa)} on the iPhone',
      icon: Icons.install_mobile,
      loading: running,
      loadingLabel: 'Installingâ€¦',
      disabledReason:
          teamKey ?? (device == null ? 'Select an iPhone first.' : null),
      onPressed: teamKey != null || device == null || running
          ? null
          : () => setState(() {
              settings.update((s) => s.lastIpa = ipa);
              _installBuilt = services.jobs.run(
                'Install',
                XcrossCommands.install(
                  ipa,
                  udid: settings.udid,
                  ddi: settings.ddiDirectory,
                  launch: true,
                ),
                structured: true,
              );
            }),
    );
  }

  Widget _jobCard(BuildContext context, Job job, bool legacy) {
    final services = Services.of(context);
    return ListenableBuilder(
      listenable: job,
      builder: (context, _) {
        final interactive =
            job.isRunning && job.title == 'Run (debug)' && !legacy;
        final ipa = job.status == JobStatus.succeeded
            ? (job.artifact('ipa') ?? _newestIpa())
            : null;
        final app = job.status == JobStatus.succeeded
            ? job.artifact('app')
            : null;
        final artifact = ipa ?? app;
        return XCard(
          title: job.title,
          subtitle: job.displayCommand,
          trailing: XStatusBadge(
            status: statusOf(job),
            label: switch (job.status) {
              JobStatus.running => 'Running Â· ${elapsedOf(job)}',
              JobStatus.succeeded => 'Completed Â· ${elapsedOf(job)}',
              JobStatus.failed => 'Failed (exit ${job.exitCode ?? '-'})',
              JobStatus.cancelled => 'Stopped',
            },
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (interactive) ...[
                Wrap(
                  spacing: XSpace.s2,
                  children: [
                    XButton(
                      label: 'Hot Reload (r)',
                      icon: Icons.bolt,
                      variant: XButtonVariant.secondary,
                      onPressed: () => job.send('r'),
                    ),
                    XButton(
                      label: 'Hot Restart (R)',
                      icon: Icons.restart_alt,
                      variant: XButtonVariant.secondary,
                      onPressed: () => job.send('R'),
                    ),
                  ],
                ),
                const SizedBox(height: XSpace.s3),
              ],
              if (artifact != null) ...[
                XCallout(
                  status: XStatus.ready,
                  title: 'Built ${p.basename(artifact)}',
                  children: [
                    SelectableText(artifact),
                    const SizedBox(height: XSpace.s2),
                    Wrap(
                      spacing: XSpace.s2,
                      runSpacing: XSpace.s2,
                      children: [
                        XButton(
                          label: 'Copy path',
                          icon: Icons.copy,
                          variant: XButtonVariant.text,
                          onPressed: () =>
                              Clipboard.setData(ClipboardData(text: artifact)),
                        ),
                        XButton(
                          label: 'Open folder',
                          icon: Icons.folder_outlined,
                          variant: XButtonVariant.text,
                          onPressed: () =>
                              services.launcher.openFolder(p.dirname(artifact)),
                        ),
                        if (ipa != null) _installBuiltButton(ipa),
                      ],
                    ),
                    if (ipa != null && _installBuilt != null) ...[
                      const SizedBox(height: XSpace.s3),
                      JobPanel(job: _installBuilt!, consoleHeight: 160),
                    ],
                  ],
                ),
                const SizedBox(height: XSpace.s3),
              ],
              if (GenSnapshotProblem.fromJob(job) case final problem?) ...[
                FlutterSdkFixCard(
                  problem: problem,
                  retryLabel: job.title.startsWith('Run')
                      ? 'Build & Run again'
                      : 'Build again',
                  onFixed: () => setState(
                    () => _job = services.jobs.run(
                      job.title,
                      job.command,
                      workingDirectory: job.workingDirectory,
                      structured: true,
                    ),
                  ),
                ),
                const SizedBox(height: XSpace.s3),
              ],
              JobPanel(
                job: job,
                input: job.title.startsWith('Run'),
                skipCodes: const {GenSnapshotProblem.code},
              ),
            ],
          ),
        );
      },
    );
  }
}

class _IconPreflight extends StatelessWidget {
  const _IconPreflight({
    required this.job,
    required this.report,
    required this.onCheck,
    required this.onOpen,
  });

  final Job? job;
  final IconsCheckReport? report;
  final VoidCallback? onCheck;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    if (onCheck == null) return const SizedBox.shrink();
    final issues = report?.issues ?? const [];
    final status = job?.isRunning == true
        ? 'Checking app iconsâ€¦'
        : report == null
        ? 'App icon check could not be completed. Check again or open App icon.'
        : report!.errors > 0
        ? '${report!.errors} icon errors, ${report!.warnings} warnings.'
        : report!.warnings > 0
        ? '${report!.warnings} icon warnings.'
        : report!.path == null
        ? 'No app icon set found.'
        : 'App icons passed their checks.';
    if (report != null && issues.isEmpty && report!.path != null) {
      return const SizedBox.shrink();
    }
    if (report != null && report!.path != null &&
        issues.every((issue) => issue.severity == 'info')) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: XSpace.s3),
      child: XCard(
        title: 'App icon preflight',
        subtitle: status,
        trailing: Wrap(
          spacing: XSpace.s1,
          children: [
            XButton(
              label: 'Open App icon',
              variant: XButtonVariant.secondary,
              onPressed: onOpen,
            ),
            XButton(
              label: 'Check again',
              variant: XButtonVariant.secondary,
              loading: job?.isRunning ?? false,
              onPressed: job?.isRunning == true ? null : onCheck,
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final issue in issues)
              XCheckRow(
                status: issue.severity == 'error'
                    ? XStatus.failed
                    : issue.severity == 'warning'
                    ? XStatus.warning
                    : XStatus.idle,
                label: '[${issue.code}] ${issue.message}',
                detail: issue.hint,
              ),
            if (report?.path == null && report != null)
              const XNote('Create an icon set in App icon before release.'),
          ],
        ),
      ),
    );
  }
}
