import '../licence/account_api.dart';

/// What a client sends (spec 047): a problem, a feature idea or a note for the
/// developer.
enum TicketKind {
  problem('Report a problem', 'Something does not work or looks wrong.'),
  idea('Suggest a feature', 'An idea that would make the app better.'),
  note('Note for the developer', 'Anything else you want us to know.');

  const TicketKind(this.label, this.hint);

  final String label;
  final String hint;
}

/// How a send ended.
sealed class TicketResult {
  const TicketResult();
}

/// The service has it, as ticket number [id].
final class TicketSent extends TicketResult {
  const TicketSent(this.id);
  final int id;
}

/// Not sent; [reason] is a line for the user.
final class TicketNotSent extends TicketResult {
  const TicketNotSent(this.reason);
  final String reason;
}

/// Posts tickets to the `ticket` function, with the user's session when they
/// are signed in: the server takes the email from it, never from the body.
class TicketSender {
  TicketSender({
    required this.baseUrl,
    required this.publishableKey,
    AuthHttp? http,
    this.accessToken,
    this.appVersion,
    this.os,
  }) : _http = http ?? ioAuthHttp;

  final Uri baseUrl;
  final String publishableKey;
  final AuthHttp _http;

  /// The signed-in user's access token, or null.
  final Future<String?> Function()? accessToken;
  final String? appVersion;
  final String? os;

  static const maxTitle = 150;
  static const maxBody = 5000;

  Future<TicketResult> send({
    required TicketKind kind,
    required String title,
    required String body,
  }) async {
    String? token;
    try {
      token = await accessToken?.call();
    } on Object {
      token = null;
    }
    final base = baseUrl.path.endsWith('/')
        ? baseUrl.path.substring(0, baseUrl.path.length - 1)
        : baseUrl.path;
    String cut(String s, int max) {
      final t = s.trim();
      return t.length > max ? t.substring(0, max) : t;
    }

    try {
      final reply = await _http(
        baseUrl.replace(path: '$base/functions/v1/ticket'),
        {
          'kind': kind.name,
          'source': 'app',
          'title': cut(title, maxTitle),
          'body': cut(body, maxBody),
          'app': {
            if (appVersion != null) 'version': appVersion,
            if (os != null) 'os': os,
          },
        },
        {
          'apikey': publishableKey,
          'content-type': 'application/json',
          if (token != null) 'authorization': 'Bearer $token',
        },
      );
      final json = reply.body;
      if ((reply.status == 200 || reply.status == 201) &&
          json is Map &&
          json['ok'] == true) {
        final id = json['id'];
        return TicketSent(id is int ? id : int.tryParse('$id') ?? 0);
      }
      if (reply.status == 429) {
        return const TicketNotSent(
          'Too many tickets were sent. Try again in an hour.',
        );
      }
      if (reply.status == 400 && json is Map && json['reason'] is String) {
        return TicketNotSent(json['reason'] as String);
      }
      return const TicketNotSent(
        'The ticket could not be sent. Try again later.',
      );
    } on Object {
      return const TicketNotSent(
        'No connection. Check your internet and try again.',
      );
    }
  }
}
