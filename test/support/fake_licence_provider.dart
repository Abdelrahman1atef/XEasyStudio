import 'package:xeasy_studio/src/licence/licence_models.dart';
import 'package:xeasy_studio/src/licence/licence_provider.dart';

/// A licence provider driven by a key table, for tests (spec 034 US2).
class FakeLicenceProvider implements LicenceProvider {
  FakeLicenceProvider({Map<String, LicenceResult>? keys}) : keys = keys ?? {};

  /// What validate answers for each key; unknown keys are invalid.
  final Map<String, LicenceResult> keys;

  /// When false, every call is unreachable.
  bool reachable = true;

  /// When false, deactivate is unreachable even if [reachable].
  bool deactivateReachable = true;

  /// The trial endpoint's answer.
  TrialReply trialReply = const TrialReply(started: true);

  /// Every call: the operation and the fields it carried.
  final calls = <({String op, Map<String, String> fields})>[];

  @override
  String get id => 'local';

  ProviderReply<LicenceResult> _answer(String key) {
    if (!reachable) return const Unreachable('offline');
    return Answered(
      keys[key] ?? const LicenceResult(status: LicenceStatus.invalid),
    );
  }

  @override
  Future<ProviderReply<LicenceResult>> activate({
    required String key,
    required String machineId,
  }) async {
    calls.add((op: 'activate', fields: {'key': key, 'machineId': machineId}));
    return _answer(key);
  }

  @override
  Future<ProviderReply<LicenceResult>> validate({
    required String key,
    required String machineId,
  }) async {
    calls.add((op: 'validate', fields: {'key': key, 'machineId': machineId}));
    return _answer(key);
  }

  @override
  Future<ProviderReply<bool>> deactivate({
    required String key,
    required String machineId,
  }) async {
    calls.add((op: 'deactivate', fields: {'key': key, 'machineId': machineId}));
    if (!reachable || !deactivateReachable) {
      return const Unreachable('offline');
    }
    return const Answered(true);
  }

  @override
  Future<ProviderReply<TrialReply>> startTrial({
    required String email,
    required String machineId,
  }) async {
    calls.add((op: 'trial', fields: {'email': email, 'machineId': machineId}));
    if (!reachable) return const Unreachable('offline');
    return Answered(trialReply);
  }
}
