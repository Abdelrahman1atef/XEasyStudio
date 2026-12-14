import '../licence/licence_views.dart';
import '../../src/licence/entitlements.dart';

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../../app/app_controller.dart';
import '../../app/services.dart';
import '../../design_system/design_system.dart';
import '../../src/cli/xcross_commands.dart';
import '../../src/cli/xcross_events.dart';
import '../../src/release/ipa_icon_check.dart';
import '../../src/state/job.dart';
import '../../src/state/project_info.dart';
import '../../src/state/readiness.dart';
import '../../src/state/setup_check.dart';
import '../common/attention_widgets.dart';
import '../common/job_views.dart';
import '../common/pin_conflict_fix.dart';
import '../common/readiness_views.dart';
import '../setup_check/setup_check_page.dart';

/// Release (feature 022): US-IOS-001 in order, from readiness to App Store
/// submission. Every step runs an `xcross` command (features 016â€“021).
class ReleasePage extends StatefulWidget {
  const ReleasePage({super.key});

  @override
  State<ReleasePage> createState() => _ReleasePageState();
}

class _ReleasePageState extends State<ReleasePage> {
  final Map<int, Job> _jobs = {};
  bool _autoBuildNumber = true;
  ReleaseGateResult? _gate;
  ReleaseCheckReport? _check;
  final List<PublishEvent> _publish = [];

  /// The app's own look at the App Store icon of the latest IPA (after a
  /// build and before an upload), whichever engine built it.
  IpaIconResult? _icon;

  /// The iOS setup check runs before an upload (feature 051).
  bool _checkingSetup = false;
  TestFlightStatus? _testflight;
  AppStoreStatus? _store;
  final _group = TextEditingController(text: 'QA');
  final _whatToTest = TextEditingController();

  /// The project the steps' results belong to.
  String? _stepsFor;

  /// Another project starts the release over: no step results, icon check or
  /// App Store Connect status of the project before stay on the page.
  void _followProject(String? project) {
    if (project == _stepsFor) return;
    _stepsFor = project;
    _jobs.clear();
    _gate = null;
    _check = null;
    _publish.clear();
    _icon = null;
    _testflight = null;
    _store = null;
    _group.text = 'QA';
    _whatToTest.clear();
  }

  @override
  void dispose() {
    _group.dispose();
    _whatToTest.dispose();
    _versionField.dispose();
    _buildField.dispose();
    super.dispose();
  }

  Future<void> _run(
    int step,
    String title,
    List<String> command, {
    bool structured = false,
    void Function(XcrossEvent event)? onEvent,
  }) async {
    final services = Services.of(context);
    final project = services.settings.projectPath;
    if (project == null) return;
    final job = services.jobs.run(
      title,
      command,
      workingDirectory: project,
      structured: structured,
      onEvent: (event) {
        // A step still running for the project before changes nothing here.
        if (_stepsFor != project) return;
        onEvent?.call(event);
        if (mounted) setState(() {});
      },
    );
    setState(() => _jobs[step] = job);
    await job.done;
    if (mounted) setState(() {});
  }

  /// Looks at the App Store icon of the IPA an upload would send; null when
  /// there is no IPA yet (the upload then says so itself).
  Future<File?> _checkIcon() async {
    final project = Services.of(context).settings.projectPath;
    final ipa = project == null ? null : IpaIconCheck.latestIpa(project);
    if (ipa == null) {
      if (mounted) setState(() => _icon = null);
      return null;
    }
    final result = await IpaIconCheck.check(ipa);
    if (mounted) setState(() => _icon = result);
    return ipa;
  }

