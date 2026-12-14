import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../cli/secret_redactor.dart';
import 'account_controller.dart';
import 'entitlements.dart';
import 'key_store.dart';
import 'licence_config.dart';
import 'licence_models.dart';
import 'licence_provider.dart';
import 'machine_identity.dart';
import 'supabase_licence_provider.dart';
import 'licence_state.dart';

/// A line for the Licence card: what just happened, in plain words.
class LicenceMessage {
  const LicenceMessage(this.text, {this.error = false});
  final String text;
  final bool error;
}

/// Owns the key, the cache and the checks (spec 034, Phase 1).
///
/// The key lives only in [LicenceKeyStore] and in memory; `licence.json`
/// holds what is safe to keep as text. Nothing here talks to the CLI.
class LicenceController extends ChangeNotifier {
  LicenceController({
    required this.config,
    required this.keyStore,
    LicenceProvider? provider,
    this.account,
    this.cacheFile,
    DateTime Function()? clock,
    Duration Function()? monotonic,
    String Function()? newMachineId,
  }) : _provider = config.configured ? provider : null,
       _clock = clock ?? DateTime.now,
       _monotonic = monotonic ?? _stopwatchElapsed(),
       _newMachineId = newMachineId ?? _randomMachineId;

  static Duration Function() _stopwatchElapsed() {
    final watch = Stopwatch()..start();
    return () => watch.elapsed;
  }

  final LicenceConfig config;

  /// `<config>/licence.json`; `null` keeps the cache in memory (tests).
  final File? cacheFile;

  /// Where the key is kept (OS protected storage, or this session only).
  final LicenceKeyStore keyStore;
  final LicenceProvider? _provider;

  /// The signed-in account (spec 037); null in builds without sign-in.
  final AccountLicenceSource? account;
  final DateTime Function() _clock;
  final Duration Function() _monotonic;
  final String Function() _newMachineId;
  final MemoryKeyStore _session = MemoryKeyStore();

  LicenceCache _cache = LicenceCache();
  String? _key;
  bool _sessionOnly = false;
  bool _keyLost = false;
  bool _busy = false;
  bool _checking = false;
  int _failures = 0;
  Duration _lastTick = Duration.zero;
  LicenceMessage? _message;
  MoveOffer? _moveOffer;
  String? _notice;
  Timer? _next;
  Timer? _hourly;
  Timer? _purchaseTimer;
  bool _scheduling = false;
  int _minutes = 1;

  /// Spec 041: this run's first check has finished (either way).
  bool _launchChecked = false;

  /// A check was answered by the service during this run.
  bool _onlineThisRun = false;

  /// There was nothing to check (no key, no account), so nothing to gate.
  bool _nothingToCheck = false;
  String? _unreachableReason;

  /// After "Buy a pass" opens the browser, Studio checks again when its window
  /// regains focus, and every [purchaseCheckEvery] while the app runs, until
  /// this time (spec 037-C): Pro arrives without the buyer doing anything.
  DateTime? _purchaseWatchUntil;
  static const purchaseWatchFor = Duration(minutes: 30);
  static const purchaseCheckEvery = Duration(minutes: 5);

  /// Retry delays after failed checks, then the heartbeat.
  static const retryDelays = [
    Duration(seconds: 30),
    Duration(minutes: 1),
    Duration(minutes: 2),
  ];
  static const checkInterval = Duration(minutes: 15);

  // ----- What the UI reads -------------------------------------------------

  EffectiveLicence get effective {
    if (config.off) {
      return const EffectiveLicence(
        state: LicenceState.developer,
        tier: Tier.team,
      );
    }
    return deriveLicence(
      cache: _cache,
      hasKey: _key != null || (account?.signedIn ?? false),
      now: _clock().toUtc(),
      configuredProvider: config.providerId,
      configured: config.configured,
      buildDate: config.buildDate,
    );
  }
  bool get onlineRequired =>
      !config.off && config.configured && _provider != null && account != null;

  /// What the online gate shows right now.
  OnlineStatus get online {
    if (!onlineRequired || _nothingToCheck) return OnlineStatus.online;
    if (!_launchChecked) return OnlineStatus.checking;
    if (!_onlineThisRun) return OnlineStatus.needsInternet;
    final success = _cache.lastSuccessAt;
    final failure = _cache.lastFailureAt;
    if (success == null || failure == null || !failure.isAfter(success)) {
      return OnlineStatus.online;
    }
    final latest = _cache.latestSeenAt;
    final now = _clock().toUtc();
    final seen = latest != null && latest.isAfter(now) ? latest : now;
    return seen.difference(success) > offlineWindow
        ? OnlineStatus.locked
        : OnlineStatus.offlineBanner;
  }

