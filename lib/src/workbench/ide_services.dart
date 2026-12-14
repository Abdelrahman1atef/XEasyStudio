import 'package:flutter/foundation.dart';

import '../env/environment_service.dart';
import '../licence/key_store.dart';
import '../run/task_runner.dart';
import 'actions.dart';
import 'ide_settings.dart';
import 'tool_launcher.dart';

/// The IDE's long-lived objects (spec 044 §4.2), created once and held by
/// `StudioServices.ide`. Per-project objects live in a project session.
class IdeServices {
  IdeServices({
    IdeSettings? settings,
    ToolLauncher? launcher,
    this.configDirectory,
    LicenceKeyStore? secretStore,
    String? Function()? xcrossExecutable,
    EnvironmentService? environment,
  }) : settings = settings ?? IdeSettings(),
       launcher = launcher ?? IoToolLauncher() {
    this.environment =
        environment ??
        EnvironmentService(
          settings: this.settings,
          launcher: this.launcher,
          configDirectory: configDirectory,
          secretStore: secretStore,
          xcrossExecutable: xcrossExecutable,
        );
    tasks = TaskCenter(this.launcher);
    this.settings.addListener(_settingsChanged);
    _keymap = _buildKeymap();
  }

  final IdeSettings settings;
  final ToolLauncher launcher;

  /// Studio's settings folder; `null` in tests (nothing is written).
  final String? configDirectory;
  late final EnvironmentService environment;

  /// Task, tool and test runs (the Run tool window).
  late final TaskCenter tasks;

  final ActionRegistry actions = ActionRegistry();

  /// Run when the window closes (stop the analysis server, terminals, saves).
  final List<Future<void> Function()> exitHooks = [];

  Future<void> runExitHooks() async {
    for (final hook in List.of(exitHooks)) {
      try {
        await hook();
      } on Object {
        // Closing must not be blocked.
      }
    }
    await tasks.stopAll();
  }

  late Keymap _keymap;
  final ValueNotifier<Keymap> keymapNotifier = ValueNotifier(
    Keymap(KeymapPreset.androidStudio),
  );
  KeymapPreset? _preset;
  Map<String, String>? _custom;

  Keymap get keymap => _keymap;

  Keymap _buildKeymap() {
    _preset = settings.keymap;
    _custom = Map.of(settings.customShortcuts);
    final keymap = Keymap(settings.keymap, settings.customShortcuts);
    keymapNotifier.value = keymap;
    return keymap;
  }

  void _settingsChanged() {
    if (_preset != settings.keymap ||
        !mapEquals(_custom, settings.customShortcuts)) {
      _keymap = _buildKeymap();
    }
    environment.refresh();
  }
}
