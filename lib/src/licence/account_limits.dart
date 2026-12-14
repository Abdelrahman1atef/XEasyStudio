/// The App Store Connect accounts Studio may switch between on a plan
/// and shown with "Use" disabled.
library;

/// The accounts within [limit]: the one in use first, then the most
Set<T> switchableAccounts<T extends Object>(
  List<T> accounts, {
  required int? limit,
  required bool Function(T account) inUse,
  DateTime? Function(T account)? lastUsed,
}) {
  if (limit == null) return accounts.toSet();
  final allowed = <T>{...accounts.where(inUse).take(1)};
  final epoch = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
  DateTime used(T a) => lastUsed?.call(a) ?? epoch;
  final byRecent = [...accounts]..sort((a, b) => used(b).compareTo(used(a)));
  for (final account in byRecent) {
    if (allowed.length >= limit) break;
    allowed.add(account);
  }
  return allowed;
}
String accountLimitReason(int limit) => limit <= 1
    ? 'Free switches between 1 account. Pro allows 2; the trial and Team '
          'allow any number.'
    : 'Pro switches between $limit accounts. The trial and Team allow any '
          'number.';
