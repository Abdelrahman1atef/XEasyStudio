import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../app/services.dart';
import '../../design_system/design_system.dart';
import '../../src/product.dart';
import '../../src/vcs/git_service.dart';
import '../vcs/vcs_actions.dart';
import 'ide_widgets.dart';
import 'workbench.dart';

/// Opens a project folder, asking whether to trust it the first time
/// (spec 044 §4.4). Returns whether a project opened.
Future<bool> openProjectWithTrust(
  BuildContext context,
  Workbench workbench,
  String root,
) async {
  final settings = workbench.ide.settings;
  var trusted = settings.isTrusted(root);
  if (!trusted) {
    final answer = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        icon: const Icon(Icons.shield_outlined),
        title: Text('Trust ${p.basename(root)}?'),
        content: const SizedBox(
          width: 520,
          child: Text(
            'A trusted project can run its own code: build scripts, tasks, tests, the terminal, git hooks and analyzer plugins.\n\n'
            'Open a project you did not write in safe mode: you can read and edit it, and trust it later.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop('safe'),
            child: const Text('Open in safe mode'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop('trust'),
            child: const Text('Trust and open'),
          ),
        ],
      ),
    );
    if (answer == null) return false;
    trusted = answer == 'trust';
  }
  return workbench.openProject(root, trusted: trusted);
}

/// Asks for a folder and opens it.
Future<void> chooseAndOpenProject(
  BuildContext context,
  Workbench workbench,
) async {
  final folder = await getDirectoryPath(confirmButtonText: 'Open');
  if (folder == null || !context.mounted) return;
  if (!File(p.join(folder, 'pubspec.yaml')).existsSync()) {
    final ok = await showXConfirmDialog(
      context,
      title: 'This is not a Flutter project',
      message: 'There is no pubspec.yaml in $folder. Open it anyway?',
      confirmLabel: 'Open anyway',
    );
    if (!ok || !context.mounted) return;
  }
  await openProjectWithTrust(context, workbench, folder);
}

/// Clone, then open.
Future<void> cloneAndOpen(BuildContext context, Workbench workbench) async {
  final ide = workbench.ide;
  final path = await cloneRepository(
    context,
    workbench.session,
    (root) => GitService(
      launcher: ide.launcher,
      root: root,
      gitExecutable: () => ide.environment.git?.path,
    ),
  );
  if (path == null || !context.mounted) return;
  await openProjectWithTrust(context, workbench, path);
}

/// `flutter create`, then open.
Future<void> newFlutterProject(
  BuildContext context,
  Workbench workbench,
) async {
  final ide = workbench.ide;
  final flutter = ide.environment.flutterCommand;
  if (flutter == null) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      const SnackBar(
        content: Text(
          'No Flutter SDK found. Choose it in Settings → Environment.',
        ),
      ),
    );
    return;
  }
  final name = TextEditingController(text: 'my_app');
  final org = TextEditingController(text: 'com.example');
  String? parent;
  final go = await showDialog<bool>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: const Text('New Flutter project'),
        content: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: name,
                decoration: const InputDecoration(
                  labelText: 'Project name (lower_case_with_underscores)',
                ),
              ),
              TextField(
                controller: org,
                decoration: const InputDecoration(
                  labelText: 'Organization (bundle id prefix)',
                ),
              ),
              const SizedBox(height: XSpace.s3),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      parent ?? 'Choose where to create it',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  TextButton(
                    onPressed: () async {
                      final dir = await getDirectoryPath(
                        confirmButtonText: 'Choose',
                      );
                      if (dir != null) setState(() => parent = dir);
                    },
                    child: const Text('Choose folder…'),
                  ),
                ],
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed:
                parent == null ||
                    !RegExp(r'^[a-z][a-z0-9_]*$').hasMatch(name.text.trim())
                ? null
                : () => Navigator.of(context).pop(true),
            child: const Text('Create'),
          ),
        ],
      ),
    ),
  );
  final projectName = name.text.trim();
  final organization = org.text.trim();
  disposeAfterClose([name, org]);
  if (go != true || parent == null || !context.mounted) return;
  final target = p.join(parent!, projectName);
  final messenger = ScaffoldMessenger.maybeOf(context);
  messenger?.showSnackBar(SnackBar(content: Text('Creating $projectName…')));
  final result = await ide.launcher.run(
    flutter,
    [
      'create',
      '--org',
      organization,
      '--platforms',
      'ios,android',
      projectName,
    ],
    workingDirectory: parent,
    environment: ide.environment.buildEnvironment(),
    timeout: const Duration(minutes: 5),
  );
  if (!context.mounted) return;
  if (!result.ok) {
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('flutter create failed'),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(child: SelectableText(result.message)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Close'),
          ),
        ],
      ),
    );
    return;
  }
  ide.settings.trust(target);
  await workbench.openProject(target, trusted: true);
}

