import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../../app/services.dart';
import '../../design_system/design_system.dart';
import '../../src/cli/xcross_commands.dart';
import '../../src/cli/xcross_events.dart';
import '../../src/state/setup_check.dart';

/// Shows the setup check over the current page (from Release, in both
/// layouts).
Future<void> openSetupCheck(BuildContext context) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (context) => Scaffold(
      appBar: AppBar(title: const Text('iOS setup check')),
      body: const SetupCheckPage(),
    ),
  ),
);

/// The iOS setup check (feature 051): every iOS value of the open project in
/// one place (bundle ID, team, minimum iOS, version, App Store app,
/// TestFlight, push, Firebase, other keys), whether each is right, and a
/// one-click fix where there is one. Uploads are refused while it shows a
/// red problem.
class SetupCheckPage extends StatefulWidget {
  const SetupCheckPage({super.key, this.embedded = false});

  /// Inside another page's scrolling list (the Project page's tab): no
  /// scrolling or padding of its own.
  final bool embedded;

  @override
  State<SetupCheckPage> createState() => _SetupCheckPageState();
}

class _SetupCheckPageState extends State<SetupCheckPage> {
  SetupCheckController? _controller;
  String? _loadedFor;
  final Set<String> _revealed = {};
  String? _fixing;

  SetupCheckController get controller =>
      _controller ??= SetupCheckController(Services.of(context).jobs);

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _check() async {
    final project = Services.of(context).settings.projectPath;
    if (project == null) return;
    await controller.run(project);
  }

  /// Runs a fix job; returns its last [ProjectFilesChange], or shows why
  /// it failed and returns null.
  Future<ProjectFilesChange?> _change(
    String title,
    List<String> command,
  ) async {
    final services = Services.of(context);
    final project = services.settings.projectPath;
    if (project == null) return null;
    final (job, events) = await services.jobs.collect(
      title,
      command,
      workingDirectory: project,
    );
    final change = events.whereType<ProjectFilesChange>().lastOrNull;
    if (change == null && mounted) {
      await _tell('$title did not work', jobError(job));
    }
    return change;
  }