  /// Minutes left before Studio locks, while offline inside the window.
  int? get onlineMinutesLeft {
    if (online != OnlineStatus.offlineBanner) return null;
    final latest = _cache.latestSeenAt ?? _clock().toUtc();
    final left = offlineWindow - latest.difference(_cache.lastSuccessAt!);
    return left.inMinutes.clamp(0, offlineWindow.inMinutes);
  }

  /// The last check failed because the server answered with an error (5xx).
  bool get serverDown => (_unreachableReason ?? '').startsWith('HTTP 5');

  /// A response arrived, but it could not be used to verify the licence.
  /// Keep server refusals and malformed responses distinct from network loss.
  bool get serviceResponded =>
      (_unreachableReason ?? '').startsWith('HTTP ') ||
      _unreachableReason == 'unexpected answer';

  String? get serviceFailureMessage {
    if (!serviceResponded) return null;
    if (serverDown) {
      return "Our server isn't answering. Try again in a minute.";
    }
    final code = RegExp(r'^HTTP (\d{3})$').firstMatch(_unreachableReason!);
    if (code?.group(1) == '429') {
      return 'The licence service received too many requests. Wait a minute, '
          'then retry.';
    }
    return code == null
        ? 'The licence service returned an unexpected response. Retry, or '
              'contact support if this continues.'
        : 'The licence service returned an error (HTTP ${code.group(1)}). '
              'Retry, or contact support if this continues.';
  }

  bool allows(ProFeature feature) =>
      Entitlements.allows(effective.tier, feature);

  int? get accountLimit => Entitlements.accountLimit(effective.tier);

  bool get hasKey => _key != null;
  String? get maskedKey =>
      _cache.keyLast4 == null ? null : 'â€¢â€¢â€¢â€¢ ${_cache.keyLast4}';
  bool get sessionOnly => _sessionOnly;

  /// A key was activated before but could not be read back after a restart.
  bool get keyLost => _keyLost;

  bool get busy => _busy;
  bool get checking => _checking;
  LicenceMessage? get message => _message;

  /// Another PC holds the licence and a move may be offered (spec 040).
  MoveOffer? get moveOffer => _moveOffer;
  String? get notice => _notice;

  DateTime? get lastSuccessAt => _cache.lastSuccessAt;
  LicenceResult? get lastResult => _cache.last;
  bool get configured => config.configured;

  void clearNotice() {
    _notice = null;
    notifyListeners();
  }

  // ----- Start-up and schedule ---------------------------------------------
  Future<void> load() async {
    final file = cacheFile;
    if (file != null) {
      try {
        _cache = LicenceCache.fromJson(jsonDecode(await file.readAsString()));
      } on Object {
        _cache = LicenceCache();
      }
    }
    if (!config.off) {
      _key = await keyStore.read();
      _keyLost = _key == null && _cache.keyLast4 != null;
      if (_key != null) SecretRedactor.registerProcessSecret(_key!);
    }
    _tick();
    notifyListeners();
  }

  /// [load], then a check now, a heartbeat every 15 minutes and a
  /// per-minute re-derive so an end date or the 30-minute offline window
  /// applies while Studio runs (spec 041).
  Future<void> start() async {
    await load();
    _scheduling = true;
    _hourly = Timer.periodic(const Duration(minutes: 1), (_) {
      final before = online;
      _tick();
      if (online != before || _minutes++ % 60 == 0) {
        unawaited(_save());
        notifyListeners();
      }
    });
    await checkNow();
  }

  void _scheduleNext(Duration delay) {
    if (!_scheduling) return;
    _next?.cancel();
    _next = Timer(delay, () => unawaited(checkNow()));
  }

  @override
  void dispose() {
    _next?.cancel();
    _hourly?.cancel();
    _purchaseTimer?.cancel();
    super.dispose();
  }

