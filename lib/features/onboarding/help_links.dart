import '../../src/product.dart';
import '../../src/state/requirements.dart';

/// Stable published setup anchors. No local state or diagnostic data is sent.
String requirementHelpAnchor(RequirementId id) => switch (id) {
  RequirementId.engine => 'install-engine',
  RequirementId.hostTools => 'prepare-host-tools',
  RequirementId.flutterSdk => 'review-requirements',
  RequirementId.xcodeSdk => 'import-apple-sdk',
  RequirementId.teamKey => 'configure-signing',
  RequirementId.iphone => 'connect-iphone',
  RequirementId.project => 'open-project',
};

String? requirementHelpUrl(RequirementId id, {String? baseUrl}) {
  final base = (baseUrl ?? documentationBaseUrl).trim();
  final uri = Uri.tryParse(base);
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      (uri.path.isNotEmpty && uri.path != '/') ||
      uri.hasQuery ||
      uri.hasFragment) {
    return null;
  }
  return '${base.replaceFirst(RegExp(r'/+$'), '')}/en/docs/setup/#${requirementHelpAnchor(id)}';
}