  /// Step 7: no upload of an IPA whose App Store icon would be blank, unless
  /// the user says so (a catalog this check misreads must not block them).
  Future<void> _upload() async {
    // (a bundle ID App Store Connect does not know, Firebase for another
    // app, a build number TestFlight already has, â€¦).
    final services = Services.of(context);
    final project = services.settings.projectPath;
    if (project != null) {
      setState(() => _checkingSetup = true);
      final setup = await SetupCheckController.check(services.jobs, project);
      if (!mounted) return;
      setState(() => _checkingSetup = false);
      if (setup.blocksUpload) {
        final open = await showXConfirmDialog(
          context,
          title: 'Fix the iOS setup before uploading',
          message:
              'The iOS setup check found ${setup.errors} problem'
              '${setup.errors == 1 ? '' : 's'} that App Store Connect, push '
              'or Firebase would fail on:',
          confirmLabel: 'Open the setup check',
          details: [
            for (final row in setup.rows)
              if (row.status == InspectStatus.error)
                XNote('${row.label}: ${row.message ?? row.value ?? ''}'),
          ],
        );
        if (open && mounted) await openSetupCheck(context);
        return;
      }
    }
    final ipa = await _checkIcon();
    if (!mounted) return;
    if (ipa != null && (_icon?.missing ?? false)) {
      final anyway = await showXConfirmDialog(
        context,
        title: 'This build has no App Store icon',
        message:
            '${_icon!.message}\n\nUploading it anyway uses up this build '
            'number, and App Store Connect will show a blank icon for it.',
        confirmLabel: 'Upload anyway',
        destructive: true,
      );
      if (!anyway || !mounted) return;
    }
    _publish.clear();
    await _run(
      7,
      'Upload to App Store Connect',
      XcrossCommands.publish(ipa: ipa?.path),
      onEvent: (event) {
        if (event is PublishEvent) _publish.add(event);
      },
    );
  }

  XStatus _statusOf(int step) => switch (_jobs[step]?.status) {
    JobStatus.running => XStatus.running,
    JobStatus.succeeded => XStatus.ready,
    JobStatus.failed || JobStatus.cancelled => XStatus.failed,
    _ => XStatus.idle,
  };

  // The doctor's "App Store signing" check: whether a team key is saved. The
  // Signing area (Apple ID or key) only says the app can be signed for
  // devices, which is not what the App Store build needs.
  static DoctorCheckResult? _appStoreSigning(ReadinessController readiness) =>
      readiness.checks
          .where((check) => check.name == 'App Store signing')
          .firstOrNull;

  static XStatus _appStoreSigningStatus(ReadinessController readiness) =>
      switch (_appStoreSigning(readiness)?.status) {
        'success' => XStatus.ready,
        'warning' => XStatus.warning,
        'failure' => XStatus.failed,
        _ => readiness.checking ? XStatus.running : XStatus.idle,
      };

  // `1 error, 2 infos`.
  static String _issueCount(List<GateIssue> issues) => [
    for (final severity in const ['error', 'warning', 'info'])
      if (issues.where((i) => i.severity == severity).length case final n
          when n > 0)
        '$n $severity${n == 1 ? '' : 's'}',
  ].join(', ');

  // --- Step 2: version and build -----------------------------------------

  /// The project the version fields were filled for, and its saved
  /// `1.2.3+7` (null when pubspec.yaml has no version).
  String? _versionFor;
  String? _savedVersion;
  final _versionField = TextEditingController();
  final _buildField = TextEditingController();

  /// Fills the fields from pubspec.yaml the first time a project is shown;
  /// after that they follow `xcross project version`.
  void _loadVersion(String project) {
    if (_versionFor == project) return;
    _versionFor = project;
    ProjectInfo.read(project).then((info) {
      if (mounted && _versionFor == project) {
        setState(() => _showVersion(info.version));
      }
    });
  }

  void _showVersion(String? version) {
    _savedVersion = version;
    final parts = (version ?? '').split('+');
    _versionField.text = parts.first;
    _buildField.text = parts.length > 1 ? parts[1] : '';
  }

  static final _versionPattern = RegExp(r'^\d+(\.\d+){0,2}$');

  /// Why Save is disabled, or null when the fields can be saved.
  String? get _versionProblem {
    final version = _versionField.text.trim();
    final build = _buildField.text.trim();
    if (!_versionPattern.hasMatch(version)) {
      return 'The version is up to three numbers, like 1.2.3';
    }
    if (build.isNotEmpty && (int.tryParse(build) ?? 0) < 1) {
      return 'The build number is a whole number of 1 or more';
    }
    final typed = build.isEmpty ? version : '$version+$build';
    return typed == _savedVersion ? 'Nothing changed' : null;
  }

  /// What `--bump <part>` would save, for the button label.
  String? _bumped(String part) {
    final saved = _savedVersion;
    if (saved == null) return null;
    final parts = saved.split('+');
    final build = (parts.length > 1 ? int.tryParse(parts[1]) ?? 0 : 0) + 1;
    final numbers = [
      ...parts.first.split('.').map((n) => int.tryParse(n) ?? 0),
      0,
      0,
    ].take(3).toList();
    switch (part) {
      case 'build':
        return '$build';
      case 'patch':
        numbers[2]++;
      case 'minor':
        numbers
          ..[1] += 1
          ..[2] = 0;
      case 'major':
        numbers
          ..[0] += 1
          ..[1] = 0
          ..[2] = 0;
    }
    return '${numbers.join('.')} ($build)';
  }