  Future<void> _tell(String title, String message) => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: SizedBox(width: 460, child: Text(message)),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('OK'),
        ),
      ],
    ),
  );

  List<Widget> _fileList(ProjectFilesChange change) => [
    for (final f in change.files)
      Text(
        '• ${f.path}  (${f.changes} change${f.changes == 1 ? '' : 's'})',
        style: XType.mono.copyWith(fontSize: 12),
      ),
  ];

  Future<void> _changeBundleId() async {
    final current = controller.result?.report?.bundleId ?? '';
    final next = await showDialog<String>(
      context: context,
      builder: (_) => _BundleIdDialog(current: current),
    );
    if (next == null || next == current || !mounted) return;
    setState(() => _fixing = 'bundle');
    try {
      final preview = await _change(
        'Preview bundle ID change',
        XcrossCommands.projectSetBundleId(next, dryRun: true),
      );
      if (preview == null || !mounted) return;
      if (preview.files.isEmpty) {
        await _tell('Nothing to change', 'The bundle ID is already $next.');
        return;
      }
      final ok = await showXConfirmDialog(
        context,
        title: 'Change the bundle ID to $next?',
        message:
            'These files change. The Firebase files stay as they are: they '
            'belong to a Firebase app, so import the plist for $next next if '
            'the app uses Firebase. iOS treats a new bundle ID as a new app: '
            'install it again on your iPhone.',
        confirmLabel: 'Change bundle ID',
        details: _fileList(preview),
      );
      if (!ok || !mounted) return;
      await _change(
        'Change bundle ID',
        XcrossCommands.projectSetBundleId(next),
      );
    } finally {
      if (mounted) setState(() => _fixing = null);
    }
    await _check();
  }

  Future<void> _importFirebase() async {
    final file = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(label: 'GoogleService-Info.plist', extensions: ['plist']),
      ],
    );
    if (file == null || !mounted) return;
    setState(() => _fixing = 'firebase');
    try {
      final preview = await _change(
        'Preview Firebase import',
        XcrossCommands.projectFirebaseImport(file.path, dryRun: true),
      );
      if (preview == null || !mounted) return;
      if (preview.files.isEmpty) {
        await _tell(
          'Already set up',
          'The project already uses Firebase iOS app ${preview.appId}.',
        );
        return;
      }
      final ok = await showXConfirmDialog(
        context,
        title: 'Use Firebase iOS app ${preview.appId}?',
        message:
            'The plist goes to ios/Runner, and firebase_options.dart and '
            'firebase.json are pointed at the same iOS app. Android is not '
            'changed.',
        confirmLabel: 'Import',
        details: [
          ..._fileList(preview),
          for (final note in preview.notes) ...[
            const SizedBox(height: XSpace.s2),
            XNote(note, icon: Icons.info_outline),
          ],
        ],
      );
      if (!ok || !mounted) return;
      await _change(
        'Import Firebase plist',
        XcrossCommands.projectFirebaseImport(file.path),
      );
    } finally {
      if (mounted) setState(() => _fixing = null);
    }
    await _check();
  }

  Future<void> _setBuild(int build) async {
    final services = Services.of(context);
    final project = services.settings.projectPath;
    if (project == null) return;
    setState(() => _fixing = 'build');
    try {
      final (job, events) = await services.jobs.collect(
        'Set build number',
        XcrossCommands.projectVersion(build: '$build'),
        workingDirectory: project,
      );
      if (events.whereType<ProjectVersion>().isEmpty && mounted) {
        await _tell('The build number was not changed', jobError(job));
      }
    } finally {
      if (mounted) setState(() => _fixing = null);
    }
    await _check();
  }

  /// The fix buttons for [row].
  List<Widget> _fixes(InspectRow row, SetupCheckResult result) {
    final code = row.code ?? '';
    final busy = _fixing != null;
    Widget button(
      String label,
      String kind,
      VoidCallback action, {
      IconData? icon,
      bool primary = true,
    }) => XButton(
      label: label,
      icon: icon,
      gated: true,
      variant: primary ? XButtonVariant.primary : XButtonVariant.secondary,
      loading: _fixing == kind,
      loadingLabel: 'Working…',
      onPressed: busy ? null : action,
    );
    return [
      if (code.startsWith('bundle_id.') ||
          (row.id == 'bundle_id' && row.status == InspectStatus.ok))
        button(
          row.status == InspectStatus.ok ? 'Change…' : 'Change bundle ID…',
          'bundle',
          _changeBundleId,
          icon: Icons.edit_outlined,
          primary: row.status != InspectStatus.ok,
        ),
      if (code.startsWith('firebase.') || row.id == 'firebase_app_id')
        button(
          'Import Firebase plist…',
          'firebase',
          _importFirebase,
          icon: Icons.file_open_outlined,
          primary: row.status == InspectStatus.error,
        ),
      if (code == 'appstore.build_not_higher' && result.latestBuild != null)
        button(
          'Set build to ${result.latestBuild! + 1}',
          'build',
          () => _setBuild(result.latestBuild! + 1),
          icon: Icons.exposure_plus_1,
        ),
      if (code == 'appstore.no_app' && row.value != null)
        button(
          'Open App Store Connect',
          'open',
          () => Services.of(context).launcher.openUrl(row.value!),
          icon: Icons.open_in_new,
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([services.settings, controller]),
      builder: (context, _) {
        final project = services.settings.projectPath;
        if (project != _loadedFor) {
          _loadedFor = project;
          _revealed.clear();
          if (project != null) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _check();
            });
          }
        }
        final result = controller.result?.project == project
            ? controller.result
            : null;
        final children = [
          _Header(
            result: result,
            running: controller.running,
            onCheck: project == null || controller.running ? null : _check,
          ),
          const SizedBox(height: XSpace.s4),
          if (project == null)
            const XNote('Open a Flutter project to check its iOS setup.')
          else if (result == null)
            const XNote('Reading the project…')
          else if (result.problem case final problem?)
            XCallout(
              title: 'The check did not run',
              status: XStatus.failed,
              children: [Text(problem)],
            )
          else
            for (final section in result.sections) ...[
              XCard(
                title: section.title,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final row in section.rows)
                      InspectRowView(
                        row: row,
                        revealed: _revealed.contains('${section.id}/${row.id}'),
                        onReveal: () => setState(() {
                          final key = '${section.id}/${row.id}';
                          if (!_revealed.remove(key)) _revealed.add(key);
                        }),
                        fixes: _fixes(row, result),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: XSpace.s4),
            ],
        ];
        return widget.embedded
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children,
              )
            : ListView(
                padding: const EdgeInsets.all(XSpace.s6),
                children: children,
              );
      },
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({
    required this.result,
    required this.running,
    required this.onCheck,
  });

  final SetupCheckResult? result;
  final bool running;
  final VoidCallback? onCheck;

  @override
  Widget build(BuildContext context) {
    final r = result;
    final (status, label) = switch (r) {
      _ when running => (XStatus.running, 'Checking…'),
      null => (XStatus.idle, 'Not checked'),
      _ when r.errors > 0 => (
        XStatus.failed,
        '${r.errors} problem${r.errors == 1 ? '' : 's'} block the upload',
      ),
      _ when r.warnings > 0 => (
        XStatus.warning,
        'Ready, ${r.warnings} warning${r.warnings == 1 ? '' : 's'}',
      ),
      _ => (XStatus.ready, 'Ready for the App Store'),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('iOS setup check', style: XType.title),
            const SizedBox(width: XSpace.s4),
            XStatusBadge(status: status, label: label),
            const Spacer(),
            XButton(
              label: 'Check again',
              icon: Icons.refresh,
              variant: XButtonVariant.secondary,
              loading: running,
              loadingLabel: 'Checking…',
              onPressed: onCheck,
            ),
          ],
        ),
        const SizedBox(height: XSpace.s2),
        const XNote(
          'Everything iOS and the App Store need from this project, read from '
          'its files (and from App Store Connect when a key is saved). Red '
          'rows stop an upload; each says what is wrong and how to fix it.',
        ),
      ],
    );
  }
}

