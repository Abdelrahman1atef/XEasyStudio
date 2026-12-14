import 'dart:async';
import 'dart:io';

import '../state/device_screen.dart';

/// The command-line switch that starts Studio as the screen-only window.
const deviceScreenSwitch = '--device-screen';

/// Feature 048 pop-out: starts this Studio executable again in screen-only
/// mode (`--device-screen --udid <udid>`), one small window that streams the
/// iPhone, and closes it politely (Windows' normal close request, so its
/// stream stops and the iPhone's USB configuration is put back).
class ProcessScreenWindowHost implements ScreenWindowHost {
  ProcessScreenWindowHost({String? executable})
    : _executable = executable ?? Platform.resolvedExecutable;

  final String _executable;
  Process? _process;

  @override
  Future<void> open(String udid) async {
    final process = await Process.start(_executable, [
      deviceScreenSwitch,
      '--udid',
      udid,
    ]);
    _process = process;
    unawaited(process.stdout.drain<void>());
    unawaited(process.stderr.drain<void>());
    await process.exitCode;
    _process = null;
  }

  @override
  Future<void> close() async {
    final process = _process;
    if (process == null) return;
    if (Platform.isWindows) {
      // Without /F, taskkill asks the window to close (WM_CLOSE).
      await Process.run('taskkill', ['/PID', '${process.pid}']);
    } else {
      process.kill(ProcessSignal.sigterm);
    }
    await process.exitCode.timeout(
      const Duration(seconds: 10),
      onTimeout: () {
        process.kill();
        return -1;
      },
    );
  }
}
