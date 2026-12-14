import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

/// What a task runs: `flutter`, `dart` (resolved from the SDK) or a program.
enum TaskProgram { flutter, dart, program }

/// A task in the Tools menu and Search Everywhere (spec 044 §3.6).
class TaskDefinition {
  const TaskDefinition({
    required this.id,
    required this.title,
    required this.group,
    required this.program,
    this.executable,
    this.arguments = const [],
    this.workingDirectory,
    this.description,
    this.mutatesProject = true,
  });

  final String id;
  final String title;

  /// Pub, Build, Test, Project scripts, External tools.
  final String group;
  final TaskProgram program;

  /// For [TaskProgram.program].
  final String? executable;
  final List<String> arguments;

  /// Relative to the project root; `null` is the root.
  final String? workingDirectory;
  final String? description;

  /// Runs project code or changes files (not allowed in safe mode).
  final bool mutatesProject;

  String get commandLine => [
    switch (program) {
      TaskProgram.flutter => 'flutter',
      TaskProgram.dart => 'dart',
      TaskProgram.program => executable ?? '',
    },
    ...arguments.map((a) => a.contains(' ') ? '"$a"' : a),
  ].join(' ');
}

/// The tasks every Flutter project has.
const builtInTasks = [
  TaskDefinition(
    id: 'pub.get',
    title: 'Pub get',
    group: 'Pub',
    program: TaskProgram.flutter,
    arguments: ['pub', 'get'],
  ),
  TaskDefinition(
    id: 'pub.upgrade',
    title: 'Pub upgrade',
    group: 'Pub',
    program: TaskProgram.flutter,
    arguments: ['pub', 'upgrade'],
  ),
  TaskDefinition(
    id: 'pub.outdated',
    title: 'Pub outdated',
    group: 'Pub',
    program: TaskProgram.flutter,
    arguments: ['pub', 'outdated'],
    mutatesProject: false,
  ),
  TaskDefinition(
    id: 'flutter.clean',
    title: 'Flutter clean',
    group: 'Build',
    program: TaskProgram.flutter,
    arguments: ['clean'],
  ),
  TaskDefinition(
    id: 'build_runner.build',
    title: 'build_runner build',
    group: 'Build',
    program: TaskProgram.dart,
    arguments: ['run', 'build_runner', 'build', '--delete-conflicting-outputs'],
  ),
  TaskDefinition(
    id: 'build_runner.watch',
    title: 'build_runner watch',
    group: 'Build',
    program: TaskProgram.dart,
    arguments: ['run', 'build_runner', 'watch', '--delete-conflicting-outputs'],
  ),
  TaskDefinition(
    id: 'gen-l10n',
    title: 'Generate localizations (gen-l10n)',
    group: 'Build',
    program: TaskProgram.flutter,
    arguments: ['gen-l10n'],
  ),
  TaskDefinition(
    id: 'dart.fix',
    title: 'Dart fix --apply',
    group: 'Code',
    program: TaskProgram.dart,
    arguments: ['fix', '--apply'],
  ),
  TaskDefinition(
    id: 'dart.format',
    title: 'Dart format (whole project)',
    group: 'Code',
    program: TaskProgram.dart,
    arguments: ['format', '.'],
  ),
  TaskDefinition(
    id: 'flutter.analyze',
    title: 'Flutter analyze',
    group: 'Code',
    program: TaskProgram.flutter,
    arguments: ['analyze'],
    mutatesProject: false,
  ),
  TaskDefinition(
    id: 'flutter.test',
    title: 'Flutter test (all)',
    group: 'Test',
    program: TaskProgram.flutter,
    arguments: ['test'],
  ),
  TaskDefinition(
    id: 'flutter.doctor',
    title: 'Flutter doctor',
    group: 'Tools',
    program: TaskProgram.flutter,
    arguments: ['doctor', '-v'],
    mutatesProject: false,
  ),
];

