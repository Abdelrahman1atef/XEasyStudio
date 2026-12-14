// them when an installer stops with a bare exit code.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:xeasy_studio/src/setup/installer_logs.dart';

List<int> _utf16le(String text, {bool bom = true}) => [
  if (bom) ...[0xFF, 0xFE],
  for (final unit in text.codeUnits) ...[unit & 0xFF, unit >> 8],
];

void main() {
  test('AC-045-LOG each installer kind gets its own log argument', () {
    expect(InstallerLog.ofMethod('msi')!.arguments('a.log'), ['/l*v', 'a.log']);
    expect(InstallerLog.ofMethod('exe')!.arguments('a.log'), ['/log', 'a.log']);
    expect(InstallerLog.ofMethod('inno')!.arguments('a.log'), ['/LOG=a.log']);
    expect(
      InstallerLog.ofMethod('vsBootstrapper')!.arguments('a.log'),
      isEmpty,
    );
    expect(InstallerLog.ofMethod('pip'), isNull);
  });

  test(
    'AC-045-LOG logs decode from UTF-16 (with or without a BOM) and UTF-8',
    () {
      expect(decodeLog(_utf16le('Error 1310.')), 'Error 1310.');
      expect(decodeLog(_utf16le('Error 1310.', bom: false)), 'Error 1310.');
      expect(decodeLog([0xEF, 0xBB, 0xBF, ...utf8.encode('Ã© ok')]), 'Ã© ok');
      expect(decodeLog(utf8.encode('plain')), 'plain');
    },
  );

  test('AC-045-LOG Windows Installer: the first errors, without the line '
      'prefix; the headline is its own message', () {
    const log = '''
MSI (s) (A4:B8) [10:00:00:001]: Note: 1: 2205 2:  3: Error
MSI (s) (A4:B8) [10:00:00:002]: DEBUG: Error 2826: Control Line overlaps
MSI (s) (A4:B8) [10:00:01:003]: Product: LLVM -- Error 1925. You do not have sufficient privileges.
Error 1925. You do not have sufficient privileges.
Action ended 10:00:02: InstallFinalize. Return value 3.
Action ended 10:00:02: INSTALL. Return value 3.
''';
    final errors = logErrors(InstallerLog.msi, log);
    expect(errors, [
      'Product: LLVM -- Error 1925. You do not have sufficient privileges.',
      'Error 1925. You do not have sufficient privileges.',
      'Action ended 10:00:02: InstallFinalize. Return value 3.',
      'Action ended 10:00:02: INSTALL. Return value 3.',
    ]);
    expect(
      logHeadline(InstallerLog.msi, errors),
      'Error 1925. You do not have sufficient privileges.',
    );
    expect(logHeadline(InstallerLog.msi, const []), isNull);
  });

  test('AC-045-LOG Burn: error codes; long lines are cut', () {
    final long = 'x' * 400;
    final errors = logErrors(
      InstallerLog.burn,
      '[0A2C:1F30] i001: Burn started\n'
      '[0A2C:1F30] e000: Error 0x80070643: Failed to install MSI package.\n'
      '[0A2C:1F30] e000: Error 0x80070643: $long\n',
    );
    expect(errors.first, contains('Error 0x80070643: Failed to install MSI'));
    expect(errors.last.length, lessThanOrEqualTo(301));
    expect(logHeadline(InstallerLog.burn, errors), errors.first);
  });

  test('AC-045-LOG Visual Studio: the _errors log first, newest others next, '
      'only files from this run', () async {
    final temp = Directory.systemTemp.createTempSync('studio-dd-');
    addTearDown(() => temp.deleteSync(recursive: true));
    final old = File(p.join(temp.path, 'dd_setup_old.log'))
      ..writeAsStringSync('Error: from an older run\n');
    old.setLastModifiedSync(DateTime.now().subtract(const Duration(days: 1)));
    File(p.join(temp.path, 'dd_bootstrapper_1.log')).writeAsStringSync(
      'Info: begin\nError: one\nWarning: x\nError: the last one\n',
    );
    File(p.join(temp.path, 'dd_setup_1_errors.log'))
        .writeAsStringSync('\nPackage A failed to install\n');
    File(p.join(temp.path, 'other.log')).writeAsStringSync('Error: not VS\n');
    final since = DateTime.now().subtract(const Duration(minutes: 1));
    final errors = await visualStudioLogErrors(temp.path, since);
    expect(errors.first, 'dd_setup_1_errors.log: Package A failed to install');
    expect(errors, contains('dd_bootstrapper_1.log: Error: the last one'));
    expect(errors.join('\n'), isNot(contains('older run')));
    expect(errors.join('\n'), isNot(contains('not VS')));
    expect(
      logHeadline(InstallerLog.visualStudio, errors),
      'dd_setup_1_errors.log: Package A failed to install',
    );
    expect(
      logHeadline(InstallerLog.visualStudio, [
        'dd_bootstrapper_1.log: Error: one',
        'dd_bootstrapper_1.log: Error: the last one',
      ]),
      'dd_bootstrapper_1.log: Error: the last one',
    );
    expect(
      await visualStudioLogErrors(p.join(temp.path, 'none'), since),
      isEmpty,
    );
  });
}
