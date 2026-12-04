import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/data/device_revocation_journal.dart';
import 'package:transport_logistics/domain/repositories/device_proof_repository.dart';
import 'package:transport_logistics/domain/repositories/notification_devices_repository.dart';

void main() {
  test('R3.6-B proof repository passes exact fences and challenge ID', () async {
    final calls = <String>[];
    final repo = DeviceProofRepository(environmentId: 'env', checkScope: () {},
      rpc: (name, p) async {
        calls.add(name);
        expect(p['p_congregation_id'], 'env');
        switch (name) {
          case 'select_secure_notification_device_context':
            expect(p['p_generation'], 0);
            return {'device_id':'d','generation':1,'revision':0,'active':false};
          case 'set_notification_device_consent': return 1;
          case 'begin_notification_device_proof': return 'challenge';
          case 'complete_notification_device_proof':
            expect(p['p_challenge_id'], 'challenge');
            return 2;
        }
        throw StateError('unexpected');
      });
    final context = await repo.select(generation:0, revision:0);
    expect(await repo.consent(context,true),1);
    final challenge = await repo.begin(generation:1,revision:1,
      platform:NotificationDevicePlatform.android,token:'synthetic-endpoint-token');
    expect(challenge,'challenge');
    expect(await repo.complete(generation:1,revision:1,challengeId:challenge,nonce:'synthetic-nonce'),2);
    expect(calls.length,4);
  });
  test('R3.6-B late response and concurrent call denied', () async {
    final pending=Completer<Object?>();
    final repo=DeviceProofRepository(environmentId:'env',checkScope:(){},rpc:(_,__)=>pending.future);
    final first=expectLater(repo.status(),throwsStateError);
    await expectLater(repo.status(),throwsStateError);
    repo.retire();
    pending.complete({'generation':1,'revision':0});
    await first;
    await expectLater(repo.status(),throwsStateError);
  });
  test('R3.6-B offline retirement persists only opaque session ID', () async {
    final keys=<String>{};
    DeviceRevocationJournal build()=>DeviceRevocationJournal(read:(k)async=>keys.contains(k),write:(k)async{keys.add(k);});
    const a=('user','e3600000-0000-4000-8000-000000000005');
    const b=('user','e3600000-0000-4000-8000-000000000006');
    final journal=build();
    await journal.retire(a);
    expect(await build().isRetired(a),isTrue);
    expect(await build().isRetired(b),isFalse);
    expect(keys.single,'sct_device_retired_e3600000-0000-4000-8000-000000000005');
    expect(DeviceRevocationJournal.keyForStamp(('user','jwt-secret')),isNull);
    final unavailable=DeviceRevocationJournal(read:(_)async=>throw StateError('offline'),write:(_)async=>throw StateError('offline'));
    expect(await unavailable.isRetired(b),isTrue);
    await unavailable.retire(b);
    expect(await unavailable.isRetired(b,failClosed:false),isTrue);
  });
}
