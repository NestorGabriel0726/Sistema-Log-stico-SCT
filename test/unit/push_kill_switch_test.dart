import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/features/notifications/push_kill_switch.dart';

void main() {
  test('I11: default kill switch is OFF and never enables real HTTP', () {
    expect(kDefaultPushKillSwitch.serverArmed, isFalse);
    expect(kDefaultPushKillSwitch.clientWantEnabled, isFalse);
    expect(kDefaultPushKillSwitch.allowsLocalPilotStart, isFalse);
    expect(kDefaultPushKillSwitch.allowsRealHttp, isFalse);
    expect(kDefaultPushKillSwitch.allowsProductionAttestation, isFalse);
    expect(kDefaultPushKillSwitch.allowsFlutterOverride, isFalse);
  });

  test('I11: client preference alone cannot arm pilot start', () {
    const armedLocally = PushKillSwitch(clientWantEnabled: true);
    expect(armedLocally.allowsLocalPilotStart, isFalse);
    expect(armedLocally.allowsRealHttp, isFalse);
  });

  test('I11: server armed + client consent allows local pilot only', () {
    const both = PushKillSwitch(serverArmed: true, clientWantEnabled: true);
    expect(both.allowsLocalPilotStart, isTrue);
    expect(both.allowsRealHttp, isFalse);
    expect(both.allowsProductionAttestation, isFalse);
  });
}
