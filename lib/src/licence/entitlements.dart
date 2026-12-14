import 'licence_models.dart';

/// Studio features that a tier can lock (spec 034 entitlement table).
///
/// device-service setup, doctor results, Settings, the console and the
/// toolchain setup (Xcode SDK import, Flutter SDK for iPhone builds; owner
/// 2026-11-12: setup is Free) are Free in every state and so are not listed:
/// nothing may gate them.
enum ProFeature {
  /// Build & Run to a device (008, 012, 016).
  buildRun,

  /// Signing, sign-in, the App ID card (011, 015, 026).
  signing,

  /// App Store build, upload, TestFlight, submission, Archives actions.
  release,

  /// Icons, splash, screen previews, launch storyboard.
  iconsSplash,

  /// Permissions and capabilities editor, plugin attention (025, 027, 028).
  projectEditor,

  /// The IDE workspace (029).
  ideWorkspace,

  /// `xcross ios prepare` from Studio (032).
  iosPrepare,

  /// "Set up VS Code / JetBrains" on Settings (plan decision 14).
  ideIntegration,
}

/// The entitlement table: what each tier unlocks.
abstract final class Entitlements {
  static bool allows(Tier tier, ProFeature feature) => tier != Tier.free;

  /// How many App Store Connect accounts Studio can switch between; `null` is
  static int? accountLimit(Tier tier) => switch (tier) {
    Tier.free => 1,
    Tier.pro => 2,
    Tier.trial || Tier.team => null,
  };
}
