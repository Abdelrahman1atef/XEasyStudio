import 'package:flutter/foundation.dart';

import '../cli/output_line.dart';
import '../cli/xcross_commands.dart';
import '../cli/xcross_events.dart';
import 'job.dart';

/// The iOS setup check (feature 051): the project's iOS settings from
/// `xcross project inspect`, plus App Store Connect when a key is saved.
@immutable
class SetupCheckResult {
  const SetupCheckResult({
    required this.project,
    this.report,
    this.appStore,
    this.appStoreId,
    this.latestBuild,
    this.problem,
  });

  final String project;
  final ProjectInspectReport? report;

  /// The App Store Connect rows; null when not asked.
  final InspectSection? appStore;

  /// Why the check could not run at all.
  final String? problem;

  List<InspectSection> get sections {
    final all = report?.sections ?? const <InspectSection>[];
    if (appStore == null) return all;
    // Right after the app's own settings.
    return [...all.take(1), appStore!, ...all.skip(1)];
  }

  Iterable<InspectRow> get rows => sections.expand((s) => s.rows);

  int count(InspectStatus status) =>
      rows.where((r) => r.status == status).length;

  int get errors => count(InspectStatus.error);
  int get warnings => count(InspectStatus.warning);

  /// Red problems: an upload is refused while there are any. A check that
  /// could not run (an older engine, a broken project file) never blocks:
  /// the upload's own checks still run.
  bool get blocksUpload => problem == null && errors > 0;

  /// The App Store Connect app's Apple ID, when found.
  final String? appStoreId;

  /// The highest TestFlight build of this version, when known.
  final int? latestBuild;
}

/// The message an engine command failed with, without the `error:` prefix.
String jobError(Job job, {String fallback = 'See the job log for why.'}) {
  final errors = [
    for (final line in job.lines)
      if (line.kind == LineKind.error) line.text.trim(),
  ];
  if (errors.isEmpty) return fallback;
  return errors.last.replaceFirst(
    RegExp(r'^error\s*[:\-]\s*(\[[^\]]*\]\s*)?', caseSensitive: false),
    '',
  );
}

/// Runs the check and keeps the last result.
class SetupCheckController extends ChangeNotifier {
  SetupCheckController(this.jobs);

  final JobCenter jobs;

  SetupCheckResult? result;
  bool running = false;

  /// Checks [project]; with [online], also asks App Store Connect (read
  /// only; skipped with a note when no key is saved).
  Future<SetupCheckResult> run(String project, {bool online = true}) async {
    running = true;
    notifyListeners();
    try {
      result = await check(jobs, project, online: online);
      return result!;
    } finally {
      running = false;
      notifyListeners();
    }
  }

  static Future<SetupCheckResult> check(
    JobCenter jobs,
    String project, {
    bool online = true,
  }) async {
    final (job, events) = await jobs.collect(
      'iOS setup check',
      XcrossCommands.projectInspect(),
      workingDirectory: project,
    );
    final report = events.whereType<ProjectInspectReport>().lastOrNull;
    if (report == null) {
      return SetupCheckResult(
        project: project,
        problem: jobError(job, fallback: 'The check did not run.'),
      );
    }
    if (!online || report.bundleId == null) {
      return SetupCheckResult(project: project, report: report);
    }
    final asc = await _appStore(jobs, project, report);
    return SetupCheckResult(
      project: project,
      report: report,
      appStore: asc.section,
      appStoreId: asc.appId,
      latestBuild: asc.latest,
    );
  }

  static Future<({InspectSection section, String? appId, int? latest})>
  _appStore(JobCenter jobs, String project, ProjectInspectReport report) async {
    final (job, events) = await jobs.collect(
      'App Store Connect app',
      XcrossCommands.appStoreApp(),
      workingDirectory: project,
    );
    final app = events.whereType<AppStoreApp>().lastOrNull;
    if (app == null) {
      return (
        appId: null,
        latest: null,
        section: InspectSection('appstore', 'App Store Connect', [
          InspectRow(
            id: 'appstore_app',
            label: 'App Store app',
            status: InspectStatus.info,
            message:
                'Not checked: ${jobError(job, fallback: 'save an App Store '
                    'Connect API key in Signing to check the App Store app and '
                    'build numbers.')}',
          ),
        ]),
      );
    }
    if (!app.found) {
      return (
        appId: null,
        latest: null,
        section: InspectSection('appstore', 'App Store Connect', [
          InspectRow(
            id: 'appstore_app',
            label: 'App Store app',
            status: InspectStatus.error,
            code: 'appstore.no_app',
            value: app.newAppUrl,
            message:
                'App Store Connect has no app with the bundle ID '
                '${report.bundleId}. Create it there (Apple does not let tools '
                'create apps), or change the bundle ID to the one your App Store '
                'app uses.',
          ),
        ]),
      );
    }
    final rows = <InspectRow>[
      InspectRow(
        id: 'appstore_app',
        label: 'App Store app',
        value: '${app.name ?? '?'} · Apple ID ${app.id ?? '?'}',
        status: InspectStatus.ok,
        message: 'Found by the bundle ID ${report.bundleId}.',
      ),
    ];
    int? latest;
    final version = report.version;
    if (version != null) {
      final (_, builds) = await jobs.collect(
        'TestFlight builds',
        XcrossCommands.testflightBuildsOf(version),
        workingDirectory: project,
      );
      final status = builds.whereType<TestFlightStatus>().lastOrNull;
      if (status != null) {
        final numbers = [
          for (final b in status.builds)
            if ('${b['version'] ?? version}' == version)
              ?int.tryParse('${b['buildNumber'] ?? ''}'),
        ];
        latest = numbers.isEmpty
            ? null
            : numbers.reduce((a, b) => a > b ? a : b);
        final build = report.build ?? 1;
        rows.add(
          latest == null
              ? InspectRow(
                  id: 'testflight_build',
                  label: 'TestFlight',
                  value: 'No $version build yet',
                  status: InspectStatus.ok,
                  message: 'This upload would be $version ($build).',
                )
              : InspectRow(
                  id: 'testflight_build',
                  label: 'TestFlight',
                  value: 'Latest $version ($latest)',
                  status: build > latest
                      ? InspectStatus.ok
                      : InspectStatus.error,
                  code: build > latest ? null : 'appstore.build_not_higher',
                  message: build > latest
                      ? 'This build ($build) is higher.'
                      : 'This build is $build: App Store Connect only takes a '
                            '$version build above $latest. Set the build '
                            'number to ${latest + 1}.',
                ),
        );
      }
    }
    return (
      section: InspectSection('appstore', 'App Store Connect', rows),
      appId: app.id,
      latest: latest,
    );
  }
}
