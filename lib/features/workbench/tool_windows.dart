import 'package:flutter/material.dart';

import '../../src/lsp/lsp_types.dart';
import '../../src/workbench/layout_state.dart';
import '../adapters/hosted_pages.dart';
import '../devices/device_screen_panel.dart';
import '../lsp/problems_view.dart';
import '../lsp/structure_view.dart';
import '../run/devices_view.dart';
import '../run/run_view.dart';
import '../run/tests_view.dart';
import '../terminal/terminal_view.dart';
import '../vcs/commit_view.dart';
import '../vcs/git_log_view.dart';
import '../workspace/find_view.dart';
import '../workspace/project_tree.dart';
import 'project_session.dart';

/// The Device screen tool window's id (feature 048).
const deviceScreenToolWindow = 'deviceScreen';

/// A tool window the stripes show (spec 044 §1). Contributions register
/// here; the shell only reads this list (spec 044 §4.2).
class ToolWindowSpec {
  const ToolWindowSpec({
    required this.id,
    required this.title,
    required this.icon,
    required this.side,
    this.builder,
    this.page,
    this.badge,
  });

  final String id;
  final String title;
  final IconData icon;

  /// The default side; the user may move it.
  final ToolWindowSide side;

  /// The panel content; `null` for a stripe button that opens [page].
  final Widget Function(BuildContext context, ProjectSession session)? builder;

  /// A Studio page opened as an editor tab instead of a panel.
  final StudioPage? page;

  /// A count shown on the stripe (problems, changes).
  final int Function(ProjectSession session)? badge;
}

final List<ToolWindowSpec> builtInToolWindows = [
  ToolWindowSpec(
    id: 'project',
    title: 'Project',
    icon: Icons.folder_outlined,
    side: ToolWindowSide.left,
    builder: (context, s) => ProjectTreeView(session: s),
  ),
  ToolWindowSpec(
    id: 'commit',
    title: 'Commit',
    icon: Icons.commit,
    side: ToolWindowSide.left,
    builder: (context, s) => CommitView(session: s),
    badge: (s) => s.git.status.changes.length,
  ),
  ToolWindowSpec(
    id: 'find',
    title: 'Find',
    icon: Icons.manage_search,
    side: ToolWindowSide.left,
    builder: (context, s) => FindView(session: s),
  ),
  ToolWindowSpec(
    id: 'structure',
    title: 'Structure',
    icon: Icons.account_tree_outlined,
    side: ToolWindowSide.left,
    builder: (context, s) => StructureView(session: s),
  ),
  ToolWindowSpec(
    id: 'devices',
    title: 'Devices',
    icon: Icons.phone_iphone,
    side: ToolWindowSide.right,
    builder: (context, s) => DevicesView(session: s),
  ),
  // Feature 048: the live iPhone screen.
  ToolWindowSpec(
    id: deviceScreenToolWindow,
    title: 'Device screen',
    icon: Icons.smartphone,
    side: ToolWindowSide.right,
    builder: (context, s) => const DeviceScreenPanel(),
  ),
  const ToolWindowSpec(
    id: 'signing',
    title: 'Signing & Capabilities',
    icon: Icons.verified_user_outlined,
    side: ToolWindowSide.right,
    page: StudioPage.signing,
  ),
  const ToolWindowSpec(
    id: 'setupCheck',
    title: 'iOS setup check',
    icon: Icons.fact_check_outlined,
    side: ToolWindowSide.right,
    page: StudioPage.setupCheck,
  ),
  const ToolWindowSpec(
    id: 'appIcon',
    title: 'App icon and splash',
    icon: Icons.apps,
    side: ToolWindowSide.right,
    page: StudioPage.appIcon,
  ),
  const ToolWindowSpec(
    id: 'archives',
    title: 'Archives',
    icon: Icons.archive_outlined,
    side: ToolWindowSide.right,
    page: StudioPage.archives,
  ),
  ToolWindowSpec(
    id: 'run',
    title: 'Run',
    icon: Icons.play_arrow_outlined,
    side: ToolWindowSide.bottom,
    builder: (context, s) => RunView(session: s),
  ),
  ToolWindowSpec(
    id: 'terminal',
    title: 'Terminal',
    icon: Icons.terminal,
    side: ToolWindowSide.bottom,
    builder: (context, s) => TerminalPanel(session: s),
  ),
  ToolWindowSpec(
    id: 'problems',
    title: 'Problems',
    icon: Icons.error_outline,
    side: ToolWindowSide.bottom,
    builder: (context, s) => ProblemsView(session: s),
    badge: (s) => s.language.count(DiagnosticSeverity.error),
  ),
  ToolWindowSpec(
    id: 'git',
    title: 'Git',
    icon: Icons.account_tree,
    side: ToolWindowSide.bottom,
    builder: (context, s) => GitLogView(session: s),
  ),
  const ToolWindowSpec(
    id: 'deviceLogs',
    title: 'Device Logs',
    icon: Icons.receipt_long_outlined,
    side: ToolWindowSide.bottom,
    page: StudioPage.logs,
  ),
  ToolWindowSpec(
    id: 'tests',
    title: 'Tests',
    icon: Icons.science_outlined,
    side: ToolWindowSide.bottom,
    builder: (context, s) => TestsView(session: s),
  ),
];

ToolWindowSpec? toolWindowById(String id) =>
    builtInToolWindows.where((t) => t.id == id).firstOrNull;
