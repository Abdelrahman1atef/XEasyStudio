// Which xcross engine the app is about to use, and whether it may.
//
// Customers can install an xcross the app did not install: the original
// open-source xcross found on GitHub, an old download, or a build made from an
// old checkout. Those lack fixes the app relies on (an App Store build from an
// engine without the icon-set records shows a blank icon in App Store Connect),
// so the app asks every engine who it is before it builds or uploads with it.

/// What `xcross engine info --json` reports.
class EngineIdentity {
  const EngineIdentity({
    required this.engine,
    required this.protocol,
    required this.version,
  });

  /// The engine this app supports.
  static const supportedEngine = 'xcross-studio';

  /// The lowest engine protocol this app accepts. Raise it (together with the
  /// engine's own protocol) when the app must refuse older engines, for
  /// example after a build fix it relies on.
  ///
  /// 1: the App Store icon is in Assets.car (icon-set records, Nov 2026), and
  /// `--build-number keep`.
  static const minimumProtocol = 1;

  final String engine;
  final int protocol;
  final String version;

  /// The identity in an `engine_info` JSON object, or null when it has none.
  static EngineIdentity? fromJson(Map<String, Object?> json) {
    final engine = json['engine'];
    final protocol = json['protocol'];
    if (engine is! String || protocol is! int) return null;
    final version = json['version'];
    return EngineIdentity(
      engine: engine,
      protocol: protocol,
      version: version is String ? version : '',
    );
  }

  /// Why this app must not use the engine, or null when it may.
  static String? problemOf(EngineIdentity? identity) {
    if (identity == null || identity.engine != supportedEngine) {
      return 'This xcross is not the engine this app needs. It may be the '
          'original xcross from GitHub, or a build made before the App Store '
          'icon fix: its App Store builds would show a blank icon. Install '
          'the engine from Setup (Requirements), or choose the right xcross '
          'file there.';
    }
    if (identity.protocol < minimumProtocol) {
      return 'This xcross engine is too old for this version of the app '
          '(engine protocol ${identity.protocol}, needs $minimumProtocol). '
          'Update the engine from Setup (Requirements).';
    }
    return null;
  }

  /// Commands the app does not start with an engine it must not use: the
  /// ones that build an app or send one to Apple.
  static bool needsSupportedEngine(List<String> command) {
    if (command.isEmpty) return false;
    final first = command.first;
    final second = command.length > 1 ? command[1] : '';
    return switch (first) {
      'publish' => true,
      'flutter' || 'compose' => second == 'build' || second == 'run',
      _ => false,
    };
  }
}
