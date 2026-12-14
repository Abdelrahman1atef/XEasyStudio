import 'dart:async';
import 'dart:io';

import 'package:flutter/widgets.dart';

import '../../app/services.dart';
import '../../src/workbench/ide_services.dart';
import 'project_session.dart';

/// The IDE window's state: the open project (one at a time, like Android
/// Studio's window) and how it was opened.
class Workbench extends ChangeNotifier {
  Workbench(this.studio);

  final StudioServices studio;
  IdeServices get ide => studio.ide;

  ProjectSession? session;
  bool opening = false;
  String? openError;

  /// Opens [root] (closing the current project first). [trusted] picks
  /// normal or safe mode.
  Future<bool> openProject(String root, {required bool trusted}) async {
    if (!Directory(root).existsSync()) {
      openError = 'This folder does not exist: $root';
      ide.settings.forgetProject(root);
      notifyListeners();
      return false;
    }
    opening = true;
    openError = null;
    notifyListeners();
    await closeProject(notify: false);
    final next = ProjectSession(root: root, ide: ide, trusted: trusted);
    session = next;
    ide.settings.rememberProject(next.root);
    if (trusted) ide.settings.trust(next.root);
    // Studio's pages (Build & Run, Signing…) work on the same project.
    if (studio.settings.projectPath != next.root) {
      studio.settings.update((s) => s.projectPath = next.root);
      studio.projectHealth.ensureLoaded();
    }
    try {
      await next.start();
    } on Object catch (e) {
      openError = 'The project did not open completely: $e';
    }
    opening = false;
    notifyListeners();
    return true;
  }

  Future<void> closeProject({bool notify = true}) async {
    final current = session;
    if (current == null) return;
    session = null;
    if (notify) notifyListeners();
    await current.dispose();
  }
}

/// Hands the [Workbench] down the IDE's widget tree.
class WorkbenchScope extends InheritedNotifier<Workbench> {
  const WorkbenchScope({
    super.key,
    required Workbench workbench,
    required super.child,
  }) : super(notifier: workbench);

  static Workbench of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<WorkbenchScope>()!.notifier!;

  /// Without depending on changes.
  static Workbench read(BuildContext context) =>
      context.getInheritedWidgetOfExactType<WorkbenchScope>()!.notifier!;
}