/// One value: status icon, label, value (hidden for keys), copy, where it
/// came from, the explanation and the fixes.
class InspectRowView extends StatelessWidget {
  const InspectRowView({
    super.key,
    required this.row,
    required this.revealed,
    required this.onReveal,
    this.fixes = const [],
  });

  final InspectRow row;
  final bool revealed;
  final VoidCallback onReveal;
  final List<Widget> fixes;

  /// `AIza…p9Q`.
  static String mask(String value) => value.length <= 8
      ? '•' * value.length
      : '${value.substring(0, 4)}…${value.substring(value.length - 3)}';

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    final (icon, colour) = switch (row.status) {
      InspectStatus.ok => (Icons.check_circle, c.success),
      InspectStatus.info => (Icons.info_outline, c.textMuted),
      InspectStatus.warning => (Icons.warning_amber_rounded, c.warning),
      InspectStatus.error => (Icons.error, c.error),
    };
    final value = row.value;
    final shown = value == null
        ? '—'
        : row.secret && !revealed
        ? mask(value)
        : value;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: XSpace.s2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Icon(icon, size: 18, color: colour),
          ),
          const SizedBox(width: XSpace.s3),
          SizedBox(
            width: 210,
            child: Text(
              row.label,
              style: XType.body.copyWith(color: c.textSecondary),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: SelectableText(
                        shown,
                        key: ValueKey('value:${row.id}'),
                        style: XType.mono.copyWith(color: c.textPrimary),
                      ),
                    ),
                    if (value != null && row.secret)
                      XIconButton(
                        icon: revealed
                            ? Icons.visibility_off_outlined
                            : Icons.visibility_outlined,
                        tooltip: revealed ? 'Hide' : 'Show',
                        onPressed: onReveal,
                      ),
                    if (value != null) XCopyButton(text: value),
                    if (row.path case final path?) ...[
                      const SizedBox(width: XSpace.s2),
                      Flexible(
                        child: Text(
                          path,
                          overflow: TextOverflow.ellipsis,
                          style: XType.support.copyWith(color: c.textMuted),
                        ),
                      ),
                    ],
                  ],
                ),
                if (row.message case final message?)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      message,
                      style: XType.support.copyWith(
                        color: row.status == InspectStatus.error
                            ? c.error
                            : c.textMuted,
                      ),
                    ),
                  ),
                if (fixes.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: XSpace.s2),
                    child: Wrap(
                      spacing: XSpace.s2,
                      runSpacing: XSpace.s2,
                      children: fixes,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _BundleIdDialog extends StatefulWidget {
  const _BundleIdDialog({required this.current});
  final String current;

  @override
  State<_BundleIdDialog> createState() => _BundleIdDialogState();
}

class _BundleIdDialogState extends State<_BundleIdDialog> {
  late final _field = TextEditingController(text: widget.current);
  static final _valid = RegExp(r'^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$');

  @override
  void dispose() {
    _field.dispose();
    super.dispose();
  }

  bool get _ok => _valid.hasMatch(_field.text.trim());

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Change bundle ID'),
    content: SizedBox(
      width: 460,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Use the bundle ID of your app in App Store Connect (App '
            'Information > Bundle ID). Every Xcode configuration gets it, and '
            'the test and extension targets move under it.',
          ),
          const SizedBox(height: XSpace.s3),
          TextField(
            key: const Key('bundle-id-field'),
            controller: _field,
            autofocus: true,
            style: XType.mono,
            decoration: InputDecoration(
              labelText: 'Bundle ID',
              hintText: 'com.company.app',
              errorText: _field.text.trim().isEmpty || _ok
                  ? null
                  : 'Letters, digits, "-" and dots, like com.company.app',
            ),
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) {
              if (_ok) Navigator.pop(context, _field.text.trim());
            },
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        key: const Key('bundle-id-next'),
        onPressed: _ok
            ? () => Navigator.pop(context, _field.text.trim())
            : null,
        child: const Text('Preview changes'),
      ),
    ],
  );
}
