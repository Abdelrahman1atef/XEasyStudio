import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
// sign-in Studio has no licence answer to read the campaign from, so the
// sign-in screen asks this one public endpoint. It is only ever a message:
// the Pro access itself is decided by the licence answer after sign-in.

/// A GET with [headers]: the status and the decoded body.
typedef GetHttp = Future<({int status, Object? body})> Function(
  Uri url,
  Map<String, String> headers,
);

/// [GetHttp] over `dart:io`: short timeouts, no redirects, JSON back.
Future<({int status, Object? body})> ioGetHttp(
  Uri url,
  Map<String, String> headers,
) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 4);
  try {
    final request = await client.getUrl(url);
    request.followRedirects = false;
    headers.forEach(request.headers.set);
    final response = await request.close().timeout(const Duration(seconds: 5));
    final text = await response
        .transform(utf8.decoder)
        .join()
        .timeout(const Duration(seconds: 5));
    Object? decoded;
    try {
      decoded = text.isEmpty ? null : jsonDecode(text);
    } on FormatException {
      decoded = null;
    }
    return (status: response.statusCode, body: decoded);
  } finally {
    client.close(force: true);
  }
}

/// The public campaign answer. [endsAt] is set only when the server says the
/// end may be shown (`showEnd`): no end is promised or announced otherwise.
class PublicCampaign {
  const PublicCampaign({required this.active, this.endsAt});

  final bool active;
  final DateTime? endsAt;

  /// Reads the function's JSON (epoch milliseconds). Anything unreadable is
  /// not a running campaign.
  static PublicCampaign fromServer(Object? body) {
    if (body is! Map || body['active'] != true) {
      return const PublicCampaign(active: false);
    }
    final end = body['endsAt'];
    final show = body['showEnd'] == true;
    return PublicCampaign(
      active: true,
      endsAt: show && end is num
          ? DateTime.fromMillisecondsSinceEpoch(end.toInt(), isUtc: true)
          : null,
    );
  }
}

/// Fetches [PublicCampaign] once at start, fails closed (no campaign line)
/// and tells the sign-in screen when the answer arrives.
class PublicCampaignController extends ChangeNotifier {
  PublicCampaignController({
    required this.baseUrl,
    required this.publishableKey,
    GetHttp? http,
    this.timeout = const Duration(seconds: 5),
  }) : _http = http ?? ioGetHttp;

  final Uri baseUrl;
  final String publishableKey;
  final Duration timeout;
  final GetHttp _http;

  PublicCampaign _current = const PublicCampaign(active: false);
  PublicCampaign get current => _current;

  Future<void> load() async {
    PublicCampaign result = const PublicCampaign(active: false);
    try {
      final base = baseUrl.path.endsWith('/')
          ? baseUrl.path.substring(0, baseUrl.path.length - 1)
          : baseUrl.path;
      final reply = await _http(
        baseUrl.replace(path: '$base/functions/v1/campaign-status'),
        {'apikey': publishableKey},
      ).timeout(timeout);
      if (reply.status == 200) result = PublicCampaign.fromServer(reply.body);
    } on Object {
      // No answer: no campaign line.
    }
    if (result.active == _current.active && result.endsAt == _current.endsAt) {
      return;
    }
    _current = result;
    notifyListeners();
  }
}