  // ----- Actions -----------------------------------------------------------
  Future<void> activate(String raw) async {
    final key = raw.trim();
    if (key.isEmpty) {
      return _say('Paste the licence key from your email.', error: true);
    }
    final provider = _provider;
    if (config.off) return _say('This developer build needs no key.');
    if (provider == null) {
      return _say(
        'This build has no licence service, so keys cannot be activated.',
        error: true,
      );
    }
    if (key == _key) return checkNow();
    _busy = true;
    _message = null;
    notifyListeners();
    final machineId = await _machineIdForRequest();
    if (key == _key) {
      _busy = false; // the other window already activated this key
      return checkNow();
    }
    final reply = await provider.activate(key: key, machineId: machineId);
    _tick();
    switch (reply) {
      case Unreachable():
        _say(_unreachable, error: true, notify: false);
      case Answered(value: final result) when !result.status.entitles:
        _moveOffer = result.offer;
        _pendingKey = result.offer == null ? null : key;
        _say(_refusal(result), error: true, notify: false);
      case Answered(value: final result):
        _moveOffer = null;
        _pendingKey = null;
        final oldKey = _key;
        final kept = await keyStore.write(key);
        if (!kept) await _session.write(key);
        _sessionOnly = !kept;
        _keyLost = false;
        _key = key;
        SecretRedactor.registerProcessSecret(key);
        _cache
          ..providerId = provider.id
          ..keyLast4 = key.length <= 4 ? key : key.substring(key.length - 4)
          ..fallback = null;
        _applyResult(result);
        var note = '';
        if (oldKey != null) {
          final released = await provider.deactivate(
            key: oldKey,
            machineId: machineId,
          );
          SecretRedactor.unregisterProcessSecret(oldKey);
          if (released is! Answered<bool> || !released.value) {
            note =
                ' The previous key could not be released on this machine; '
                'its slot stays taken until support frees it.';
          }
        }
        _say('${_activeLine(result)}$note', notify: false);
    }
    _busy = false;
    await _save();
    notifyListeners();
  }

  /// The buyer went to pay: look for the new pass for a while.
  bool get watchingForPurchase {
    final until = _purchaseWatchUntil;
    return until != null && _clock().isBefore(until);
  }

  void startPurchaseWatch() {
    _purchaseWatchUntil = _clock().add(purchaseWatchFor);
    _purchaseTimer?.cancel();
    // The timer only runs in the real app (start() was called); tests drive
    // [onWindowFocused] and the clock instead.
    if (_scheduling) {
      _purchaseTimer = Timer.periodic(purchaseCheckEvery, (timer) {
        if (!watchingForPurchase) {
          timer.cancel();
          return;
        }
        unawaited(checkNow());
      });
    }
  }

  /// The window regained focus: if a purchase is being waited for, check now.
  Future<void> onWindowFocused() async {
    if (!watchingForPurchase) return;
    await checkNow();
  }
  Future<void> checkNow() async {
    final provider = _provider;
    if (config.off || _checking) return;
    final acct = account;
    if (acct != null && acct.signedIn) {
      _nothingToCheck = false;
      await _checkAccount(acct);
      return;
    }
    if (provider == null) return _noCheckNeeded();
    await _syncFromDisk(); // the other Studio window may have changed the key
    final key = _key;
    if (key == null) return _noCheckNeeded();
    if (_cache.providerId != provider.id) return _noCheckNeeded();
    _nothingToCheck = false;
    _checking = true;
    notifyListeners();
    final before = effective;
    final machineId = await _machineIdForRequest();
    // A key the other window replaced or removed is no longer ours to check.
    final current = _key;
    if (current == null) {
      _checking = false;
      notifyListeners();
      return;
    }
    final reply = await provider.validate(key: current, machineId: machineId);
    _tick();
    _launchChecked = true;
    switch (reply) {
      case Unreachable(reason: final why):
        _unreachableReason = why;
        _cache.lastFailureAt = _clock().toUtc();
        _failures++;
        _scheduleNext(retryDelays[min(_failures, retryDelays.length) - 1]);
      case Answered(value: final result):
        _applyResult(result);
        _failures = 0;
        _scheduleNext(checkInterval);
    }
    _checking = false;
    _noticeIfLowered(before);
    await _save();
    notifyListeners();
  }

  /// Asks the account's `licence` function (starts the trial at the first
  /// sign-in, registers this machine). An outage keeps the cached answer.
  Future<void> _checkAccount(AccountLicenceSource acct) async {
    _checking = true;
    notifyListeners();
    final before = effective;
    final machineId = await _machineIdForRequest();
    final reply = await acct.licence(machineId: machineId);
    _tick();
    _launchChecked = true;
    switch (reply) {
      case Unreachable(reason: final why):
        _unreachableReason = why;
        if (acct.signedIn) {
          _cache.lastFailureAt = _clock().toUtc();
          _failures++;
          _scheduleNext(retryDelays[min(_failures, retryDelays.length) - 1]);
        }
      case Answered(value: final result):
        _cache.providerId = config.providerId;
        final offer = result.offer;
        _moveOffer = offer == null
            ? null
            : MoveOffer(
                inUse: offer.inUse,
                canMove: offer.canMove,
                moveAvailableAt: offer.moveAvailableAt,
                fromAccount: true,
              );
        if (offer != null) {
          _say(
            _refusal(LicenceResult(status: result.status, offer: _moveOffer)),
            error: true,
            notify: false,
          );
        }
        _applyResult(result);
        _failures = 0;
        _scheduleNext(checkInterval);
    }
    _checking = false;
    _noticeIfLowered(before);
    await _save();
    notifyListeners();
  }

