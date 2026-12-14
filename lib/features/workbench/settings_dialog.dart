import 'dart:async';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';

import '../../app/services.dart';
import '../../design_system/design_system.dart';
import '../../src/cli/secret_redactor.dart';
import '../../src/env/environment_service.dart';
import '../../src/run/tasks.dart';
import '../../src/state/settings.dart';
import '../../src/terminal/terminal_session.dart';
import '../../src/workbench/actions.dart';
import '../../src/workbench/ide_settings.dart';
import '../adapters/hosted_pages.dart';
import 'ide_widgets.dart';
import 'project_session.dart';

enum SettingsPage {
  appearance('Appearance & layout', Icons.palette_outlined),
  keymap('Keymap', Icons.keyboard_outlined),
  editor('Editor', Icons.edit_note),
  environment('Environment', Icons.terminal),
  vcs('Version control', Icons.account_tree_outlined),
  tools('Tools', Icons.build_outlined),
  studio('Studio (licence, engine, reports)', Icons.settings_outlined);

  const SettingsPage(this.title, this.icon);
  final String title;
  final IconData icon;
}

/// Settings (Ctrl+Alt+S), spec 044 §3.5, §3.9.
Future<void> showIdeSettings(
  BuildContext context, {
  ProjectSession? session,
  SettingsPage page = SettingsPage.appearance,
}) => showDialog<void>(
  context: context,
  builder: (_) => _SettingsDialog(session: session, initial: page),
);

class _SettingsDialog extends StatefulWidget {
  const _SettingsDialog({required this.session, required this.initial});
  final ProjectSession? session;
  final SettingsPage initial;

  @override
  State<_SettingsDialog> createState() => _SettingsDialogState();
}