  Future<void> _setVersion(String project, {String? bump}) {
    final build = _buildField.text.trim();
    return _run(
      2,
      'Version and build',
      bump != null
          ? XcrossCommands.projectVersion(bump: bump)
          : XcrossCommands.projectVersion(
              version: _versionField.text,
              build: build.isEmpty ? null : build,
            ),
      onEvent: (event) {
        if (event is ProjectVersion && _versionFor == project) {
          _showVersion(
            event.version == null
                ? null
                : event.build == null
                ? event.version
                : '${event.version}+${event.build}',
          );
        }
      },
    );
  }

  Widget _versionStep(String project) {
    _loadVersion(project);
    final job = _jobs[2];
    final running = job?.isRunning ?? false;
    final problem = _versionProblem;
    final saved = _savedVersion?.split('+');
    return _ReleaseStep(
      number: 2,
      title: 'Version and build',
      status: job != null
          ? _statusOf(2)
          : (_savedVersion == null ? XStatus.idle : XStatus.ready),
      description:
          'The version: line of pubspec.yaml. Every upload needs a new build '
          'number; a new version starts a new release on App Store Connect.',
      job: job?.status == JobStatus.failed ? job : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          XNote(
            saved == null
                ? 'pubspec.yaml has no version yet.'
                : 'Saved: ${saved.first} (build '
                      '${saved.length > 1 ? saved[1] : 'not set'})',
          ),
          const SizedBox(height: XSpace.s2),
          Wrap(
            spacing: XSpace.s2,
            runSpacing: XSpace.s2,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              XTextField(
                controller: _versionField,
                label: 'Version',
                hint: '1.2.3',
                width: 140,
                onChanged: (_) => setState(() {}),
              ),
              XTextField(
                controller: _buildField,
                label: 'Build',
                hint: '7',
                width: 110,
                onChanged: (_) => setState(() {}),
              ),
              XButton(
                label: 'Save',
                gated: true,
                icon: Icons.save_outlined,
                variant: XButtonVariant.secondary,
                loading: running,
                loadingLabel: 'Savingâ€¦',
                disabledReason: problem,
                onPressed: problem == null && !running
                    ? () => _setVersion(project)
                    : null,
              ),
            ],
          ),
          const SizedBox(height: XSpace.s2),
          Wrap(
            spacing: XSpace.s2,
            runSpacing: XSpace.s2,
            children: [
              for (final (part, name) in const [
                ('build', 'Build'),
                ('patch', 'Patch'),
                ('minor', 'Minor'),
                ('major', 'Major'),
              ])
                XButton(
                  gated: true,
                  label: _bumped(part) == null
                      ? '$name +1'
                      : '$name â†’ ${_bumped(part)}',
                  icon: part == 'build' ? Icons.exposure_plus_1 : Icons.north,
                  variant: XButtonVariant.secondary,
                  onPressed: running
                      ? null
                      : () => _setVersion(project, bump: part),
                ),
            ],
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Move the build number up only if it is taken'),
            subtitle: const Text(
              'Builds with the number saved above. If App Store Connect '
              'already has it (or a higher one) for this version, it uses the '
              'next number App Store Connect takes: 2.0.0 (1) becomes '
              '2.0.0 (2). Off: exactly the number above.',
            ),
            value: _autoBuildNumber,
            onChanged: (value) => setState(() => _autoBuildNumber = value),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([services.settings, services.readiness]),
      builder: (context, _) {
        final project = services.settings.projectPath;
        _followProject(project);
        return WorkspaceLayout(
          title: 'Release',
          banner: const ProUpgradeCallout(
            feature: ProFeature.release,
            what: 'Release',
          ),
          subtitle:
              'Build, check, upload and submit an App Store release in the '
              'order of US-IOS-001. Every step runs an xcross command.',
          children: project == null
              ? const [
                  XEmptyState(
                    icon: Icons.rocket_launch_outlined,
                    title: 'Open a Flutter project',
                    message:
                        'Choose a project on Overview to prepare its App Store '
                        'release.',
                  ),
                ]
              : _steps(context, project),
        );
      },
    );
  }

