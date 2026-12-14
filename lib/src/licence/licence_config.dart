///
/// Release builds pass these with `--dart-define`. None of them is a secret:
/// the licence service only takes the key and this install's machine ID.
class LicenceConfig {
  const LicenceConfig({
    this.providerId = localProviderId,
    this.serviceUrl,
    this.buyUrl,
    this.off = false,
    this.buildDate,
    this.supabaseUrl,
    this.supabaseKey,
  });

  /// The only provider in Phase 1: our own licence service (addendum E06).
  static const localProviderId = 'local';

  /// Keys and accounts live in Supabase (spec 037/040).
  static const supabaseProviderId = 'supabase';

  /// The provider this build talks to. A stored key from another provider is
  final String providerId;

  /// The licence service's base URL, for example `https://licence.example`.
  final Uri? serviceUrl;

  /// The page where a pass is bought, opened in the browser.
  final Uri? buyUrl;

  /// A developer build: everything unlocked and no licence traffic.
  final bool off;
  final DateTime? buildDate;

  /// The Supabase project's URL (spec 037): sign-in and the licence functions.
  /// Public by design, like [supabaseKey].
  final Uri? supabaseUrl;

  /// The publishable (anon) key, sent as `apikey`. It can read nothing but the
  final String? supabaseKey;

  /// Sign-in is on: everyone signs in with an email code before using the app.
  bool get accountConfigured =>
      !off && supabaseUrl != null && (supabaseKey ?? '').isNotEmpty;

  /// Licensing is on and has somewhere to ask.
  bool get configured => !off && (serviceUrl != null || accountConfigured);

  static LicenceConfig fromEnvironment() => parse(
    url: const String.fromEnvironment('LICENCE_URL'),
    buyUrl: const String.fromEnvironment('LICENCE_BUY_URL'),
    off: const bool.fromEnvironment('LICENCE_OFF'),
    buildDate: const String.fromEnvironment('BUILD_DATE'),
    supabaseUrl: const String.fromEnvironment('SUPABASE_URL'),
    supabaseKey: const String.fromEnvironment('SUPABASE_PUBLISHABLE_KEY'),
  );

  /// Reads the raw build values. A service URL must be https, or http to this
  /// machine for local testing; anything else leaves licensing unconfigured.
  static LicenceConfig parse({
    String url = '',
    String buyUrl = '',
    bool off = false,
    String buildDate = '',
    String supabaseUrl = '',
    String supabaseKey = '',
  }) => LicenceConfig(
    providerId:
        _serviceUri(supabaseUrl) != null && supabaseKey.trim().isNotEmpty
        ? supabaseProviderId
        : localProviderId,
    serviceUrl: _serviceUri(url),
    buyUrl: _webUri(buyUrl),
    off: off,
    supabaseUrl: _serviceUri(supabaseUrl),
    supabaseKey: supabaseKey.trim().isEmpty ? null : supabaseKey.trim(),
    // A date-only BUILD_DATE ("2026-11-09") is that calendar day in UTC, whatever the
    // local time zone: parsing it as local time shifted the fallback cut-off by a day.
    buildDate: DateTime.tryParse(
      RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(buildDate.trim())
          ? '${buildDate.trim()}T00:00:00Z'
          : buildDate,
    )?.toUtc(),
  );

  static Uri? _serviceUri(String raw) {
    final uri = _webUri(raw);
    if (uri == null) return null;
    if (uri.scheme == 'https') return uri;
    const local = {'localhost', '127.0.0.1', '::1'};
    return local.contains(uri.host) ? uri : null;
  }

  static Uri? _webUri(String raw) {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null || !uri.hasAuthority) return null;
    return (uri.scheme == 'https' || uri.scheme == 'http') ? uri : null;
  }
}
