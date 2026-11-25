import 'package:flutter_test/flutter_test.dart';
import 'package:idrici_ai/methods/method_discovery.dart';

void main() {
  const discovery = MethodDiscovery();
  test('rejects empty gap id', () async {
    await expectLater(discovery.discover(gapId: ' '), throwsArgumentError);
  });
  test('returns only documented suggestions for a known gap', () async {
    final result = await discovery.discover(gapId: 'release-publishing');
    expect(result.gapId, 'release-publishing');
    expect(result.suggestions.every((e) => e.kind.name == 'suggested'), isTrue);
    expect(result.reason, isNotEmpty);
  });
  test('unknown gap does not invent an algorithm', () async {
    final result = await discovery.discover(gapId: 'not-in-catalog');
    expect(result.suggestions, isEmpty);
  });
}