  /// The signed-in address, or null.
  String? get accountEmail => account?.signedIn == true ? account!.email : null;

  /// Sign out of the account on this computer (Settings, "Sign out").
  Future<void> signOutAccount() async {
    final acct = account;
    if (acct == null) return;
    await acct.signOut(machineId: await _machineIdForRequest());
  }

  /// "Move licence to this PC": the user confirmed the offer (spec 040). For a
  /// key it sends `move`; for the account it sends `move: true`. A refusal
  /// (too early, revoked, offline) says why and changes nothing.
  Future<void> moveToThisPc() async {
    final offer = _moveOffer;
    if (offer == null || !offer.canMove || _busy) return;
    _busy = true;
    _message = null;
    notifyListeners();
    final machineId = await _machineIdForRequest();
    final acct = account;
    final provider = _provider;
    final key = _pendingKey ?? _key;
    final ProviderReply<LicenceResult> reply;
    if (offer.fromAccount && acct != null) {
      reply = await acct.licence(machineId: machineId, move: true);
    } else if (provider is MovableLicenceProvider && key != null) {
      reply = await provider.move(key: key, machineId: machineId);
    } else {
      _busy = false;
      _say('This build cannot move a licence.', error: true);
      return;
    }
    _tick();
    switch (reply) {
      case Unreachable():
        _say(_unreachable, error: true, notify: false);
      case Answered(value: final result) when !result.status.entitles:
        _moveOffer = result.offer == null
            ? null
            : MoveOffer(
                inUse: result.offer!.inUse,
                canMove: result.offer!.canMove,
                moveAvailableAt: result.offer!.moveAvailableAt,
                fromAccount: offer.fromAccount,
              );
        _say(_refusal(result), error: true, notify: false);
      case Answered(value: final result):
        _moveOffer = null;
        if (!offer.fromAccount && key != null) {
          final kept = await keyStore.write(key);
          if (!kept) await _session.write(key);
          _sessionOnly = !kept;
          _keyLost = false;
          _key = key;
          SecretRedactor.registerProcessSecret(key);
          _cache
            ..providerId = provider!.id
            ..keyLast4 = key.length <= 4 ? key : key.substring(key.length - 4);
        }
        _pendingKey = null;
        _applyResult(result);
        final name = result.pcName;
        _say(
          'The licence now runs on this PC${name == null ? '' : ' ($name)'}.',
          notify: false,
        );
    }
    _busy = false;
    await _save();
    notifyListeners();
  }

  /// The key typed for an activation that was refused with a move offer: kept
  /// in memory only until the move succeeds.
  String? _pendingKey;