/// Scripts found in the project: Makefile targets, melos scripts and
/// `tool/*.dart`. They run only when clicked.
Future<List<TaskDefinition>> detectProjectTasks(String root) async {
  final tasks = <TaskDefinition>[];
  final makefile = File(p.join(root, 'Makefile'));
  if (await makefile.exists()) {
    final targets = <String>{};
    for (final line in await makefile.readAsLines()) {
      final m = RegExp(r'^([A-Za-z0-9][A-Za-z0-9_.\-]*)\s*:(?!=)')
          .firstMatch(line);
      if (m != null && !m[1]!.startsWith('.')) targets.add(m[1]!);
    }
    for (final target in targets) {
      tasks.add(
        TaskDefinition(
          id: 'make.$target',
          title: 'make $target',
          group: 'Project scripts',
          program: TaskProgram.program,
          executable: 'make',
          arguments: [target],
        ),
      );
    }
  }
  final melos = File(p.join(root, 'melos.yaml'));
  if (await melos.exists()) {
    try {
      final yaml = loadYaml(await melos.readAsString());
      final scripts = yaml is YamlMap ? yaml['scripts'] : null;
      if (scripts is YamlMap) {
        for (final key in scripts.keys) {
          tasks.add(
            TaskDefinition(
              id: 'melos.$key',
              title: 'melos run $key',
              group: 'Project scripts',
              program: TaskProgram.dart,
              arguments: ['run', 'melos', 'run', '$key'],
            ),
          );
        }
      }
    } on Object {
      // A broken melos.yaml lists no scripts.
    }
  }
  final tool = Directory(p.join(root, 'tool'));
  if (await tool.exists()) {
    await for (final entity in tool.list()) {
      if (entity is File && entity.path.endsWith('.dart')) {
        final name = p.basename(entity.path);
        tasks.add(
          TaskDefinition(
            id: 'tool.$name',
            title: 'dart run tool/$name',
            group: 'Project scripts',
            program: TaskProgram.dart,
            arguments: ['run', 'tool/$name'],
          ),
        );
      }
    }
  }
  return tasks;
}

/// A user-defined command (like Android Studio's External Tools).
class ExternalTool {
  const ExternalTool({
    required this.name,
    required this.program,
    this.arguments = '',
    this.workingDirectory = r'$ProjectDir$',
    this.shortcut = '',
  });

  factory ExternalTool.fromJson(Object? json) {
    final m = json is Map ? json : const {};
    String text(String key, [String fallback = '']) =>
        m[key] is String ? m[key] as String : fallback;
    return ExternalTool(
      name: text('name', 'Tool'),
      program: text('program'),
      arguments: text('arguments'),
      workingDirectory: text('workingDirectory', r'$ProjectDir$'),
      shortcut: text('shortcut'),
    );
  }

  final String name;
  final String program;

  /// A command line; macros are expanded before it is split.
  final String arguments;
  final String workingDirectory;
  final String shortcut;

  Map<String, Object?> toJson() => {
    'name': name,
    'program': program,
    'arguments': arguments,
    'workingDirectory': workingDirectory,
    'shortcut': shortcut,
  };
}

/// What macros expand to when a tool runs.
class MacroContext {
  const MacroContext({
    required this.projectDir,
    this.filePath,
    this.selectedText,
    this.line,
    this.column,
  });

  final String projectDir;
  final String? filePath;
  final String? selectedText;

  /// 1-based.
  final int? line;
  final int? column;
}

/// The macros a tool may use, with what each means.
const toolMacros = {
  r'$ProjectDir$': 'The project folder',
  r'$FilePath$': 'The open file',
  r'$FileDir$': 'The open file’s folder',
  r'$FileName$': 'The open file’s name',
  r'$FileNameWithoutExtension$': 'The open file’s name without extension',
  r'$FileRelativePath$': 'The open file, relative to the project',
  r'$SelectedText$': 'The selected text',
  r'$LineNumber$': 'The caret line',
  r'$ColumnNumber$': 'The caret column',
};

String expandMacros(String text, MacroContext context) {
  final file = context.filePath;
  final values = {
    r'$ProjectDir$': context.projectDir,
    r'$FilePath$': file ?? '',
    r'$FileDir$': file == null ? '' : p.dirname(file),
    r'$FileName$': file == null ? '' : p.basename(file),
    r'$FileNameWithoutExtension$': file == null
        ? ''
        : p.basenameWithoutExtension(file),
    r'$FileRelativePath$': file == null
        ? ''
        : p.relative(file, from: context.projectDir),
    r'$SelectedText$': context.selectedText ?? '',
    r'$LineNumber$': '${context.line ?? ''}',
    r'$ColumnNumber$': '${context.column ?? ''}',
  };
  var result = text;
  for (final entry in values.entries) {
    result = result.replaceAll(entry.key, entry.value);
  }
  return result;
}
