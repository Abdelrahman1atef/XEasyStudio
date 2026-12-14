import 'entitlements.dart';

/// The Pro feature a CLI command belongs to, or `null` when Studio may run it
///
/// This is Studio's own check before it starts a job; the CLI is never gated
ProFeature? proFeatureOfCommand(List<String> command) {
  String at(int i) => i < command.length ? command[i] : '';
  final first = at(0);
  final second = at(1);
  switch (first) {
    case 'flutter':
      // `flutter sdk â€¦` and `sdk install` (the toolchain setup) are Free
      // (owner 2026-11-12), so they fall through to null like doctor.
      if (second == 'build' || second == 'run') return ProFeature.buildRun;
      return null;
    case 'publish':
      return ProFeature.release;
    case 'release':
      return second == 'gate' || second == 'check' ? null : ProFeature.release;
    case 'testflight' || 'appstore':
      return second == 'status' ? null : ProFeature.release;
    case 'icons' || 'splash':
      return second == 'check' ? null : ProFeature.iconsSplash;
    case 'ide':
      return ProFeature.ideIntegration;
    case 'permissions' || 'capabilities':
      return second == 'list' ? null : ProFeature.projectEditor;
    case 'plugin':
      return const {'status', 'list', 'readiness', 'upgrade'}.contains(second)
          ? null
          : ProFeature.projectEditor;
    case 'ios':
      return second == 'prepare' ? ProFeature.iosPrepare : null;
    case 'project':
      final changes = command.skip(2).any((part) => part != '--json');
      if (!changes) return null;
      return second == 'bundle-id' ? ProFeature.signing : ProFeature.release;
  }
  return null;
}