  /// Signed out: forget the account's cached licence (a key keeps its own).
  Future<void> accountSignedOut() async {
    if (_key == null) {
      _cache
        ..last = null
        ..fallback = null;
    }
    await _save();
    notifyListeners();
  }
  /// when the slot could not be freed and [force] was not given.
  Future<bool> deactivate({bool force = false}) async {
    await _syncFromDisk();
    final key = _key;
    if (key == null) return true;
    final provider = _provider;
    _busy = true;
    notifyListeners();
    var freed = false;
    if (provider != null && _cache.providerId == provider.id) {
      final reply = await provider.deactivate(
        key: key,
        machineId: await _machineIdForRequest(),
      );
      freed = reply is Answered<bool> && reply.value;
    }
    if (!freed && !force) {
      _busy = false;
      _say(
        'This machine could not be released, so it still uses one of the '
        "key's machine slots. Try again when online, or remove the key from "
        'this machine anyway.',
        error: true,
      );
      return false;
    }
    await keyStore.delete();
    await _session.delete();
    SecretRedactor.unregisterProcessSecret(key);
    _key = null;
    _sessionOnly = false;
    _keyLost = false;
    _cache.clearKey();
    _busy = false;
    await _save();
    _say(
      freed
          ? 'This machine was released. Studio is on Free.'
          : 'The key was removed from this machine. Its slot stays taken '
                'until support frees it.',
    );
    return true;
  }
  Future<bool> startTrial(String email) async {
    final address = email.trim();
    if (!RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(address)) {
      _say('Enter a valid email address.', error: true);
      return false;
    }
    final provider = _provider;
    if (provider == null) {
      _say(
        config.off
            ? 'This developer build needs no trial.'
            : 'This build has no licence service, so a trial cannot start.',
        error: true,
      );
      return false;
    }
    _busy = true;
    notifyListeners();
    final reply = await provider.startTrial(
      email: address,
      machineId: await _machineIdForRequest(),
    );
    _busy = false;
    await _save();
    switch (reply) {
      case Unreachable():
        _say(_unreachable, error: true);
        return false;
      case Answered(value: TrialReply(started: true)):
        _say(
          'We emailed your 14-day trial key to $address. Paste it below to '
          'start the trial.',
        );
        return true;
      case Answered(value: final trial):
        _say(switch (trial.reason) {
          'trial already used' =>
            'A trial was already used on this machine or with this email. '
                'Buy a pass to keep using Pro.',
          'this email already has a licence' =>
            'This email already has a licence. Use the key from your email.',
          final reason? =>
            'The trial could not start: ${SecretRedactor(const []).redact(reason)}',
          null => 'The trial could not start.',
        }, error: true);
        return false;
    }
  }

  // ----- Internals ---------------------------------------------------------

  /// A check that found nothing to ask: the online gate has nothing to gate.
  void _noCheckNeeded() {
    _nothingToCheck = true;
    _launchChecked = true;
    notifyListeners();
  }

  static const _unreachable =
      'The licence service could not be reached. Check your connection and '
      'try again.';

  void _applyResult(LicenceResult result) {
    final now = _clock().toUtc();
    _onlineThisRun = true;
    _unreachableReason = null;
    _cache
      ..last = result
      ..lastSuccessAt = now
      ..lastFailureAt = null
      ..latestSeenAt = now;
    if (result.status == LicenceStatus.revoked) {
      _cache.fallback = null;
      return;
    }
    final months = result.paidMonths ?? 0;
    final through = result.endsAt;
    if (months >= fallbackPaidMonths &&
        through != null &&
        result.plan != 'trial') {
      final old = _cache.fallback;
      _cache.fallback = FallbackRecord(
        paidThrough: old != null && old.paidThrough.isAfter(through)
            ? old.paidThrough
            : through,
        paidMonths: max(months, old?.paidMonths ?? 0),
      );
    }
  }

  /// Moves the latest time seen forward by the wall clock or by monotonic
  /// time, whichever is later, so a clock moved back adds no grace.
  void _tick() {
    final now = _clock().toUtc();
    final elapsed = _monotonic();
    final step = elapsed - _lastTick;
    _lastTick = elapsed;
    final previous = _cache.latestSeenAt;
    var seen = now;
    if (previous != null) {
      final advanced = previous.add(step.isNegative ? Duration.zero : step);
      if (advanced.isAfter(seen)) seen = advanced;
    }
    _cache.latestSeenAt = seen;
  }

  /// Two Studio windows share one `licence.json` and one stored key (spec 034
  /// edge case). Before a check, an activation, a trial or a release, adopt
  /// what the other window wrote: its machine ID (a computer is registered
  /// once, never twice), and its key change when it activated or removed one.
  Future<void> _syncFromDisk() async {
    final file = cacheFile;
    if (file == null) return;
    final LicenceCache disk;
    try {
      disk = LicenceCache.fromJson(jsonDecode(await file.readAsString()));
    } on Object {
      return; // no file yet, or unreadable: keep what we have
    }
    if (disk.machineId != null) _cache.machineId = disk.machineId;
    if (disk.keyLast4 != _cache.keyLast4 ||
        disk.providerId != _cache.providerId) {
      // The other window changed the key: take its record and re-read the key.
      _cache
        ..providerId = disk.providerId
        ..keyLast4 = disk.keyLast4
        ..last = disk.last
        ..lastSuccessAt = disk.lastSuccessAt
        ..lastFailureAt = disk.lastFailureAt
        ..fallback = disk.fallback;
      if (!config.off && !_sessionOnly) {
        final stored = await keyStore.read();
        if (stored != _key) {
          final old = _key;
          _key = stored;
          if (old != null) SecretRedactor.unregisterProcessSecret(old);
          if (stored != null) SecretRedactor.registerProcessSecret(stored);
        }
        _keyLost = _key == null && _cache.keyLast4 != null;
      }
    } else if ((disk.lastSuccessAt ??
            DateTime.fromMillisecondsSinceEpoch(0, isUtc: true))
        .isAfter(
          _cache.lastSuccessAt ??
              DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
        )) {
      _cache
        ..last = disk.last
        ..lastSuccessAt = disk.lastSuccessAt;
    }
    final seen = disk.latestSeenAt;
    if (seen != null &&
        (_cache.latestSeenAt == null || seen.isAfter(_cache.latestSeenAt!))) {
      _cache.latestSeenAt = seen;
    }
    _tick();
  }