  List<Widget> _steps(BuildContext context, String project) {
    final services = Services.of(context);
    final readiness = services.readiness;
    return [
      _ReleaseStep(
        number: 1,
        title: 'Readiness',
        status: readiness.checking
            ? XStatus.running
            : readiness.needsSetup
            ? XStatus.failed
            : readiness.checks.isEmpty
            ? XStatus.idle
            : XStatus.ready,
        description:
            'Toolchain, Darwin SDK (iOS 26 or later), sign-in, device and push '
            'notifications.',
        actions: [
          XButton(
            label: 'Run checks',
            icon: Icons.refresh,
            variant: XButtonVariant.secondary,
            loading: readiness.checking,
            loadingLabel: 'Checkingâ€¦',
            onPressed: readiness.runDoctor,
          ),
        ],
        child: Wrap(
          spacing: XSpace.s2,
          runSpacing: XSpace.s2,
          children: [
            for (final area in ReadinessArea.values)
              if (area != ReadinessArea.push ||
                  readiness.area(area).checks.isNotEmpty)
                XStatusBadge(
                  status: statusOfHealth(readiness.area(area).health),
                  label: areaTitle(area),
                ),
          ],
        ),
      ),
      _versionStep(project),
      _ReleaseStep(
        number: 3,
        title: 'Signing',
        status: _appStoreSigningStatus(readiness),
        description:
            'App Store signing needs an App Store Connect team key with Admin '
            'or App Manager access, created by the Account Holder or an Admin '
            '(an Apple ID only signs for devices).',
        actions: [
          XButton(
            label: 'Open Signing',
            variant: XButtonVariant.secondary,
            onPressed: () => services.app.go(Destination.signing),
          ),
        ],
        child: switch (_appStoreSigning(readiness)) {
          final check? when check.status != 'success' => XNote(check.message),
          _ => null,
        },
      ),
      _ReleaseStep(
        number: 4,
        title: 'Quality gate',
        status: _gate == null
            ? _statusOf(4)
            : (_gate!.passed ? XStatus.ready : XStatus.failed),
        description:
            'flutter analyze and flutter test in the project. Analyzer errors '
            'and failing tests fail the gate; warnings and infos are listed '
            'but do not. A project without tests passes.',
        command: XcrossCommands.releaseGate(),
        job: _jobs[4],
        actions: [
          XButton(
            label: 'Run the gate',
            icon: Icons.fact_check_outlined,
            loading: _jobs[4]?.isRunning ?? false,
            loadingLabel: 'Runningâ€¦',
            onPressed: () => _run(
              4,
              'Quality gate',
              XcrossCommands.releaseGate(),
              onEvent: (event) {
                if (event is ReleaseGateResult) _gate = event;
              },
            ),
          ),
        ],
        child: _gate == null
            ? null
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final step in _gate!.steps)
                    _GateStepResult(
                      step: step,
                      issueCount: step.issues.isEmpty
                          ? null
                          : _issueCount(step.issues),
                    ),
                ],
              ),
      ),
      _ReleaseStep(
        number: 5,
        title: 'Archive and IPA',
        status: _statusOf(5),
        description:
            'Signs for the App Store and writes build/xcross-ios/ipa and '
            'build/xcross-ios/archive/Runner.xcarchive.',
        command: XcrossCommands.appStoreBuild(
          autoBuildNumber: _autoBuildNumber,
        ),
        job: _jobs[5],
        actions: [
          XButton(
            label: 'Build for the App Store',
            gated: true,
            icon: Icons.inventory_2_outlined,
            loading: _jobs[5]?.isRunning ?? false,
            loadingLabel: 'Buildingâ€¦',
            onPressed: () async {
              setState(() => _icon = null);
              await _run(
                5,
                'App Store build',
                XcrossCommands.appStoreBuild(autoBuildNumber: _autoBuildNumber),
                structured: true,
              );
              if (_jobs[5]?.status == JobStatus.succeeded) {
                await _checkIcon();
              }
            },
          ),
        ],
        child: (_jobs[5]?.artifacts.isEmpty ?? true) && _icon == null
            ? null
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final artifact in _jobs[5]?.artifacts ?? const [])
                    XNote('${artifact.kind}: ${artifact.path}'),
                  if (_icon case final icon?) _IconNote(result: icon),
                ],
              ),
      ),
      _ReleaseStep(
        number: 6,
        title: 'Release check',
        status: _check == null
            ? _statusOf(6)
            : (_check!.errors == 0 ? XStatus.ready : XStatus.failed),
        description:
            'What App Store Connect would reject, checked the way it checks: '
            'signing, SDK, SwiftSupport, Info.plist and the purpose strings '
            'the code needs, privacy manifests, icons, iPad. With a saved key '
            'it also asks App Store Connect (read-only): the app exists, this '
            'version and build are accepted, the App ID has the capabilities.',
        command: XcrossCommands.releaseCheck(),
        job: _jobs[6],
        actions: [
          XButton(
            label: 'Check the IPA',
            icon: Icons.rule,
            loading: _jobs[6]?.isRunning ?? false,
            loadingLabel: 'Checkingâ€¦',
            onPressed: () => _run(
              6,
              'Release check',
              XcrossCommands.releaseCheck(),
              onEvent: (event) {
                if (event is ReleaseCheckReport) _check = event;
              },
            ),
          ),
        ],
        child: _check == null ? null : _CheckReport(report: _check!),
      ),
      _ReleaseStep(
        number: 7,
        title: 'Upload and processing',
        status: _statusOf(7),
        description:
            'Uploads with the App Store Connect Build Upload API, then waits '
            'until Apple has processed the build.',
        command: XcrossCommands.publish(),
        job: _jobs[7],
        actions: [
          XButton(
            label: 'Upload',
            gated: true,
            icon: Icons.cloud_upload_outlined,
            loading: (_jobs[7]?.isRunning ?? false) || _checkingSetup,
            loadingLabel: _checkingSetup ? 'Checking setupâ€¦' : 'Uploadingâ€¦',
            onPressed: _upload,
          ),
          XButton(
            label: 'iOS setup check',
            icon: Icons.fact_check_outlined,
            variant: XButtonVariant.secondary,
            onPressed: () => openSetupCheck(context),
          ),
        ],
        child: _publish.isEmpty && !(_icon?.missing ?? false)
            ? null
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_icon case final icon? when icon.missing)
                    _IconNote(result: icon),
                  if (_publish.isNotEmpty) _PublishProgress(events: _publish),
                ],
              ),
      ),
      _ReleaseStep(
        number: 8,
        title: 'TestFlight',
        status: _statusOf(8),
        description:
            'Builds on App Store Connect with their processing and beta '
            'states; add one to a group with notes for testers.',
        command: XcrossCommands.testflightStatus(),
        job: _jobs[8],
        actions: [
          XButton(
            label: 'Refresh',
            icon: Icons.refresh,
            variant: XButtonVariant.secondary,
            loading: _jobs[8]?.isRunning ?? false,
            loadingLabel: 'Readingâ€¦',
            onPressed: () => _run(
              8,
              'TestFlight status',
              XcrossCommands.testflightStatus(),
              onEvent: (event) {
                if (event is TestFlightStatus) _testflight = event;
              },
            ),
          ),
        ],
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_testflight != null)
              for (final build in _testflight!.builds)
                XNote(
                  '${build['version']} (${build['buildNumber']})  '
                  '${build['processingState']}  internal: '
                  '${build['internalBuildState'] ?? 'â€”'}  external: '
                  '${build['externalBuildState'] ?? 'â€”'}',
                ),
            const SizedBox(height: XSpace.s2),
            Wrap(
              spacing: XSpace.s2,
              runSpacing: XSpace.s2,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                XTextField(controller: _group, label: 'Group', width: 180),
                XButton(
                  label: 'Add newest build to group',
                  gated: true,
                  variant: XButtonVariant.secondary,
                  onPressed: () => _run(
                    8,
                    'Add to TestFlight group',
                    XcrossCommands.testflightAdd(_group.text),
                  ),
                ),
                XTextField(
                  controller: _whatToTest,
                  label: 'What to Test',
                  width: 320,
                ),
                XButton(
                  label: 'Save notes',
                  gated: true,
                  variant: XButtonVariant.secondary,
                  onPressed: () => _run(
                    8,
                    'What to Test',
                    XcrossCommands.whatToTest(_whatToTest.text),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
      _ReleaseStep(
        number: 9,
        title: 'App Store submission',
        status: _statusOf(9),
        description:
            'The App Store version, its build and review submissions. App '
            'Privacy, pricing and agreements are set in App Store Connect.',
        command: XcrossCommands.appStoreStatus(),
        job: _jobs[9],
        actions: [
          XButton(
            label: 'Refresh',
            icon: Icons.refresh,
            variant: XButtonVariant.secondary,
            onPressed: () => _run(
              9,
              'App Store status',
              XcrossCommands.appStoreStatus(),
              onEvent: (event) {
                if (event is AppStoreStatus) _store = event;
              },
            ),
          ),
          XButton(
            label: 'Check (dry run)',
            gated: true,
            variant: XButtonVariant.secondary,
            onPressed: () => _run(
              9,
              'Submission check',
              XcrossCommands.appStoreSubmit(dryRun: true),
            ),
          ),
          XButton(
            label: 'Submit for review',
            gated: true,
            icon: Icons.send_outlined,
            onPressed: () => _submit(context),
          ),
        ],
        child: _store == null
            ? null
            : XNote(
                'Version ${_store!.version ?? 'â€”'} (${_store!.state ?? 'â€”'}), '
                'build ${_store!.build ?? 'not attached'}; '
                '${_store!.submissions.length} recent review submissions.',
              ),
      ),
      _ReleaseStep(
        number: 10,
        title: 'Release record',
        status: XStatus.idle,
        // wrote a GitHub Actions workflow (`xcross release ci`) is gone.
        description:
            'What the last upload recorded in build/xcross-ios/release.json '
            '(US-IOS-001 Â§11).',
        child: _ReleaseRecord(project: project),
      ),
    ];
  }

  Future<void> _submit(BuildContext context) async {
    final confirmed = await showXConfirmDialog(
      context,
      title: 'Submit this version for App Review?',
      message:
          'xcross attaches nothing new: it submits the App Store version with '
          'the build already attached. Apple reviews it; you can cancel the '
          'submission in App Store Connect.',
      confirmLabel: 'Submit for review',
    );
    if (confirmed && mounted) {
      await _run(
        9,
        'Submit for review',
        XcrossCommands.appStoreSubmit(dryRun: false),
      );
    }
  }
}

