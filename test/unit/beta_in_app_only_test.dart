import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/core/config/beta_in_app_only.dart';

void main() {
  test('Beta in-app-only suspends Push controller construction', () {
    expect(BetaInAppOnly.pushSuspended, isTrue);
  });
}
