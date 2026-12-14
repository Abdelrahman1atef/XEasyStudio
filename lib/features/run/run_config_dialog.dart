import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../../design_system/design_system.dart';
import '../../src/run/run_configuration.dart';
import '../workbench/project_session.dart';

/// Edit run configurations (spec 044 §3.5).
Future<void> showRunConfigurations(
  BuildContext context,
  ProjectSession session,
) => showDialog<void>(
  context: context,
  builder: (_) => _RunConfigDialog(session: session),
);

class _RunConfigDialog extends StatefulWidget {
  const _RunConfigDialog({required this.session});
  final ProjectSession session;

  @override
  State<_RunConfigDialog> createState() => _RunConfigDialogState();
}

class _RunConfigDialogState extends State<_RunConfigDialog> {
  late List<RunConfiguration> _configs;
  int _index = 0;
  final _name = TextEditingController();
  final _target = TextEditingController();
  final _flavor = TextEditingController();
  final _defines = TextEditingController();
  final _files = TextEditingController();
  final _extra = TextEditingController();
  RunMode _mode = RunMode.debug;
  bool _shared = false;
  String? _error;

  RunConfigStore get store => widget.session.runConfigs;

  @override
  void initState() {
    super.initState();
    _configs = List.of(store.configurations);
    if (_configs.isEmpty) {
      _configs.add(const RunConfiguration(name: 'main.dart', shared: false));
    }
    _index = _configs
        .indexWhere((c) => c.name == store.selected?.name)
        .clamp(0, _configs.length - 1);
    _load();
  }

  @override
  void dispose() {
    for (final c in [_name, _target, _flavor, _defines, _files, _extra]) {
      c.dispose();
    }
    super.dispose();
  }

  void _load() {
    final c = _configs[_index];
    _name.text = c.name;
    _target.text = c.target;
    _flavor.text = c.flavor ?? '';
    _defines.text = [
      for (final e in c.dartDefines.entries) '${e.key}=${e.value}',
    ].join('\n');
    _files.text = c.dartDefineFiles.join(', ');
    _extra.text = c.extraArgs.join(' ');
    _mode = c.mode;
    _shared = c.shared;
    _error = null;
  }