  /// This computer's ID for a request. Reads the file first; a new ID is
  /// written before it is ever sent, then re-read so two windows that start
  /// at once settle on the one that is in the file.
  Future<String> _machineIdForRequest() async {
    await _syncFromDisk();
    if (_cache.machineId == null) {
      _cache.machineId = _newMachineId();
      await _save();
      await _syncFromDisk();
    }
    return _cache.machineId!;
  }

  /// The same stable, already-hashed ID used by account licensing.
  Future<String> machineIdForQuota() => _machineIdForRequest();

  static String _randomMachineId() {
    final hashed = hashedOsMachineId();
    if (hashed != null) return hashed;
    final random = Random.secure();
    return [
      for (var i = 0; i < 16; i++)
        random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ].join();
  }

  void _noticeIfLowered(EffectiveLicence before) {
    int rank(Tier tier) => switch (tier) {
      Tier.free => 0,
      Tier.pro => 1,
      Tier.trial || Tier.team => 2,
    };
    final after = effective;
    if (rank(after.tier) < rank(before.tier)) {
      _notice =
          'Your licence changed, so some actions are paused. Running tasks '
          'finish normally.';
    }
  }

  /// "In use on another PC" with the move offer or the 30-day rule (spec 040).
  String _inUseLine(MoveOffer offer) {
    final other = offer.inUse.where((pc) => !pc.thisPc).firstOrNull;
    final details = [
      if (other != null && (other.name ?? '').isNotEmpty) other.name!,
      if (other?.lastSeen != null) 'last seen ${day(other!.lastSeen!)}',
    ].join(', ');
    final where = details.isEmpty ? 'another PC' : 'another PC ($details)';
    final what = offer.fromAccount ? 'This account' : 'This key';
    if (offer.canMove) return '$what is in use on $where. Move it to this PC?';
    final when = offer.moveAvailableAt;
    final rule = when == null
        ? 'It cannot be moved right now.'
        : 'You can move it again on ${day(when)}.';
    return '$what is in use on $where. $rule To move it sooner, contact support.';
  }

  String _activeLine(LicenceResult result) {
    final ends = result.endsAt == null ? '' : ' until ${day(result.endsAt!)}';
    return result.status == LicenceStatus.trialing
        ? 'Trial active$ends. Everything is unlocked.'
        : 'Pro active$ends.';
  }

  String _refusal(LicenceResult result) => switch (result.status) {
    LicenceStatus.limitReached when result.offer != null => _inUseLine(
      result.offer!,
    ),
    LicenceStatus.suspended => 'This key is paused. Contact support.',
    LicenceStatus.limitReached =>
      'This key is already in use on '
          '${result.activationsAllowed ?? 'all'} machines, its limit. Release '
          'it on another machine (Settings, Licence, "Deactivate this '
          'machine"), or contact support.',
    LicenceStatus.expired =>
      'This key has expired. Buy a pass to get a new key.',
    LicenceStatus.revoked =>
      'This key was revoked, for example after a refund.',
    LicenceStatus.invalid =>
      'This key is not valid. Check that it was copied in full.',
    _ => 'This key cannot be activated.',
  };

  void _say(String text, {bool error = false, bool notify = true}) {
    _message = LicenceMessage(
      SecretRedactor(const []).redact(text),
      error: error,
    );
    if (notify) notifyListeners();
  }

  Future<void> _save() async {
    final file = cacheFile;
    if (file == null) return;
    try {
      await file.parent.create(recursive: true);
      await file.writeAsString(
        const JsonEncoder.withIndent('  ').convert(_cache.toJson()),
      );
    } on FileSystemException {
      // The cache is a convenience; the next check rebuilds it.
    }
  }
}

/// `2026-11-09` for a UTC date.
String day(DateTime date) => date.toUtc().toIso8601String().substring(0, 10);