/// One numbered step.
class _ReleaseStep extends StatelessWidget {
  const _ReleaseStep({
    required this.number,
    required this.title,
    required this.status,
    required this.description,
    this.actions = const [],
    this.command,
    this.job,
    this.child,
  });

  final int number;
  final String title;
  final XStatus status;
  final String description;
  final List<Widget> actions;
  final List<String>? command;
  final Job? job;
  final Widget? child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: XSpace.s3),
    child: XCard(
      title: '$number. $title',
      trailing: XStatusBadge(status: status),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          XNote(description),
          if (child != null) ...[const SizedBox(height: XSpace.s3), child!],
          if (actions.isNotEmpty) ...[
            const SizedBox(height: XSpace.s3),
            Wrap(spacing: XSpace.s2, runSpacing: XSpace.s2, children: actions),
          ],
          if (command != null) ...[
            const SizedBox(height: XSpace.s2),
            XCommandPreview(arguments: command!),
          ],
          if (job != null) ...[
            const SizedBox(height: XSpace.s2),
            // spec 045: plugins that pin different versions of one package.
            PinConflictCard(job: job!),
            JobConsole(job: job!, height: 140, showTitle: false),
          ],
        ],
      ),
    ),
  );
}

/// The app's own App Store icon check of the latest IPA.
class _IconNote extends StatelessWidget {
  const _IconNote({required this.result});