/// The window without a project (spec 044 §1 "Welcome screen").
class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({super.key, required this.workbench});

  final Workbench workbench;

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    final settings = Services.of(context).ide.settings;
    return Container(
      color: c.canvas,
      alignment: Alignment.center,
      child: SizedBox(
        width: 760,
        height: 480,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: 260,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const XBrand(),
                  const SizedBox(height: XSpace.s2),
                  Text(
                    'Edit, build and ship Flutter apps for iPhone.',
                    style: XType.support.copyWith(color: c.textSecondary),
                  ),
                  const SizedBox(height: XSpace.s6),
                  _action(
                    context,
                    Icons.folder_open,
                    'Open…',
                    () => chooseAndOpenProject(context, workbench),
                  ),
                  _action(
                    context,
                    Icons.download_outlined,
                    'Clone repository…',
                    () => cloneAndOpen(context, workbench),
                  ),
                  _action(
                    context,
                    Icons.add_box_outlined,
                    'New Flutter project…',
                    () => newFlutterProject(context, workbench),
                  ),
                  const Spacer(),
                  if (workbench.opening) const LinearProgressIndicator(),
                  if (workbench.openError != null)
                    Text(
                      workbench.openError!,
                      style: XType.support.copyWith(color: c.error),
                    ),
                  Text(
                    productName,
                    style: XType.statusMeta.copyWith(color: c.textMuted),
                  ),
                ],
              ),
            ),
            const SizedBox(width: XSpace.s6),
            Expanded(
              child: Material(
                color: c.surface,
                shape: RoundedRectangleBorder(
                  side: BorderSide(color: c.border),
                  borderRadius: BorderRadius.circular(XRadius.md),
                ),
                clipBehavior: Clip.antiAlias,
                child: ListenableBuilder(
                  listenable: settings,
                  builder: (context, _) => settings.recentProjects.isEmpty
                      ? Center(
                          child: Text(
                            'Projects you open appear here.',
                            style: XType.support.copyWith(color: c.textMuted),
                          ),
                        )
                      : ListView(
                          padding: const EdgeInsets.all(XSpace.s2),
                          children: [
                            for (final root in settings.recentProjects)
                              ListTile(
                                leading: CircleAvatar(
                                  radius: 16,
                                  backgroundColor: c.primary.withValues(
                                    alpha: 0.18,
                                  ),
                                  child: Text(
                                    p
                                        .basename(root)
                                        .characters
                                        .first
                                        .toUpperCase(),
                                    style: TextStyle(color: c.primary),
                                  ),
                                ),
                                title: Text(p.basename(root)),
                                subtitle: Text(
                                  root,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                trailing: IconButton(
                                  tooltip: 'Remove from the list',
                                  icon: const Icon(Icons.close, size: 16),
                                  onPressed: () => settings.forgetProject(root),
                                ),
                                onTap: () => unawaited(
                                  openProjectWithTrust(
                                    context,
                                    workbench,
                                    root,
                                  ),
                                ),
                              ),
                          ],
                        ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _action(
    BuildContext context,
    IconData icon,
    String label,
    VoidCallback onTap,
  ) {
    final c = XTheme.of(context).colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: XSpace.s2),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(XRadius.sm),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            vertical: XSpace.s2,
            horizontal: XSpace.s2,
          ),
          child: Row(
            children: [
              Icon(icon, size: 20, color: c.primary),
              const SizedBox(width: XSpace.s3),
              Flexible(
                child: Text(
                  label,
                  overflow: TextOverflow.ellipsis,
                  style: XType.body.copyWith(color: c.textPrimary),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
