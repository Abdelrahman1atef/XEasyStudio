import 'licence_models.dart';

/// How long Studio keeps working without a successful online check
const offlineWindow = Duration(minutes: 30);
enum OnlineStatus {
  /// The launch check has not finished.
  checking,

  /// No answer at launch (no internet, or the server is down): full screen.
  needsInternet,

  /// Connected, or nothing to check.
  online,

  /// Connection lost; Studio keeps working until [offlineWindow] ends.
  offlineBanner,

  /// Offline for longer than [offlineWindow]: locked until it reconnects.
  locked,
}
const fallbackPaidMonths = 12;

/// The derived state of the Tiers and states table.
enum LicenceState {
  free,
  trial,
  pro,
  team,
  lapsed,

  /// Offline, still inside [offlineWindow].
  offline,

  /// Offline for longer than [offlineWindow].
  offlineLocked,

  /// A developer build (`LICENCE_OFF`): everything unlocked.
  developer,
}

/// Why the state is Free or Lapsed when a key is stored.
enum LicenceReason {
  expired,
  trialEnded,
  revoked,
  invalid,
  limitReached,
  offlineTooLong,

  /// The key belongs to a provider this build is not configured for.
  otherStore,

  /// This build has no licence service.
  notConfigured,

  /// The key is for a plan this build does not know.
  unknownProduct,
}

/// A long-time subscriber's Pro, kept for builds made while they paid.
class FallbackRecord {
  const FallbackRecord({required this.paidThrough, required this.paidMonths});

  final DateTime paidThrough;
  final int paidMonths;

  Map<String, Object?> toJson() => {
    'paidThrough': paidThrough.toUtc().toIso8601String(),
    'paidMonths': paidMonths,
  };

  static FallbackRecord? fromJson(Object? json) {
    if (json is! Map) return null;
    final through = readDate(json['paidThrough']);
    final months = json['paidMonths'];
    if (through == null || months is! int) return null;
    return FallbackRecord(paidThrough: through, paidMonths: months);
  }
}

/// What Studio remembers about its licence in `<config>/licence.json`.
class LicenceCache {
  LicenceCache({
    this.providerId,
    this.machineId,
    this.keyLast4,
    this.last,
    this.lastSuccessAt,
    this.lastFailureAt,
    this.latestSeenAt,
    this.fallback,
  });

  String? providerId;

  /// This install's random ID (plan decision 5). Kept across deactivation.
  String? machineId;
  String? keyLast4;
  LicenceResult? last;
  DateTime? lastSuccessAt;
  DateTime? lastFailureAt;
  DateTime? latestSeenAt;
  FallbackRecord? fallback;

  /// Forgets the key's data but keeps the machine ID.
  void clearKey() {
    providerId = null;
    keyLast4 = null;
    last = null;
    lastSuccessAt = null;
    lastFailureAt = null;
    fallback = null;
  }

  Map<String, Object?> toJson() => {
    'providerId': providerId,
    'machineId': machineId,
    'keyLast4': keyLast4,
    'last': last?.toJson(),
    'lastSuccessAt': lastSuccessAt?.toUtc().toIso8601String(),
    'lastFailureAt': lastFailureAt?.toUtc().toIso8601String(),
    'latestSeenAt': latestSeenAt?.toUtc().toIso8601String(),
    'fallback': fallback?.toJson(),
  };

  static LicenceCache fromJson(Object? json) {
    if (json is! Map) return LicenceCache();
    String? text(String key) =>
        json[key] is String && (json[key] as String).isNotEmpty
        ? json[key] as String
        : null;
    return LicenceCache(
      providerId: text('providerId'),
      machineId: text('machineId'),
      keyLast4: text('keyLast4'),
      last: LicenceResult.fromJson(json['last']),
      lastSuccessAt: readDate(json['lastSuccessAt']),
      lastFailureAt: readDate(json['lastFailureAt']),
      latestSeenAt: readDate(json['latestSeenAt']),
      fallback: FallbackRecord.fromJson(json['fallback']),
    );
  }
}
class EffectiveLicence {
  const EffectiveLicence({
    required this.state,
    required this.tier,
    this.reason,
    this.viaFallback = false,
    this.endsAt,
    this.windowLeft,
    this.fallbackThrough,
    this.campaign = false,
  });

  static const free = EffectiveLicence(
    state: LicenceState.free,
    tier: Tier.free,
  );

  final LicenceState state;

  /// The entitlement column this state uses.
  final Tier tier;
  final LicenceReason? reason;
  final bool viaFallback;

  /// Trial end, or the paid-through date of the current pass.
  final DateTime? endsAt;

  /// Offline time left, while offline within [offlineWindow].
  final Duration? windowLeft;

  /// The paid-through date the fallback covers builds up to.
  final DateTime? fallbackThrough;