  final IpaIconResult result;

  @override
  Widget build(BuildContext context) => XCheckRow(
    key: const ValueKey('ipa-icon-check'),
    status: switch (result.status) {
      IpaIconStatus.ok => XStatus.ready,
      IpaIconStatus.missing => XStatus.failed,
      IpaIconStatus.unknown => XStatus.warning,
    },
    label: switch (result.status) {
      IpaIconStatus.ok => 'App Store icon: found in the IPA',
      IpaIconStatus.missing => 'App Store icon: missing from the IPA',
      IpaIconStatus.unknown => 'App Store icon: not checked',
    },
    detail: result.message,
  );
}

/// `release check` results, errors first.
class _CheckReport extends StatelessWidget {
  const _CheckReport({required this.report});

  final ReleaseCheckReport report;

  @override
  Widget build(BuildContext context) {
    final ordered = [
      for (final severity in const ['error', 'warning', 'info'])
        ...report.issues.where((issue) => issue.severity == severity),
    ];
    final online = report.configuration['online'];
    final summary =
        '${report.errors} errors, ${report.warnings} warnings Â· '
        '${report.configuration['bundleId'] ?? ''} '
        '${report.configuration['version'] ?? ''}'
        '${online is bool ? ' Â· App Store Connect ${online ? 'checked' : 'not checked'}' : ''}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(child: XNote(summary)),
            if (ordered.isNotEmpty)
              XCopyButton(
                tooltip: 'Copy the release check',
                text: [
                  summary,
                  for (final issue in ordered)
                    '${issue.severity}: [${issue.code}] ${issue.message}'
                        '${issue.hint == null ? '' : '  ${issue.hint}'}',
                ].join('\n'),
              ),
          ],
        ),
        // A new report starts every row over (ObjectKey of its issue).
        for (final issue in ordered)
          _CheckIssueRow(key: ObjectKey(issue), issue: issue),
        // Features 027 and 028: the same problems with their one-click fix.
        if (ordered.any(
          (issue) =>
              issue.code.startsWith('release.privacy_manifest') ||
              issue.code.startsWith('release.permission'),
        ))
          const Padding(
            padding: EdgeInsets.only(top: XSpace.s3),
            child: AttentionList(title: 'Fix it here'),
          ),
      ],
    );
  }
}

