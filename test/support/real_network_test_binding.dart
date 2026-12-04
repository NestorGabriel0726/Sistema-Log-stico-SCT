import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The isolated CI stack needs actual HTTP, not the widget-test 400 stub.
/// Only preferences are in memory; the SDK, HTTP and WebSockets are real.
class _RealNetworkBinding extends AutomatedTestWidgetsFlutterBinding {
  @override
  bool get overrideHttpClient => false;
}

void initializeRealNetworkTestBinding() {
  _RealNetworkBinding();
  SharedPreferences.setMockInitialValues({});
}
