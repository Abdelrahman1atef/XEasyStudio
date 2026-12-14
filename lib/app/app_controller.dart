import 'package:flutter/foundation.dart';

import '../src/state/job.dart';
import '../src/state/project_health.dart';

/// The destinations of the sidebar (design system §4).
enum Destination {
  overview,

  /// Build & Run, with the iPhones, installing an .ipa and the installed
  /// apps (the Devices page was merged in).
  build,
  signing,
  logs,

  /// Features 027 and 028: permissions, capabilities and plugins of the
  /// project, in one place.
  project,

  /// Feature 023: the app icon set, checked and previewed.
  icons,

  /// Feature 022: the App Store release in order.
  release,

  /// Feature 022: the archives xcross built.
  archives,
  settings,
}

/// Navigation and console-dock state of the shell (feature 013).
class AppController extends ChangeNotifier {
  Destination destination = Destination.overview;

  /// The tab the Project page shows.
  ProjectTab projectTab = ProjectTab.permissions;

  /// The job the console dock shows; `null` follows the newest job.
  Job? consoleJob;

  /// Overview's "Build & Run" asks the Build & Run page to start the run as
  /// soon as it is open and everything is ready (spec 037-C). The page clears
  /// it; if something is missing it just shows why, as before.
  bool buildRunRequested = false;

  /// Set by the shell: opens the requirements window.
  VoidCallback? openWizard;

  /// Set by the shell: opens the console dock.
  VoidCallback? openConsole;

  void go(Destination to) {
    if (destination == to) return;
    destination = to;
    notifyListeners();
  }

  /// Opens the Project page on [tab].
  void goProject(ProjectTab tab) {
    if (destination == Destination.project && projectTab == tab) return;
    destination = Destination.project;
    projectTab = tab;
    notifyListeners();
  }

  /// Shows [job] in the console dock and opens it.
  void showJob(Job job) {
    consoleJob = job;
    openConsole?.call();
    notifyListeners();
  }
}
