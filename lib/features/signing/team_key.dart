import '../../src/cli/xcross_events.dart';

/// The Key ID in an Apple key file name: `AuthKey_<KeyID>.p8` (Apple names the
/// download this way). Null for any other name, so a renamed file fills nothing
/// and the user types the ID. Matches either path separator and any case of
/// the extension; a Key ID is letters and digits only.
String? keyIdFromP8Path(String? path) {
  if (path == null) return null;
  final name = path.split(RegExp(r'[\\/]')).last;
  final match = RegExp(
    r'^AuthKey_([A-Za-z0-9]+)\.p8$',
    caseSensitive: false,
  ).firstMatch(name);
  return match?.group(1)?.toUpperCase();
}
/// Apple ID sign-in and no individual keys. Returns why signing can't run, or
/// null when a usable team key is saved. Also null while the saved sign-in is
/// still unknown, so nothing is blocked before it has been read.
String? teamKeyMissingReason(AuthStatusReport? saved) {
  if (saved == null) return null;
  final key = saved.apiKey;
  if (key == null || key.problem != null || !key.privateKeyFound) {
    return 'Sign in with an App Store Connect team key first (Signing).';
  }
  if (key.isIndividual) {
    return 'The saved key is an individual key. Signing needs a team key '
        '(Signing).';
  }
  return null;
}