/// One issue of the release check, with a Fix button when the engine sent
/// the xcross command that fixes it (`fix`, e.g. `privacy init`).
class _CheckIssueRow extends StatefulWidget {
  const _CheckIssueRow({super.key, required this.issue});

  final ReleaseIssue issue;

  @override
  State<_CheckIssueRow> createState() => _CheckIssueRowState();
}

class _CheckIssueRowState extends State<_CheckIssueRow> {
  Job? _job;

  bool get _fixed => _job?.status == JobStatus.succeeded;

  Future<void> _fix() async {
    final fix = widget.issue.fix;
    final services = Services.of(context);
    final project = services.settings.projectPath;
    if (fix == null || project == null) return;
    final confirmed = await showXConfirmDialog(
      context,
      title: 'Fix it in the project',
      message:
          '${widget.issue.message}\n\nxcross changes the project files for '
          'you and keeps a copy of any file it replaces in the project\'s '
          '.xcross folder. The IPA you checked stays as it is: build it '
          'again, then check it.',
      confirmLabel: 'Fix',
      details: [
        XCommandPreview(
          arguments: fix,
          label: 'Runs',
          initiallyExpanded: true,
          workingDirectory: project,
        ),
      ],
    );
    if (!confirmed || !mounted) return;
    final job = services.jobs.run(
      'Fix: ${widget.issue.code}',
      fix,
      workingDirectory: project,
    );
    setState(() => _job = job);
    await job.done;
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final issue = widget.issue;
    final job = _job;
    final failed = job != null && !job.isRunning && !_fixed;
    final row = XCheckRow(
      status: _fixed
          ? XStatus.ready
          : switch (issue.severity) {
              'error' => XStatus.failed,
              'warning' => XStatus.warning,
              _ => XStatus.idle,
            },
      label: '[${issue.code}] ${issue.message}',
      detail: _fixed
          ? 'Fixed in the project. Build the IPA again (step 5), then check '
                'it.'
          : issue.hint,
    );
    if (issue.fix == null || _fixed) return row;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: row),
            const SizedBox(width: XSpace.s2),
            XButton(
              key: ValueKey('release-fix-${issue.code}-${issue.path}'),
              label: failed ? 'Try again' : 'Fix',
              icon: Icons.auto_fix_high,
              loading: job?.isRunning ?? false,
              loadingLabel: 'Fixingâ€¦',
              onPressed: _fix,
            ),
          ],
        ),
        // What the fix printed, while it runs and when it failed.
        if (job != null)
          Padding(
            padding: const EdgeInsets.only(bottom: XSpace.s2),
            child: JobConsole(job: job, height: 120, showTitle: false),
          ),
      ],
    );
  }
}

/// One step of the quality gate: how it went, a button to copy it, and what it
/// listed in a box of its own, so a long list does not push the page away.
class _GateStepResult extends StatelessWidget {
  const _GateStepResult({required this.step, required this.issueCount});

  final GateStep step;

