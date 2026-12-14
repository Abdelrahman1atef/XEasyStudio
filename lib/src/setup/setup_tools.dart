// one's row shows.

/// A tool on the setup page, in install order.
enum SetupToolId {
  /// The xcross engine (installed from its public release).
  engine('xcross'),

  /// Visual Studio Build Tools (Windows; needs administrator rights).
  vs('vs'),

  /// LLVM: iOS clang and ld64.lld (Windows; needs administrator rights).
  llvm('llvm'),

  /// The Swift toolchain (Windows).
  swift('swift'),

  /// Python (Windows), for pymobiledevice3.
  python('python'),

  /// pymobiledevice3, with pip (Windows).
  pymobiledevice3('pymobiledevice3'),

  /// Linux only: the host tools as one set (`xcross setup --yes`).
  hostSet('hostSet'),

  /// Git for Windows: the engine downloads Flutter with it, and Flutter
  /// needs it to run (Windows; needs administrator rights).
  git('git'),

  /// The pinned Flutter SDK, with `xcross flutter sdk install`.
  flutter('flutter');

  const SetupToolId(this.lockId);

  /// The tool's key in `assets/toolchain.lock.json`.
  final String lockId;

  /// The tools a Windows PC lists.
  static const windows = [
    engine,
    vs,
    llvm,
    swift,
    python,
    pymobiledevice3,
    git,
    flutter,
  ];

  /// The tools a Linux PC lists.
  static const linux = [engine, hostSet, flutter];
}

/// Where a tool's row is.
enum ToolPhase {
  /// Not looked at yet.
  unknown,

  /// Being looked for.
  checking,

  /// Not installed.
  missing,

  /// Installed at the version Studio uses (or any version, for tools with no
  /// pin).
  installed,

  /// Installed, but not the version Studio uses ([ToolStatus.detail] says
  /// which). It works; "Install" puts the tested version in.
  different,

  /// Selected and waiting for its turn.
  waiting,

  /// Downloading ([ToolStatus.received] of [ToolStatus.total]).
  downloading,

  /// Checking the download's SHA-256 or publisher signature.
  verifying,

  /// Running its installer.
  installing,

  /// Did not work ([ToolStatus.detail] says why).
  failed,

  /// Stopped by the user before it was installed.
  cancelled,
}

/// One row's state.
class ToolStatus {
  const ToolStatus(
    this.phase, {
    this.version,
    this.detail,
    this.received,
    this.total,
    this.bytesPerSecond,
  });

  static const unknown = ToolStatus(ToolPhase.unknown);

  final ToolPhase phase;

  /// The version found on this PC.
  final String? version;

  /// A line for the user: what is wrong, what happens now.
  final String? detail;

  final int? received;
  final int? total;
  final double? bytesPerSecond;

  /// The download's share, 0 to 1, when the size is known.
  double? get fraction => received != null && total != null && total! > 0
      ? (received! / total!).clamp(0, 1).toDouble()
      : null;

  /// The tool is on this PC (at the tested version or not).
  bool get present =>
      phase == ToolPhase.installed || phase == ToolPhase.different;

  /// Downloading, checking or installing.
  bool get busy => switch (phase) {
    ToolPhase.waiting ||
    ToolPhase.downloading ||
    ToolPhase.verifying ||
    ToolPhase.installing => true,
    _ => false,
  };

  ToolStatus copyWith({
    ToolPhase? phase,
    String? version,
    String? detail,
    int? received,
    int? total,
    double? bytesPerSecond,
  }) => ToolStatus(
    phase ?? this.phase,
    version: version ?? this.version,
    detail: detail ?? this.detail,
    received: received ?? this.received,
    total: total ?? this.total,
    bytesPerSecond: bytesPerSecond ?? this.bytesPerSecond,
  );
}

/// What a probe found for one tool.
class ToolFinding {
  const ToolFinding.missing([this.detail])
    : found = false,
      version = null,
      path = null;

  const ToolFinding.found({this.version, this.path, this.detail})
    : found = true;

  final bool found;
  final String? version;

  /// The tool's executable, when it has one (Python for pip).
  final String? path;

  /// Extra words for the row (why it does not count).
  final String? detail;
}

/// `1.4 GB`, `640 MB`, `30 KB`.
String formatBytes(int bytes) {
  const units = ['B', 'KB', 'MB', 'GB'];
  var value = bytes.toDouble();
  var unit = 0;
  while (value >= 1000 && unit < units.length - 1) {
    value /= 1000;
    unit++;
  }
  final digits = unit >= 3 && value < 10 ? 1 : 0;
  return '${value.toStringAsFixed(digits)} ${units[unit]}';
}

/// `2 min left`, `40 s left`, or null when unknown.
String? formatTimeLeft(int? received, int? total, double? bytesPerSecond) {
  if (received == null || total == null || bytesPerSecond == null) return null;
  if (bytesPerSecond <= 0 || total <= received) return null;
  final seconds = ((total - received) / bytesPerSecond).round();
  if (seconds < 60) return '$seconds s left';
  final minutes = (seconds / 60).round();
  if (minutes < 60) return '$minutes min left';
  final hours = minutes ~/ 60;
  return '$hours h ${minutes % 60} min left';
}