  /// Pro comes from the global Pro campaign (spec 046), not from a paid or
  /// trial entitlement. [endsAt] is then the announced campaign end, if any.
  final bool campaign;
}
/// then applies the global Pro campaign (spec 046 Â§2.2).
///
/// The campaign only lifts outcomes that lack Pro because of a trial or an
/// ended trial/pass: Free, Trial and expired. It never lifts Team or paid
/// Pro (nothing to lift), revoked, suspended, invalid, a full machine limit,
/// the offline lock, or a key from another store.
EffectiveLicence deriveLicence({
  required LicenceCache cache,
  required bool hasKey,
  required DateTime now,
  required String configuredProvider,
  required bool configured,
  DateTime? buildDate,
}) {
  final base = _deriveBase(
    cache: cache,
    hasKey: hasKey,
    now: now,
    configuredProvider: configuredProvider,
    configured: configured,
    buildDate: buildDate,
  );
  final snapshot = cache.last?.campaign;
  final success = cache.lastSuccessAt;
  if (!hasKey || snapshot == null || success == null) return base;
  final liftable =
      base.tier == Tier.trial ||
      (base.state == LicenceState.lapsed &&
          base.tier == Tier.free &&
          (base.reason == LicenceReason.expired ||
              base.reason == LicenceReason.trialEnded));
  if (!liftable || !campaignRunning(snapshot, cache: cache, now: now)) {
    return base;
  }
  return EffectiveLicence(
    state: base.state == LicenceState.offline
        ? LicenceState.offline
        : LicenceState.pro,
    tier: Tier.pro,
    endsAt: snapshot.endsAt,
    windowLeft: base.windowLeft,
    campaign: true,
  );
}

/// Is [snapshot] still running now? The server time of the last answer plus
/// the time elapsed since that check (never earlier than the latest time
/// seen, so a clock moved back adds nothing) is compared with the announced
/// end. Without a successful check there is no verified campaign.
bool campaignRunning(
  CampaignSnapshot snapshot, {
  required LicenceCache cache,
  required DateTime now,
}) {
  final success = cache.lastSuccessAt;
  if (!snapshot.active || success == null) return false;
  final latest = cache.latestSeenAt;
  final seen = latest != null && latest.isAfter(now) ? latest : now;
  final elapsed = seen.difference(success);
  final serverNow = snapshot.serverTime.add(
    elapsed.isNegative ? Duration.zero : elapsed,
  );
  final end = snapshot.endsAt;
  return end == null || serverNow.isBefore(end);
}

EffectiveLicence _deriveBase({
  required LicenceCache cache,
  required bool hasKey,
  required DateTime now,
  required String configuredProvider,
  required bool configured,
  DateTime? buildDate,
}) {
  final last = cache.last;
  if (!hasKey || last == null) return EffectiveLicence.free;
  if (cache.providerId != configuredProvider) {
    return const EffectiveLicence(
      state: LicenceState.free,
      tier: Tier.free,
      reason: LicenceReason.otherStore,
    );
  }
  if (!configured) {
    return const EffectiveLicence(
      state: LicenceState.free,
      tier: Tier.free,
      reason: LicenceReason.notConfigured,
    );
  }
  final latest = cache.latestSeenAt;
  final seen = latest != null && latest.isAfter(now) ? latest : now;
  final fallback = cache.fallback;
  final fallbackApplies =
      fallback != null &&
      fallback.paidMonths >= fallbackPaidMonths &&
      buildDate != null &&
      !buildDate.isAfter(fallback.paidThrough);

  EffectiveLicence lapse(LicenceReason reason, {bool allowFallback = true}) {
    final state = reason == LicenceReason.offlineTooLong
        ? LicenceState.offlineLocked
        : LicenceState.lapsed;
    if (allowFallback && fallbackApplies) {
      return EffectiveLicence(
        state: state,
        tier: Tier.pro,
        reason: reason,
        viaFallback: true,
        endsAt: last.endsAt,
        fallbackThrough: fallback.paidThrough,
      );
    }
    return EffectiveLicence(
      state: state,
      tier: Tier.free,
      reason: reason,
      endsAt: last.endsAt,
      fallbackThrough: fallback?.paidThrough,
    );
  }

  final planTier = tierOfPlan(last.plan);
  switch (last.status) {
    case LicenceStatus.revoked:
    case LicenceStatus.suspended:
      return lapse(LicenceReason.revoked, allowFallback: false);
    case LicenceStatus.invalid:
      return lapse(LicenceReason.invalid, allowFallback: false);
    case LicenceStatus.limitReached:
      return lapse(LicenceReason.limitReached);
    case LicenceStatus.expired:
      return lapse(
        planTier == Tier.trial
            ? LicenceReason.trialEnded
            : LicenceReason.expired,
      );
    case LicenceStatus.trialing:
    case LicenceStatus.active:
    case LicenceStatus.activeNotRenewing:
      break;
  }
  final tier = last.status == LicenceStatus.trialing ? Tier.trial : planTier;
  if (tier == null) {
    return const EffectiveLicence(
      state: LicenceState.free,
      tier: Tier.free,
      reason: LicenceReason.unknownProduct,
    );
  }
  final endsAt = last.endsAt;
  if (endsAt != null &&
      last.status != LicenceStatus.active &&
      seen.isAfter(endsAt)) {
    return lapse(
      tier == Tier.trial ? LicenceReason.trialEnded : LicenceReason.expired,
    );
  }
  final success = cache.lastSuccessAt;
  final sinceSuccess = success == null ? null : seen.difference(success);
  if (sinceSuccess == null || sinceSuccess > offlineWindow) {
    return lapse(LicenceReason.offlineTooLong);
  }
  final failure = cache.lastFailureAt;
  final offline =
      failure != null && success != null && failure.isAfter(success);
  return EffectiveLicence(
    state: offline
        ? LicenceState.offline
        : switch (tier) {
            Tier.trial => LicenceState.trial,
            Tier.team => LicenceState.team,
            _ => LicenceState.pro,
          },
    tier: tier,
    endsAt: endsAt,
    windowLeft: offline ? offlineWindow - sinceSuccess : null,
    fallbackThrough: fallbackApplies ? fallback.paidThrough : null,
  );
}
