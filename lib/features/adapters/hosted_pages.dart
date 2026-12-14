import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../app/app_controller.dart';
import '../../app/services.dart';
import '../../design_system/design_system.dart';
import '../../src/licence/entitlements.dart';
import '../build/build_run_page.dart';
import '../editor/editor_model.dart';
import '../icons/icons_page.dart';
import '../licence/licence_views.dart';
import '../logs/logs_debug_page.dart';
import '../overview/overview_page.dart';
import '../project/project_page.dart';
import '../release/archives_page.dart';
import '../release/release_page.dart';
import '../settings/settings_page.dart';
import '../setup_check/setup_check_page.dart';
import '../signing/signing_page.dart';

/// Studio's pages inside the IDE (spec 044 Â§2): each opens as an editor
/// tab, with the same Pro lock and engine guard as the classic layout.
enum StudioPage {
  overview('Project dashboard', Icons.space_dashboard_outlined),
  buildRun('Build & Run', Icons.play_circle_outline),
  signing('Signing & Capabilities', Icons.verified_user_outlined),
  logs('Logs & Debug', Icons.receipt_long_outlined),
  iosSettings('iOS Settings', Icons.tune_outlined),
  appIcon('App icon and splash', Icons.apps),
  setupCheck('iOS setup check', Icons.fact_check_outlined),
  release('Release to App Store', Icons.rocket_launch_outlined),
  archives('Archives', Icons.archive_outlined),
  studioSettings('Studio settings', Icons.settings_outlined);

  const StudioPage(this.title, this.icon);
  final String title;
  final IconData icon;

  Widget get page => switch (this) {
    StudioPage.overview => const OverviewPage(),
    StudioPage.buildRun => const BuildRunPage(),
    StudioPage.signing => const SigningPage(),
    StudioPage.logs => const LogsDebugPage(),
    StudioPage.iosSettings => const ProjectPage(),
    StudioPage.appIcon => const IconsPage(),
    StudioPage.setupCheck => const SetupCheckPage(),
    StudioPage.release => const ReleasePage(),
    StudioPage.archives => const ArchivesPage(),
    StudioPage.studioSettings => const SettingsPage(),
  };

  /// The page a classic destination shows.
  static StudioPage of(Destination destination) => switch (destination) {
    Destination.overview => StudioPage.overview,
    Destination.build => StudioPage.buildRun,
    Destination.signing => StudioPage.signing,
    Destination.logs => StudioPage.logs,
    Destination.project => StudioPage.iosSettings,
    Destination.icons => StudioPage.appIcon,
    Destination.release => StudioPage.release,
    Destination.archives => StudioPage.archives,
    Destination.settings => StudioPage.studioSettings,
  };

  ViewTab get tab => ViewTab(
    key: 'page:$name',
    title: title,
    icon: icon,
    builder: (_) => HostedPage(child: page),
  );
}

/// A Studio page with the classic layout's lock scope (spec 037-C, 034).
class HostedPage extends StatelessWidget {
  const HostedPage({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final services = Services.of(context);
    final c = XTheme.of(context).colors;
    return ListenableBuilder(
      listenable: Listenable.merge([
        services.licence,
        services.readiness,
        services.requirements,
      ]),
      builder: (context, _) => XLockScope(
        reason:
            proReason(services.licence, ProFeature.buildRun) ??
            services.readiness.engineProblem ??
            services.requirements.engineUpdateReason,
        child: Material(
          color: c.canvas,
          child: _MinimumSize(child: child),
        ),
      ),
    );
  }
}

/// Studio pages were made for a full window: in a small editor area they
/// keep their size and scroll instead of overflowing. The tree stays the
/// same at every size, so a page keeps its state when the window resizes.
class _MinimumSize extends StatelessWidget {
  const _MinimumSize({required this.child});

  final Widget child;

  static const double minWidth = 760;
  static const double minHeight = 460;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) => SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      physics: const ClampingScrollPhysics(),
      child: SingleChildScrollView(
        physics: const ClampingScrollPhysics(),
        child: SizedBox(
          width: math.max(box.maxWidth, minWidth),
          height: math.max(box.maxHeight, minHeight),
          child: child,
        ),
      ),
    ),
  );
}
