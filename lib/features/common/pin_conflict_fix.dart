import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/services.dart';
import '../../design_system/design_system.dart';
import '../../src/run/task_runner.dart';
import '../../src/state/job.dart';
// versions of one Swift package (firebase_messaging 17.0.0 wants
// firebase-ios-sdk 13.0.0, firebase_core 5.1.0 wants 13.1.1). A Mac fails the
// same way; the fix is upgrading the plugin with the older pin. Read from the
// engine's coded error (`build.plugin_pin_conflict`) or, for engines before
// it, from SwiftPM's own message.

class PinConflictProblem {
  const PinConflictProblem({
    required this.message,
    required this.upgrade,
    this.package,
  });

  /// The engine's code for this problem.
  static const code = 'build.plugin_pin_conflict';

  /// What the build said.
  final String message;

  /// The plugins to upgrade so the pins agree.
  final List<String> upgrade;

  /// The Swift package both want (`firebase-ios-sdk`), when named.
  final String? package;

  /// `flutter pub upgrade <plugins>` as arguments.
  List<String> get pubArguments => ['pub', 'upgrade', ...upgrade];

  static final _engineHint = RegExp(r'flutter pub upgrade ((?:[a-z0-9_]+ ?)+)');
  static final _swiftpm = RegExp(
    r"'([a-z0-9_]+)' depends on '([^']+)' ([0-9][0-9A-Za-z.\-+]*) and "
    r"'([a-z0-9_]+)' depends on '([^']+)' ([0-9][0-9A-Za-z.\-+]*)",
  );

  /// The problem in a failed [job], or null.
  static PinConflictProblem? fromJob(Job job) {
    if (job.status != JobStatus.failed) return null;
    final coded = job.lines.where((l) => l.code == code).firstOrNull;
    final text = coded?.text ??
        job.lines
            .map((l) => l.text)
            .where((t) => t.contains('could not be resolved because'))
            .firstOrNull;
    return text == null ? null : fromText(text);
  }

  static PinConflictProblem? fromText(String text) {
    final hint = _engineHint.firstMatch(text);
    if (hint != null) {
      return PinConflictProblem(
        message: text.replaceFirst(RegExp(r'^(error|warning): (\[[^\]]+\] )?'), ''),
        upgrade: hint.group(1)!.trim().split(' '),
        package: _swiftpm.firstMatch(text)?.group(2),
      );
    }
    final m = _swiftpm.firstMatch(text);
    if (m == null || m.group(2) != m.group(5)) return null;
    final (a, av, b, bv) = (m.group(1)!, m.group(3)!, m.group(4)!, m.group(6)!);
    if (av == bv) return null;
    // Upgrade the plugin that pins the older version.
    final older = _compare(av, bv) < 0 ? a : b;
    return PinConflictProblem(
      message:
          '$a pins ${m.group(2)} $av and $b pins $bv: SwiftPM cannot use '
          'both.',
      upgrade: [older],
      package: m.group(2),
    );
  }

  static int _compare(String a, String b) {
    final pa = a.split(RegExp('[.-]')).map(int.tryParse).toList();
    final pb = b.split(RegExp('[.-]')).map(int.tryParse).toList();
    for (var i = 0; i < pa.length && i < pb.length; i++) {
      final x = pa[i] ?? 0;
      final y = pb[i] ?? 0;
      if (x != y) return x.compareTo(y);
    }
    return pa.length.compareTo(pb.length);
  }
}

/// Explains the clash and runs `flutter pub upgrade <plugin>` in the project.
class PinConflictCard extends StatefulWidget {
  const PinConflictCard({super.key, required this.job, this.onFixed});

  final Job job;

  /// After a successful upgrade (build again).
  final VoidCallback? onFixed;

  @override
  State<PinConflictCard> createState() => _PinConflictCardState();
}

class _PinConflictCardState extends State<PinConflictCard> {
  TaskRun? _run;

  @override
  Widget build(BuildContext context) {
    final problem = PinConflictProblem.fromJob(widget.job);
    if (problem == null) return const SizedBox.shrink();
    final services = Services.of(context);
    final c = XTheme.of(context).colors;
    final project = widget.job.workingDirectory ?? services.settings.projectPath;
    final flutter = services.ide.environment.flutterCommand;
    final command = 'flutter ${problem.pubArguments.join(' ')}';
    final run = _run;
    return Padding(
      key: const ValueKey('pin-conflict'),
      padding: const EdgeInsets.only(bottom: XSpace.s3),
      child: XCard(
        title: problem.package == null
            ? 'Two plugins need different versions of one package'
            : 'Two plugins need different versions of ${problem.package}',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(problem.message, style: XType.body),
            const SizedBox(height: XSpace.s2),
            Text(
              'Each plugin asks for one exact version, so no build can use '
              'both (a Mac fails the same way). Upgrading '
              '${problem.upgrade.join(' and ')} makes them agree.',
              style: XType.support.copyWith(color: c.textSecondary),
            ),
            const SizedBox(height: XSpace.s2),
            SelectableText(command, style: XType.mono),
            const SizedBox(height: XSpace.s2),
            Wrap(
              spacing: XSpace.s2,
              runSpacing: XSpace.s2,
              children: [
                XButton(
                  key: const ValueKey('pin-conflict-fix'),
                  label: 'Fix: upgrade ${problem.upgrade.join(', ')}',
                  icon: Icons.auto_fix_high,
                  loading: run?.isRunning ?? false,
                  loadingLabel: 'Upgradingâ€¦',
                  disabledReason: project == null
                      ? 'Open the project first.'
                      : 'No Flutter SDK found. Choose it in Settings â†’ '
                            'Environment, or run the command in a terminal.',
                  onPressed: project == null || flutter == null
                      ? null
                      : () => _fix(project, flutter, problem),
                ),
                XButton(
                  label: 'Copy command',
                  icon: Icons.copy,
                  variant: XButtonVariant.text,
                  onPressed: () =>
                      Clipboard.setData(ClipboardData(text: command)),
                ),
              ],
            ),
            if (run != null && !run.isRunning) ...[
              const SizedBox(height: XSpace.s2),
              Text(
                run.status == TaskStatus.succeeded
                    ? 'Upgraded. Build again.'
                    : 'The upgrade did not work: '
                          '${run.lines.isEmpty ? '' : run.lines.last.text}',
                style: XType.body.copyWith(
                  color: run.status == TaskStatus.succeeded
                      ? c.success
                      : c.error,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Future<void> _fix(
    String project,
    String flutter,
    PinConflictProblem problem,
  ) async {
    final services = Services.of(context);
    final run = services.ide.tasks.start(
      title: 'Pub upgrade ${problem.upgrade.join(' ')}',
      executable: flutter,
      arguments: problem.pubArguments,
      workingDirectory: project,
      environment: services.ide.environment.buildEnvironment(
        projectRoot: project,
      ),
    );
    setState(() => _run = run);
    final status = await run.done;
    if (!mounted) return;
    setState(() {});
    if (status == TaskStatus.succeeded) widget.onFixed?.call();
  }
}