  /// `2 warnings, 1 info`, when the analyzer listed issues.
  final String? issueCount;

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    // The issues when the analyzer listed them, else the last lines of a step
    // that failed.
    final lines = [
      if (step.issues.isNotEmpty)
        for (final issue in step.issues) issue.render()
      else if (!step.passed)
        ...step.tail,
    ];
    final label = step.skipped
        ? '${step.name} (no tests in this project)'
        : issueCount == null
        ? step.name
        : '${step.name} ($issueCount${step.passed ? ', not blocking' : ''})';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: XCheckRow(
                status: !step.passed
                    ? XStatus.failed
                    : step.skipped
                    ? XStatus.idle
                    : step.issues.isEmpty
                    ? XStatus.ready
                    : XStatus.warning,
                label: label,
              ),
            ),
            if (lines.isNotEmpty)
              XCopyButton(
                tooltip: 'Copy ${step.name}',
                text: [label, ...lines].join('\n'),
              ),
          ],
        ),
        if (lines.isNotEmpty)
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 280),
            child: Container(
              padding: const EdgeInsets.all(XSpace.s2),
              decoration: BoxDecoration(
                border: Border.all(color: c.border),
                borderRadius: BorderRadius.circular(XRadius.md),
              ),
              child: SingleChildScrollView(
                child: Text(
                  lines.join('\n'),
                  style: XType.support.copyWith(color: c.textSecondary),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// Part progress and states of `xcross publish --json`.
class _PublishProgress extends StatelessWidget {
  const _PublishProgress({required this.events});

  final List<PublishEvent> events;

  @override
  Widget build(BuildContext context) {
    final progress = events.lastWhereOrNull((e) => e.event == 'progress');
    final states = [
      for (final event in events)
        if (event.event == 'state')
          '${event.fields['upload'] ?? event.fields['processing']}',
    ];
    final issues = [
      for (final event in events)
        if (event.event == 'issue')
          '${event.fields['severity']} ${event.fields['code']}: '
              '${event.fields['description']}',
    ];
    final total = progress?.fields['total'];
    final bytes = progress?.fields['bytes'];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (progress != null)
          XProgressIndicator(
            label:
                'Part ${progress.fields['part']} of ${progress.fields['parts']}',
            fraction: total is num && bytes is num && total > 0
                ? (bytes / total).clamp(0, 1).toDouble()
                : null,
          ),
        if (states.isNotEmpty) XNote('States: ${states.join(' â†’ ')}'),
        for (final issue in issues) XNote(issue),
      ],
    );
  }
}

/// `build/xcross-ios/release.json`, with Copy and Open folder.
class _ReleaseRecord extends StatelessWidget {
  const _ReleaseRecord({required this.project});

  final String project;

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final file = File(p.join(project, 'build', 'xcross-ios', 'release.json'));
    if (!file.existsSync()) {
      return const XNote(
        'No release record yet: `xcross publish` writes it when it uploads.',
      );
    }
    final text = file.readAsStringSync();
    Map<String, Object?> record = const {};
    try {
      final decoded = jsonDecode(text);
      if (decoded is Map) record = decoded.cast<String, Object?>();
    } on FormatException {
      record = const {};
    }
    String field(String key, [String? sub]) {
      final value = record[key];
      if (sub == null) return '${value ?? 'â€”'}';
      return value is Map ? '${value[sub] ?? 'â€”'}' : 'â€”';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        XNote(
          '${field('app')} ${field('version')} (${field('build')}) Â· upload '
          '${field('upload', 'state')} Â· processing '
          '${field('build_record', 'processingState')} Â· commit '
          '${field('git', 'commit')}',
        ),
        const SizedBox(height: XSpace.s2),
        Wrap(
          spacing: XSpace.s2,
          children: [
            XButton(
              label: 'Copy record',
              variant: XButtonVariant.secondary,
              onPressed: () => Clipboard.setData(ClipboardData(text: text)),
            ),
            XButton(
              label: 'Open folder',
              variant: XButtonVariant.secondary,
              onPressed: () => services.launcher.openFolder(file.parent.path),
            ),
          ],
        ),
      ],
    );
  }
}

extension<T> on List<T> {
  T? lastWhereOrNull(bool Function(T element) test) {
    for (var i = length - 1; i >= 0; i--) {
      if (test(this[i])) return this[i];
    }
    return null;
  }
}