class _SettingsDialogState extends State<_SettingsDialog> {
  late SettingsPage _page = widget.initial;
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    final filter = _search.text.trim().toLowerCase();
    final pages = SettingsPage.values
        .where(
          (pg) =>
              filter.isEmpty ||
              pg.title.toLowerCase().contains(filter) ||
              _keywords(pg).contains(filter),
        )
        .toList();
    return Dialog(
      insetPadding: const EdgeInsets.all(XSpace.s6),
      child: SizedBox(
        width: 1040,
        height: 680,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Material(
              color: c.navigator,
              child: SizedBox(
                width: 250,
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(XSpace.s3),
                      child: TextField(
                        controller: _search,
                        decoration: const InputDecoration(
                          prefixIcon: Icon(Icons.search, size: 18),
                          hintText: 'Search settings',
                          isDense: true,
                        ),
                        onChanged: (_) => setState(() {}),
                      ),
                    ),
                    Expanded(
                      child: ListView(
                        children: [
                          for (final pg in pages)
                            ListTile(
                              dense: true,
                              selected: pg == _page,
                              leading: Icon(pg.icon, size: 18),
                              title: Text(pg.title),
                              onTap: () => setState(() => _page = pg),
                            ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(
                      XSpace.s6,
                      XSpace.s4,
                      XSpace.s3,
                      XSpace.s2,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            _page.title,
                            style: XType.section.copyWith(color: c.textPrimary),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Close',
                          icon: const Icon(Icons.close),
                          onPressed: () => Navigator.of(context).pop(),
                        ),
                      ],
                    ),
                  ),
                  const Divider(height: 1),
                  Expanded(
                    child: switch (_page) {
                      SettingsPage.appearance => const _AppearancePage(),
                      SettingsPage.keymap => const _KeymapPage(),
                      SettingsPage.editor => const _EditorPage(),
                      SettingsPage.environment => _EnvironmentPage(
                        session: widget.session,
                      ),
                      SettingsPage.vcs => const _VcsPage(),
                      SettingsPage.tools => const _ToolsPage(),
                      SettingsPage.studio => HostedPage(
                        child: StudioPage.studioSettings.page,
                      ),
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  static String _keywords(SettingsPage page) => switch (page) {
    SettingsPage.appearance => 'theme dark light classic layout',
    SettingsPage.keymap => 'shortcut keys android studio vs code',
    SettingsPage.editor => 'font size wrap auto save format history',
    SettingsPage.environment =>
      'flutter sdk dart git path variables secrets env',
    SettingsPage.vcs => 'git pull rebase merge',
    SettingsPage.tools => 'external tools terminal shell powershell',
    SettingsPage.studio => 'licence pass engine xcross reports',
  };
}

Widget _section(BuildContext context, String title, List<Widget> children) {
  final c = XTheme.of(context).colors;
  return Padding(
    padding: const EdgeInsets.only(bottom: XSpace.s6),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: XType.card.copyWith(color: c.textPrimary)),
        const SizedBox(height: XSpace.s2),
        ...children,
      ],
    ),
  );
}

class _AppearancePage extends StatelessWidget {
  const _AppearancePage();

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final ide = services.ide.settings;
    return ListenableBuilder(
      listenable: Listenable.merge([ide, services.settings]),
      builder: (context, _) => ListView(
        padding: const EdgeInsets.all(XSpace.s6),
        children: [
          _section(context, 'Theme', [
            SegmentedButton<ThemePreference>(
              segments: const [
                ButtonSegment(value: ThemePreference.dark, label: Text('Dark')),
                ButtonSegment(
                  value: ThemePreference.light,
                  label: Text('Light'),
                ),
                ButtonSegment(
                  value: ThemePreference.system,
                  label: Text('Like Windows'),
                ),
              ],
              selected: {services.settings.theme},
              onSelectionChanged: (s) =>
                  services.settings.update((x) => x.theme = s.first),
            ),
          ]),
          _section(context, 'Window layout', [
            RadioGroup<WindowLayout>(
              groupValue: ide.layout,
              onChanged: (v) => ide.layout = v ?? ide.layout,
              child: const Column(
                children: [
                  RadioListTile<WindowLayout>(
                    value: WindowLayout.ide,
                    title: Text('IDE workbench'),
                    subtitle: Text(
                      'Code editor, git, terminal and tool windows, like Android Studio.',
                    ),
                  ),
                  RadioListTile<WindowLayout>(
                    value: WindowLayout.classic,
                    title: Text('Classic pages'),
                    subtitle: Text(
                      'The page layout from before. It stays for one release (spec 044 D3).',
                    ),
                  ),
                ],
              ),
            ),
            if (ideDefine)
              const Text(
                'The developer switch STUDIO_IDE=true keeps the IDE on in this build.',
              ),
          ]),
        ],
      ),
    );
  }
}

class _KeymapPage extends StatefulWidget {
  const _KeymapPage();

  @override
  State<_KeymapPage> createState() => _KeymapPageState();
}

class _KeymapPageState extends State<_KeymapPage> {
  final _filter = TextEditingController();

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  Future<void> _edit(IdeAction action) async {
    final ide = Services.of(context).ide;
    final current = ide.keymap
        .shortcutsOf(action.id)
        .map((s) => s.label)
        .join(', ');
    final controller = TextEditingController(text: current);
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Shortcut for ${action.title}'),
        content: SizedBox(
          width: 420,
          child: TextField(
            controller: controller,
            autofocus: true,
            decoration: const InputDecoration(
              labelText: 'Shortcuts, comma separated',
              helperText: 'For example: Ctrl+Shift+A, Alt+F7, Shift Shift. Empty removes it.',
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop('\u0000reset'),
            child: const Text('Reset to default'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    disposeAfterClose([controller]);
    if (result == null) return;
    ide.settings.update((s) {
      final custom = Map.of(s.customShortcuts);
      if (result == '\u0000reset') {
        custom.remove(action.id);
      } else {
        final parts = result
            .split(',')
            .map((x) => x.trim())
            .where((x) => x.isNotEmpty);
        final bad = parts.where((x) => ShortcutSpec.parse(x) == null).toList();
        if (bad.isNotEmpty) {
          ScaffoldMessenger.maybeOf(context)?.showSnackBar(
            SnackBar(content: Text('Not understood: ${bad.join(', ')}')),
          );
          return;
        }
        custom[action.id] = parts.join(', ');
      }
      s.customShortcuts = custom;
    });
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final ide = Services.of(context).ide;
    final c = XTheme.of(context).colors;
    final keymap = ide.keymap;
    final conflicts = keymap.conflicts;
    final filter = _filter.text.toLowerCase();
    final actions =
        ide.actions.all
            .where(
              (a) =>
                  filter.isEmpty ||
                  a.title.toLowerCase().contains(filter) ||
                  (keymap.labelOf(a.id) ?? '').toLowerCase().contains(filter),
            )
            .toList()
          ..sort(
            (a, b) =>
                '${a.category}${a.title}'.compareTo('${b.category}${b.title}'),
          );
    return Padding(
      padding: const EdgeInsets.all(XSpace.s6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              SegmentedButton<KeymapPreset>(
                segments: const [
                  ButtonSegment(
                    value: KeymapPreset.androidStudio,
                    label: Text('Android Studio'),
                  ),
                  ButtonSegment(
                    value: KeymapPreset.vsCode,
                    label: Text('VS Code'),
                  ),
                ],
                selected: {ide.settings.keymap},
                onSelectionChanged: (s) {
                  ide.settings.update((x) => x.keymap = s.first);
                  setState(() {});
                },
              ),
              const SizedBox(width: XSpace.s4),
              Expanded(
                child: TextField(
                  controller: _filter,
                  decoration: const InputDecoration(
                    prefixIcon: Icon(Icons.search, size: 18),
                    hintText: 'Find an action or a shortcut',
                    isDense: true,
                  ),
                  onChanged: (_) => setState(() {}),
                ),
              ),
            ],
          ),
          if (conflicts.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: XSpace.s2),
              child: Text(
                'Conflicts: ${conflicts.entries.map((e) => '${e.key.label} (${e.value.length} actions)').join(', ')}. The first action wins.',
                style: XType.support.copyWith(color: c.warning),
              ),
            ),
          const SizedBox(height: XSpace.s3),
          Expanded(
            child: ListView(
              children: [
                for (final a in actions)
                  ListTile(
                    dense: true,
                    leading: Icon(a.icon ?? Icons.bolt_outlined, size: 18),
                    title: Text(a.title),
                    subtitle: Text(a.category),
                    trailing: Text(
                      keymap.shortcutsOf(a.id).map((s) => s.label).join(', '),
                      style: XType.statusMeta.copyWith(
                        color:
                            keymap.shortcutsOf(a.id).any(conflicts.containsKey)
                            ? c.warning
                            : c.textSecondary,
                      ),
                    ),
                    onTap: () => _edit(a),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _EditorPage extends StatelessWidget {
  const _EditorPage();

  @override
  Widget build(BuildContext context) {
    final settings = Services.of(context).ide.settings;
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) => ListView(
        padding: const EdgeInsets.all(XSpace.s6),
        children: [
          _section(context, 'Font', [
            Row(
              children: [
                const Text('Size'),
                Expanded(
                  child: Slider(
                    value: settings.editorFontSize,
                    min: 9,
                    max: 24,
                    divisions: 30,
                    label: settings.editorFontSize.toStringAsFixed(1),
                    onChanged: (v) =>
                        settings.update((s) => s.editorFontSize = v),
                  ),
                ),
                Text(settings.editorFontSize.toStringAsFixed(1)),
              ],
            ),
          ]),
          _section(context, 'Behaviour', [
            SwitchListTile(
              value: settings.autoSave,
              onChanged: (v) => settings.update((s) => s.autoSave = v),
              title: const Text('Save files when the window loses focus'),
            ),
            SwitchListTile(
              value: settings.formatOnSave,
              onChanged: (v) => settings.update((s) => s.formatOnSave = v),
              title: const Text('Format Dart files on save'),
            ),
            SwitchListTile(
              value: settings.wordWrap,
              onChanged: (v) => settings.update((s) => s.wordWrap = v),
              title: const Text('Wrap long lines'),
            ),
          ]),
          _section(context, 'Local history', [
            Row(
              children: [
                const Text('Keep snapshots for'),
                const SizedBox(width: XSpace.s3),
                DropdownButton<int>(
                  value:
                      const [7, 14, 30, 90].contains(settings.localHistoryDays)
                      ? settings.localHistoryDays
                      : 14,
                  items: [
                    for (final d in const [7, 14, 30, 90])
                      DropdownMenuItem(value: d, child: Text('$d days')),
                  ],
                  onChanged: (v) =>
                      settings.update((s) => s.localHistoryDays = v ?? 14),
                ),
              ],
            ),
          ]),
        ],
      ),
    );
  }
}

class _EnvironmentPage extends StatefulWidget {
  const _EnvironmentPage({required this.session});
  final ProjectSession? session;

  @override
  State<_EnvironmentPage> createState() => _EnvironmentPageState();
}

class _EnvironmentPageState extends State<_EnvironmentPage> {
  final Map<String, String?> _versions = {};
  List<({TextEditingController name, TextEditingController value, bool secret})>
  _rows = [];
  bool _loadedRows = false;
  bool _saving = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_loadedRows) return;
    _loadedRows = true;
    final session = widget.session;
    if (session == null) return;
    final env = Services.of(context).ide.environment;
    _rows = [
      for (final v in env.variablesOf(session.root))
        (
          name: TextEditingController(text: v.name),
          value: TextEditingController(
            text: v.secret
                ? (env.secretValue(session.root, v.name) ?? '')
                : v.value,
          ),
          secret: v.secret,
        ),
    ];
  }

  @override
  void dispose() {
    for (final r in _rows) {
      r.name.dispose();
      r.value.dispose();
    }
    super.dispose();
  }

  Future<void> _check(EnvironmentService env) async {
    final tools = {
      'Flutter': env.flutterCommand,
      'Dart': env.dartExecutable,
      'git': env.git?.path,
    };
    for (final entry in tools.entries) {
      setState(() => _versions[entry.key] = '…');
      final path = entry.value;
      final version = path == null ? null : await env.versionOf(path);
      if (mounted) {
        setState(() => _versions[entry.key] = version ?? 'not found');
      }
    }
  }

  Future<void> _saveVariables(EnvironmentService env) async {
    final session = widget.session!;
    final vars = <EnvVar>[];
    for (final r in _rows) {
      final name = r.name.text.trim();
      if (name.isEmpty) continue;
      if (!RegExp(r'^[A-Za-z_][A-Za-z0-9_]*$').hasMatch(name)) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text('"$name" is not a valid variable name.')),
        );
        return;
      }
      vars.add(EnvVar(name, r.value.text, secret: r.secret));
    }
    setState(() => _saving = true);
    for (final old in env.secretValues(session.root)) {
      SecretRedactor.unregisterProcessSecret(old);
    }
    final ok = await env.setVariables(session.root, vars);
    for (final value in env.secretValues(session.root)) {
      SecretRedactor.registerProcessSecret(value);
    }
    if (!mounted) return;
    setState(() => _saving = false);
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(
          ok
              ? 'Saved. New terminals and runs use them.'
              : 'Saved, but the secret store could not be written.',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ide = Services.of(context).ide;
    final env = ide.environment;
    final c = XTheme.of(context).colors;
    Widget toolRow(
      String label,
      String? path,
      String? source, {
      VoidCallback? onBrowse,
      VoidCallback? onReset,
    }) => Padding(
      padding: const EdgeInsets.only(bottom: XSpace.s2),
      child: Row(
        children: [
          SizedBox(
            width: 110,
            child: Text(
              label,
              style: XType.body.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText(
                  path ?? 'Not found',
                  style: XType.mono.copyWith(
                    color: path == null ? c.error : c.textPrimary,
                  ),
                ),
                Text(
                  [
                    if (source != null) 'From $source',
                    if (_versions[label] != null) _versions[label]!,
                  ].join(' · '),
                  style: XType.statusMeta.copyWith(color: c.textMuted),
                ),
              ],
            ),
          ),
          if (onBrowse != null)
            TextButton(onPressed: onBrowse, child: const Text('Choose…')),
          if (onReset != null)
            TextButton(onPressed: onReset, child: const Text('Automatic')),
        ],
      ),
    );
    return ListenableBuilder(
      listenable: Listenable.merge([ide.settings, env]),
      builder: (context, _) {
        final flutter = env.flutterRoot;
        final git = env.git;
        return ListView(
          padding: const EdgeInsets.all(XSpace.s6),
          children: [
            _section(context, 'SDKs and tools', [
              Text(
                'Nothing is bundled: the IDE uses the Flutter SDK, Dart and git on this PC (spec 044 D7).',
                style: XType.support.copyWith(color: c.textSecondary),
              ),
              const SizedBox(height: XSpace.s3),
              toolRow(
                'Flutter',
                flutter?.path,
                flutter?.source,
                onBrowse: () async {
                  final dir = await getDirectoryPath(
                    confirmButtonText: 'Use this SDK',
                  );
                  if (dir != null) {
                    ide.settings.update((s) => s.flutterSdk = dir);
                  }
                },
                onReset: ide.settings.flutterSdk == null
                    ? null
                    : () => ide.settings.update((s) => s.flutterSdk = null),
              ),
              toolRow(
                'Dart',
                env.dartExecutable,
                flutter == null ? 'PATH' : 'the Flutter SDK',
              ),
              toolRow(
                'git',
                git?.path,
                git?.source,
                onBrowse: () async {
                  final file = await openFile(
                    acceptedTypeGroups: const [
                      XTypeGroup(label: 'git', extensions: ['exe']),
                    ],
                  );
                  if (file != null) {
                    ide.settings.update((s) => s.gitExecutable = file.path);
                  }
                },
                onReset: ide.settings.gitExecutable == null
                    ? null
                    : () => ide.settings.update((s) => s.gitExecutable = null),
              ),
              toolRow(
                'Git Bash',
                env.gitBash,
                env.gitBash == null ? null : 'next to git',
              ),
              toolRow(
                'xcross',
                env.xcross,
                env.xcross == null ? null : 'Studio settings',
              ),
              if (git == null)
                Text(
                  'Install Git for Windows (git-scm.com) to use version control. It also installs Git Credential Manager for GitHub and GitLab sign-in.',
                  style: XType.support.copyWith(color: c.warning),
                ),
              const SizedBox(height: XSpace.s2),
              OutlinedButton(
                onPressed: () => _check(env),
                child: const Text('Check versions'),
              ),
            ]),
            _section(context, 'Project environment variables', [
              if (widget.session == null)
                Text(
                  'Open a project to set its variables.',
                  style: XType.support.copyWith(color: c.textMuted),
                )
              else ...[
                Text(
                  'Given to the terminal, tasks, tests and runs of ${widget.session!.name}. Secret values are stored with Windows protection (DPAPI) and hidden in output and reports.',
                  style: XType.support.copyWith(color: c.textSecondary),
                ),
                const SizedBox(height: XSpace.s2),
                for (var i = 0; i < _rows.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(bottom: XSpace.s1),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 200,
                          child: TextField(
                            controller: _rows[i].name,
                            decoration: const InputDecoration(
                              hintText: 'NAME',
                              isDense: true,
                            ),
                          ),
                        ),
                        const SizedBox(width: XSpace.s2),
                        Expanded(
                          child: TextField(
                            controller: _rows[i].value,
                            obscureText: _rows[i].secret,
                            decoration: const InputDecoration(
                              hintText: 'value',
                              isDense: true,
                            ),
                          ),
                        ),
                        Checkbox(
                          value: _rows[i].secret,
                          onChanged: (v) => setState(
                            () => _rows[i] = (
                              name: _rows[i].name,
                              value: _rows[i].value,
                              secret: v ?? false,
                            ),
                          ),
                        ),
                        const Text('Secret'),
                        IconButton(
                          tooltip: 'Remove',
                          icon: const Icon(Icons.delete_outline, size: 18),
                          onPressed: () => setState(() => _rows.removeAt(i)),
                        ),
                      ],
                    ),
                  ),
                Row(
                  children: [
                    TextButton.icon(
                      onPressed: () => setState(
                        () => _rows.add((
                          name: TextEditingController(),
                          value: TextEditingController(),
                          secret: false,
                        )),
                      ),
                      icon: const Icon(Icons.add),
                      label: const Text('Add variable'),
                    ),
                    const Spacer(),
                    FilledButton(
                      onPressed: _saving ? null : () => _saveVariables(env),
                      child: const Text('Save variables'),
                    ),
                  ],
                ),
              ],
            ]),
          ],
        );
      },
    );
  }
}

class _VcsPage extends StatelessWidget {
  const _VcsPage();

