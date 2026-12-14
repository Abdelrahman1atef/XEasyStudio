import 'dart:convert';

import 'package:flutter/foundation.dart';

/// The Tests tool window's model, fed by `flutter test --machine`
/// (spec 044 §3.6). Each JSON event line updates the tree.
enum TestState { running, passed, failed, skipped, error }

class TestNode {
  TestNode({
    required this.id,
    required this.name,
    this.parent,
    this.suitePath,
    this.line,
    this.isGroup = false,
  });

  final int id;
  final String name;
  final TestNode? parent;
  final String? suitePath;

  /// 1-based line of the test in its file.
  final int? line;
  final bool isGroup;

  final List<TestNode> children = [];
  TestState state = TestState.running;
  int? durationMs;
  final StringBuffer output = StringBuffer();

  /// The name without the parent groups' prefixes.
  String get shortName {
    final p = parent;
    if (p != null && !p.isGroup) return name;
    final prefix = p?.name ?? '';
    return prefix.isNotEmpty && name.startsWith('$prefix ')
        ? name.substring(prefix.length + 1)
        : name;
  }

  /// Groups take the worst state of their children.
  TestState get effectiveState {
    if (!isGroup || children.isEmpty) return state;
    final states = children.map((c) => c.effectiveState).toSet();
    if (states.contains(TestState.failed) || states.contains(TestState.error)) {
      return TestState.failed;
    }
    if (states.contains(TestState.running)) return TestState.running;
    if (states.every((s) => s == TestState.skipped)) return TestState.skipped;
    return TestState.passed;
  }
}

class TestSession extends ChangeNotifier {
  /// Suites (files) at the top.
  final List<TestNode> suites = [];
  final Map<int, TestNode> _tests = {};
  final Map<int, TestNode> _groups = {};
  final Map<int, TestNode> _suites = {};
  bool finished = false;
  bool? success;
  int passed = 0;
  int failed = 0;
  int skipped = 0;

  /// Feeds one stdout line; non-JSON lines are ignored.
  void addLine(String line) {
    final text = line.trim();
    if (!text.startsWith('{')) return;
    Object? event;
    try {
      event = jsonDecode(text);
    } on FormatException {
      return;
    }
    if (event is! Map) return;
    switch (event['type']) {
      case 'suite':
        final suite = event['suite'];
        if (suite is! Map || suite['id'] is! int) return;
        final node = TestNode(
          id: suite['id'] as int,
          name: '${suite['path'] ?? 'tests'}',
          suitePath: suite['path'] as String?,
          isGroup: true,
        );
        _suites[node.id] = node;
        suites.add(node);
      case 'group':
        final group = event['group'];
        if (group is! Map || group['id'] is! int) return;
        final name = '${group['name'] ?? ''}';
        final parent = group['parentID'] is int
            ? _groups[group['parentID']]
            : _suites[group['suiteID']];
        if (name.isEmpty) {
          // The root group of a suite: fold into the suite.
          final suite = _suites[group['suiteID']];
          if (suite != null) _groups[group['id'] as int] = suite;
          return;
        }
        final node = TestNode(
          id: group['id'] as int,
          name: name,
          parent: parent,
          suitePath: parent?.suitePath,
          line: group['line'] as int?,
          isGroup: true,
        );
        _groups[node.id] = node;
        parent?.children.add(node);
      case 'testStart':
        final test = event['test'];
        if (test is! Map || test['id'] is! int) return;
        final groups = test['groupIDs'] is List
            ? test['groupIDs'] as List
            : const [];
        final parent = groups.isNotEmpty
            ? _groups[groups.last]
            : _suites[test['suiteID']];
        final name = '${test['name'] ?? ''}';
        // Hidden "loading" pseudo-tests have no group.
        if (groups.isEmpty && name.startsWith('loading ')) return;
        final node = TestNode(
          id: test['id'] as int,
          name: name,
          parent: parent,
          suitePath: parent?.suitePath,
          line: (test['root_line'] ?? test['line']) as int?,
        );
        _tests[node.id] = node;
        parent?.children.add(node);
      case 'print':
        final node = _tests[event['testID']];
        node?.output.writeln('${event['message'] ?? ''}');
      case 'error':
        final node = _tests[event['testID']];
        if (node == null) return;
        node.state = TestState.error;
        node.output
          ..writeln('${event['error'] ?? ''}')
          ..writeln('${event['stackTrace'] ?? ''}');
      case 'testDone':
        final node = _tests[event['testID']];
        if (node == null || event['hidden'] == true) {
          if (node != null) node.parent?.children.remove(node);
          return;
        }
        final result = event['result'];
        if (event['skipped'] == true) {
          node.state = TestState.skipped;
          skipped++;
        } else if (result == 'success') {
          node.state = TestState.passed;
          passed++;
        } else {
          node.state = result == 'error' ? TestState.error : TestState.failed;
          failed++;
        }
      case 'done':
        finished = true;
        success = event['success'] == true;
    }
    notifyListeners();
  }

  /// Tests that did not pass, for "Rerun failed".
  List<TestNode> get failedTests => [
    for (final t in _tests.values)
      if (t.state == TestState.failed || t.state == TestState.error) t,
  ];

  void markStopped() {
    finished = true;
    for (final t in _tests.values) {
      if (t.state == TestState.running) t.state = TestState.skipped;
    }
    notifyListeners();
  }
}

/// `test(`, `testWidgets(`, `group(` and `main(` lines in a test file, for
/// the gutter run arrows: (0-based line, test name or `null` for main).
List<(int, String?)> findTestDeclarations(String text) {
  final result = <(int, String?)>[];
  final lines = text.split('\n');
  final decl = RegExp(
    r'''^\s*(?:test|testWidgets|group)\s*\(\s*(['"])(.*?)\1''',
  );
  final main = RegExp(r'^\s*(?:Future<void>|void)?\s*main\s*\(');
  for (var i = 0; i < lines.length; i++) {
    final m = decl.firstMatch(lines[i]);
    if (m != null) {
      result.add((i, m[2]));
    } else if (main.hasMatch(lines[i])) {
      result.add((i, null));
    }
  }
  return result;
}
