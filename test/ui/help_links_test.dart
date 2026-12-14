import 'package:flutter_test/flutter_test.dart';
import 'package:xeasy_studio/features/onboarding/help_links.dart';
import 'package:xeasy_studio/src/state/requirements.dart';

void main() {
  test('requirement help links use only published setup anchors', () {
    final anchors = <String>{};
    for (final id in RequirementId.values) {
      final anchor = requirementHelpAnchor(id);
      expect(anchors.add(anchor), isTrue);
      expect(
        requirementHelpUrl(id, baseUrl: 'https://docs.example.org/'),
        'https://docs.example.org/en/docs/setup/#$anchor',
      );
    }
  });

  test('the live guide by default; an empty or unsafe base opens nothing', () {
    // spec 045: the public site and its setup guide are live.
    expect(requirementHelpUrl(RequirementId.engine), startsWith('https://'));
    expect(requirementHelpUrl(RequirementId.engine, baseUrl: ''), isNull);
    expect(requirementHelpUrl(RequirementId.engine, baseUrl: 'http://docs.example.org'), isNull);
    expect(requirementHelpUrl(RequirementId.engine, baseUrl: 'https://docs.example.org/?token=secret'), isNull);
  });
}