  @override
  Widget build(BuildContext context) {
    final settings = Services.of(context).ide.settings;
    return ListenableBuilder(
      listenable: settings,
      builder: (context, _) => ListView(
        padding: const EdgeInsets.all(XSpace.s6),
        children: [
          _section(context, 'Update project (Ctrl+T)', [
            RadioGroup<PullMode>(
              groupValue: settings.pullMode,
              onChanged: (v) =>
                  settings.update((s) => s.pullMode = v ?? PullMode.merge),
              child: const Column(
                children: [
                  RadioListTile<PullMode>(
                    value: PullMode.merge,
                    title: Text('Merge'),
                  ),
                  RadioListTile<PullMode>(
                    value: PullMode.rebase,
                    title: Text('Rebase'),
                  ),
                ],
              ),
            ),
          ]),
          _section(context, 'Sign-in', [
            const Text(
              'GitHub, GitLab and other remotes sign in through Git Credential Manager, which comes with Git for Windows. '
              'The IDE never reads or stores git passwords (spec 044 D5).',
            ),
          ]),
        ],
      ),
    );
  }
}

class _ToolsPage extends StatefulWidget {
  const _ToolsPage();

  @override
  State<_ToolsPage> createState() => _ToolsPageState();
}

class _ToolsPageState extends State<_ToolsPage> {
  Future<void> _editTool(int? index) async {
    final settings = Services.of(context).ide.settings;
    final existing = index == null
        ? null
        : ExternalTool.fromJson(settings.externalTools[index]);
    final name = TextEditingController(text: existing?.name ?? '');
    final program = TextEditingController(text: existing?.program ?? '');
    final arguments = TextEditingController(text: existing?.arguments ?? '');
    final dir = TextEditingController(
      text: existing?.workingDirectory ?? r'$ProjectDir$',
    );
    final result = await showDialog<ExternalTool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          existing == null ? 'New external tool' : 'Edit ${existing.name}',
        ),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: name,
                  decoration: const InputDecoration(labelText: 'Name'),
                ),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: program,
                        decoration: const InputDecoration(labelText: 'Program'),
                      ),
                    ),
                    TextButton(
                      onPressed: () async {
                        final file = await openFile();
                        if (file != null) program.text = file.path;
                      },
                      child: const Text('Choose…'),
                    ),
                  ],
                ),
                TextField(
                  controller: arguments,
                  decoration: const InputDecoration(labelText: 'Arguments'),
                ),
                TextField(
                  controller: dir,
                  decoration: const InputDecoration(
                    labelText: 'Working folder',
                  ),
                ),
                const SizedBox(height: XSpace.s3),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Macros: ${toolMacros.entries.map((e) => '${e.key} (${e.value})').join(', ')}',
                    style: XType.support,
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(
              ExternalTool(
                name: name.text.trim().isEmpty ? 'Tool' : name.text.trim(),
                program: program.text.trim(),
                arguments: arguments.text,
                workingDirectory: dir.text.trim(),
              ),
            ),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    disposeAfterClose([name, program, arguments, dir]);
    if (result == null) return;
    settings.update((s) {
      final list = List<Object?>.of(s.externalTools);
      if (index == null) {
        list.add(result.toJson());
      } else {
        list[index] = result.toJson();
      }
      s.externalTools = list;
    });
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final settings = services.ide.settings;
    final shells = detectShells(
      environment: Platform.environment,
      gitBash: services.ide.environment.gitBash,
    );
    final tools = [
      for (final t in settings.externalTools) ExternalTool.fromJson(t),
    ];
    return ListView(
      padding: const EdgeInsets.all(XSpace.s6),
      children: [
        _section(context, 'External tools', [
          const Text(
            'Your own commands, shown in the Tools menu and Search Everywhere; output goes to the Run tool window.',
          ),
          const SizedBox(height: XSpace.s2),
          for (var i = 0; i < tools.length; i++)
            ListTile(
              dense: true,
              leading: const Icon(Icons.build_outlined, size: 18),
              title: Text(tools[i].name),
              subtitle: Text('${tools[i].program} ${tools[i].arguments}'),
              trailing: Wrap(
                children: [
                  IconButton(
                    tooltip: 'Edit',
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    onPressed: () => _editTool(i),
                  ),
                  IconButton(
                    tooltip: 'Remove',
                    icon: const Icon(Icons.delete_outline, size: 18),
                    onPressed: () {
                      settings.update(
                        (s) =>
                            s.externalTools = List.of(s.externalTools)
                              ..removeAt(i),
                      );
                      setState(() {});
                    },
                  ),
                ],
              ),
            ),
          TextButton.icon(
            onPressed: () => _editTool(null),
            icon: const Icon(Icons.add),
            label: const Text('Add tool'),
          ),
        ]),
        _section(context, 'Terminal', [
          Row(
            children: [
              const Text('Shell for new terminals'),
              const SizedBox(width: XSpace.s3),
              DropdownButton<String>(
                value: shells.any((s) => s.id == settings.terminalShell)
                    ? settings.terminalShell
                    : shells.first.id,
                items: [
                  for (final s in shells)
                    DropdownMenuItem(value: s.id, child: Text(s.name)),
                ],
                onChanged: (v) {
                  settings.update((s) => s.terminalShell = v ?? 'powershell');
                  setState(() {});
                },
              ),
            ],
          ),
          SwitchListTile(
            value: settings.terminalShellIntegration,
            title: const Text('Studio prompt and shell extras'),
            subtitle: const Text(
              'Two-line prompt with git branch and last result, command '
              'state in the tab, typing colours, suggestions and short '
              'aliases. Applies to new terminals; your shell profile is '
              'not changed.',
            ),
            onChanged: (v) {
              settings.update((s) => s.terminalShellIntegration = v);
              setState(() {});
            },
          ),
          SwitchListTile(
            value: settings.terminalCrt,
            title: const Text('Retro CRT style'),
            subtitle: const Text('Phosphor colours, glow and a boot flicker'),
            onChanged: (v) {
              settings.update((s) => s.terminalCrt = v);
              setState(() {});
            },
          ),
          if (settings.terminalCrt) ...[
            Row(
              children: [
                const Text('Phosphor colour'),
                const SizedBox(width: XSpace.s3),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(value: 'green', label: Text('Green')),
                    ButtonSegment(value: 'amber', label: Text('Amber')),
                  ],
                  selected: {settings.terminalPhosphor},
                  onSelectionChanged: (v) {
                    settings.update((s) => s.terminalPhosphor = v.first);
                    setState(() {});
                  },
                ),
              ],
            ),
            SwitchListTile(
              value: settings.terminalScanlines,
              title: const Text('Scanlines'),
              onChanged: (v) {
                settings.update((s) => s.terminalScanlines = v);
                setState(() {});
              },
            ),
          ],
        ]),
      ],
    );
  }
}
