import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../../app/services.dart';
import '../../design_system/design_system.dart';

/// Opens the system folder picker for the project; tests replace it.
@visibleForTesting
Future<String?> Function({String? initialDirectory}) pickProjectFolder =
    ({String? initialDirectory}) => getDirectoryPath(
      initialDirectory: initialDirectory,
      confirmButtonText: 'Open project',
    );

Future<String?> _browse(StudioServices services) {
  final current = services.settings.projectPath;
  return pickProjectFolder(
    initialDirectory: current != null && Directory(current).existsSync()
        ? current
        : null,
  );
}

/// Asks for the Flutter project folder and opens it.
Future<void> chooseProject(StudioServices services) async {
  final path = await _browse(services);
  if (path != null) await setProject(services, path);
}

/// Opens the project at [path]; null or blank closes it.
Future<void> setProject(StudioServices services, String? path) {
  final chosen = path?.trim() ?? '';
  return services.settings.update(
    (s) => s.projectPath = chosen.isEmpty ? null : chosen,
  );
}

/// The open project's folder as a path to edit, type or paste, with
/// "Browse…".
class ProjectPathField extends StatelessWidget {
  const ProjectPathField({super.key});

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    // Used as a const widget: follow the settings itself.
    return ListenableBuilder(
      listenable: services.settings,
      builder: (context, _) {
        final path = services.settings.projectPath;
        return XFilePickerField(
          key: const ValueKey('project-path'),
          label: 'Flutter project folder',
          hint: 'The folder with pubspec.yaml and the ios/ folder.',
          value: path,
          error: path != null && !Directory(path).existsSync()
              ? 'This folder does not exist.'
              : null,
          onBrowse: () => _browse(services),
          onChanged: (value) => setProject(services, value),
        );
      },
    );
  }
}
