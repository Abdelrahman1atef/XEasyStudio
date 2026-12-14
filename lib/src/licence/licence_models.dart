library;

/// What the provider said about a key.
enum LicenceStatus {
  trialing,
  active,

  /// Paid, and ends on [LicenceResult.endsAt] without renewing (a one-off pass).
  activeNotRenewing,
  expired,
  revoked,

  /// Paused by the owner (spec 040): nothing unlocks until it is lifted.
  suspended,
  invalid,

  /// The key is in use on all the machines it allows.
  limitReached;

  /// The key unlocks something right now.
  bool get entitles => switch (this) {
    trialing || active || activeNotRenewing => true,
    _ => false,
  };
}

/// A PC that holds the licence (spec 040). Never an ID.
class LicencePc {
  const LicencePc({this.name, this.os, this.lastSeen, this.thisPc = false});
  final String? name;
  final String? os;
  final DateTime? lastSeen;
  final bool thisPc;
}

/// What a refusal for "too many PCs" lets the user do (spec 040 Â§2).
class MoveOffer {
  const MoveOffer({
    this.inUse = const [],
    this.canMove = false,
    this.moveAvailableAt,
    this.fromAccount = false,
  });

  /// The PCs that hold the licence now.
  final List<LicencePc> inUse;

  /// "Move it to this PC?" may be offered.
  final bool canMove;

  /// When the 30-day rule next allows a move.
  final DateTime? moveAvailableAt;

  /// The licence is the signed-in account's, not a key's.
  final bool fromAccount;
}

/// What a state unlocks (the entitlement table's columns).
enum Tier { free, trial, pro, team }

/// The global Pro campaign as the server last reported it (spec 046 Â§2.2).
///
/// [serverTime] is the server's clock at that answer; every later decision
/// adds the time elapsed since the check to it, so the device clock alone
/// never extends or ends a campaign.
class CampaignSnapshot {
  const CampaignSnapshot({
    required this.active,
    required this.serverTime,
    this.endsAt,
  });

  /// The campaign was running when the server answered.
  final bool active;

  /// The server's time of the answer (UTC).
  final DateTime serverTime;

  /// The announced end, or `null` when none is set.
  final DateTime? endsAt;

  Map<String, Object?> toJson() => {
    'active': active,
    'endsAt': endsAt?.toUtc().toIso8601String(),
    'serverTime': serverTime.toUtc().toIso8601String(),
  };

  /// Reads the cache form written by [toJson].
  static CampaignSnapshot? fromJson(Object? json) {
    if (json is! Map) return null;
    final time = _date(json['serverTime']);
    if (time == null || json['active'] is! bool) return null;
    return CampaignSnapshot(
      active: json['active'] as bool,
      serverTime: time,
      endsAt: _date(json['endsAt']),
    );
  }

  /// Reads the service's `campaign` object (epoch milliseconds). Without a
  /// usable server time the answer is ignored: no campaign.
  static CampaignSnapshot? fromServer(Object? body) {
    if (body is! Map) return null;
    DateTime? millis(Object? v) => v is num
        ? DateTime.fromMillisecondsSinceEpoch(v.toInt(), isUtc: true)
        : null;
    final time = millis(body['serverTime']);
    if (time == null || body['active'] is! bool) return null;
    return CampaignSnapshot(
      active: body['active'] as bool,
      serverTime: time,
      endsAt: millis(body['endsAt']),
    );
  }
}

/// One answer from the provider. Fields it did not return stay `null`.
class LicenceResult {
  const LicenceResult({
    required this.status,
    this.plan,
    this.endsAt,
    this.paidMonths,
    this.activationsAllowed,
    this.pcName,
    this.offer,
    this.campaign,
  });

  final LicenceStatus status;

  /// The Pro campaign the server reported with this answer (spec 046).
  final CampaignSnapshot? campaign;

  /// The name of the PC this licence is bound to (this one), when known.
  final String? pcName;

  /// Set with [LicenceStatus.limitReached]: the PCs in use and whether a move
  /// is allowed. Not kept on disk.
  final MoveOffer? offer;

  /// The provider's product or plan name, mapped to a tier by [tierOfPlan].
  final String? plan;

  /// Trial end, or the paid-through date of a pass.
  final DateTime? endsAt;
  final int? paidMonths;

  /// The machine limit, when the provider says it.
  final int? activationsAllowed;

  Map<String, Object?> toJson() => {
    'status': status.name,
    'plan': plan,
    'endsAt': endsAt?.toUtc().toIso8601String(),
    'paidMonths': paidMonths,
    'activationsAllowed': activationsAllowed,
    'pcName': pcName,
    'campaign': campaign?.toJson(),
  };

  static LicenceResult? fromJson(Object? json) {
    if (json is! Map) return null;
    final status = LicenceStatus.values.asNameMap()[json['status']];
    if (status == null) return null;
    return LicenceResult(
      status: status,
      plan: json['plan'] is String ? json['plan'] as String : null,
      endsAt: _date(json['endsAt']),
      paidMonths: json['paidMonths'] is int ? json['paidMonths'] as int : null,
      activationsAllowed: json['activationsAllowed'] is int
          ? json['activationsAllowed'] as int
          : null,
      pcName: json['pcName'] is String ? json['pcName'] as String : null,
      campaign: CampaignSnapshot.fromJson(json['campaign']),
    );
  }
}

/// The plans this build knows (plan decision 4). Others unlock only Free.
Tier? tierOfPlan(String? plan) => switch (plan) {
  'trial' => Tier.trial,
  'pro' => Tier.pro,
  'team' => Tier.team,
  _ => null,
};

DateTime? _date(Object? value) =>
    value is String ? DateTime.tryParse(value)?.toUtc() : null;

/// Reads an ISO date written by [LicenceResult.toJson] or the cache.
DateTime? readDate(Object? value) => _date(value);