  /// Stores the form into the list; false when something is wrong.
  bool _keep() {
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Give the configuration a name.');
      return false;
    }
    if (_configs.where((c) => c.name == name).length >
        (_configs[_index].name == name ? 1 : 0)) {
      setState(() => _error = 'Another configuration has this name.');
      return false;
    }
    final defines = <String, String>{};
    for (final line in _defines.text.split('\n')) {
      final t = line.trim();
      if (t.isEmpty) continue;
      final eq = t.indexOf('=');
      if (eq <= 0) {
        setState(() => _error = 'Each define is KEY=VALUE: "$t"');
        return false;
      }
      defines[t.substring(0, eq).trim()] = t.substring(eq + 1);
    }
    final target = _target.text.trim().isEmpty
        ? 'lib/main.dart'
        : _target.text.trim().replaceAll('\\', '/');
    if (!File(p.join(widget.session.root, target)).existsSync()) {
      setState(() => _error = 'The entry file $target does not exist.');
      return false;
    }
    _configs[_index] = RunConfiguration(
      name: name,
      target: target,
      flavor: _flavor.text.trim().isEmpty ? null : _flavor.text.trim(),
      mode: _mode,
      dartDefines: defines,
      dartDefineFiles: [
        for (final f in _files.text.split(','))
          if (f.trim().isNotEmpty) f.trim(),
      ],
      extraArgs: splitArguments(_extra.text),
      shared: _shared,
    );
    setState(() => _error = null);
    return true;
  }

  void _save() {
    if (!_keep()) return;
    final names = {for (final c in _configs) c.name};
    for (final old in List.of(store.configurations)) {
      if (!names.contains(old.name)) store.remove(old.name);
    }
    for (final c in _configs) {
      store.put(c);
    }
    store.select(_configs[_index].name);
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final c = XTheme.of(context).colors;
    final preview = _configs[_index].flutterArgs(includeMode: true).join(' ');
    InputDecoration field(String label, [String? hint]) => InputDecoration(
      labelText: label,
      hintText: hint,
      isDense: true,
      border: const OutlineInputBorder(),
    );
    return AlertDialog(
      title: const Text('Run configurations'),
      content: SizedBox(
        width: 820,
        height: 500,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: 220,
              child: Column(
                children: [
                  Expanded(
                    child: ListView(
                      children: [
                        for (var i = 0; i < _configs.length; i++)
                          ListTile(
                            dense: true,
                            selected: i == _index,
                            leading: Icon(
                              _configs[i].shared
                                  ? Icons.people_outline
                                  : Icons.person_outline,
                              size: 18,
                            ),
                            title: Text(
                              _configs[i].name,
                              overflow: TextOverflow.ellipsis,
                            ),
                            onTap: () {
                              if (!_keep()) return;
                              setState(() {
                                _index = i;
                                _load();
                              });
                            },
                          ),
                      ],
                    ),
                  ),
                  Row(
                    children: [
                      IconButton(
                        tooltip: 'Add',
                        icon: const Icon(Icons.add),
                        onPressed: () {
                          if (!_keep()) return;
                          var n = 1;
                          while (_configs.any(
                            (c) => c.name == 'Configuration $n',
                          )) {
                            n++;
                          }
                          setState(() {
                            _configs.add(
                              RunConfiguration(
                                name: 'Configuration $n',
                                shared: false,
                              ),
                            );
                            _index = _configs.length - 1;
                            _load();
                          });
                        },
                      ),
                      IconButton(
                        tooltip: 'Duplicate',
                        icon: const Icon(Icons.copy),
                        onPressed: () {
                          if (!_keep()) return;
                          setState(() {
                            _configs.add(
                              _configs[_index].copyWith(
                                name: '${_configs[_index].name} copy',
                              ),
                            );
                            _index = _configs.length - 1;
                            _load();
                          });
                        },
                      ),
                      IconButton(
                        tooltip: 'Remove',
                        icon: const Icon(Icons.remove),
                        onPressed: _configs.length < 2
                            ? null
                            : () => setState(() {
                                _configs.removeAt(_index);
                                _index = 0;
                                _load();
                              }),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const VerticalDivider(width: 24),
            Expanded(
              child: ListView(
                children: [
                  TextField(controller: _name, decoration: field('Name')),
                  const SizedBox(height: XSpace.s3),
                  TextField(
                    controller: _target,
                    decoration: field('Entry file', 'lib/main.dart'),
                  ),
                  const SizedBox(height: XSpace.s3),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _flavor,
                          decoration: field('Flavor (optional)', 'prod'),
                        ),
                      ),
                      const SizedBox(width: XSpace.s3),
                      SegmentedButton<RunMode>(
                        segments: const [
                          ButtonSegment(
                            value: RunMode.debug,
                            label: Text('Debug'),
                          ),
                          ButtonSegment(
                            value: RunMode.profile,
                            label: Text('Profile'),
                          ),
                          ButtonSegment(
                            value: RunMode.release,
                            label: Text('Release'),
                          ),
                        ],
                        selected: {_mode},
                        onSelectionChanged: (s) =>
                            setState(() => _mode = s.first),
                      ),
                    ],
                  ),
                  const SizedBox(height: XSpace.s3),
                  TextField(
                    controller: _defines,
                    minLines: 3,
                    maxLines: 6,
                    style: XType.mono,
                    decoration: field(
                      '--dart-define (one KEY=VALUE per line)',
                      'API_URL=https://example.com',
                    ),
                  ),
                  const SizedBox(height: XSpace.s3),
                  TextField(
                    controller: _files,
                    decoration: field(
                      '--dart-define-from-file (comma separated)',
                      '.env.prod, config/prod.json',
                    ),
                  ),
                  const SizedBox(height: XSpace.s3),
                  TextField(
                    controller: _extra,
                    decoration: field('Extra arguments', '--verbose'),
                  ),
                  CheckboxListTile(
                    value: _shared,
                    onChanged: (v) => setState(() => _shared = v ?? false),
                    controlAffinity: ListTileControlAffinity.leading,
                    title: const Text(
                      'Share with the project (.studio/run.json, can be committed)',
                    ),
                    subtitle: const Text(
                      'Keep secrets out of shared configurations: use Environment variables marked secret.',
                    ),
                  ),
                  const SizedBox(height: XSpace.s2),
                  Text(
                    'Adds to flutter run: $preview',
                    style: XType.mono.copyWith(color: c.textMuted),
                  ),
                  if (_error != null) ...[
                    const SizedBox(height: XSpace.s2),
                    Text(
                      _error!,
                      style: XType.support.copyWith(color: c.error),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}
