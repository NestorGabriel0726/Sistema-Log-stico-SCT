import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/data/repositories/supabase_realtime.dart';

void main() {
  test('first read, queued refresh, recovery after error and cancellation', () async {
    final signals = StreamController<void>();
    final requests = <Completer<int>>[];
    final values = <int>[];
    final errors = <Object>[];
    final stream = watchRemoteSnapshots<int>(
      signals: () => signals.stream,
      interval: const Duration(days: 1),
      load: () {
        final request = Completer<int>();
        requests.add(request);
        return request.future;
      },
    );
    final sub = stream.listen(values.add, onError: (Object e) => errors.add(e));
    Future<void> flush() => Future<void>.delayed(Duration.zero);
    await flush();
    expect(requests.length, 1);
    signals.add(null);
    signals.add(null);
    await flush();
    expect(requests.length, 1);
    requests[0].complete(10);
    await flush();
    expect(values, [10]);
    expect(requests.length, 2);
    requests[1].completeError(StateError('connection lost'));
    await flush();
    expect(errors, hasLength(1));
    signals.add(null);
    await flush();
    expect(requests.length, 3);
    requests[2].complete(12);
    await flush();
    expect(values, [10, 12]);
    signals.add(null);
    await flush();
    await sub.cancel();
    requests[3].complete(13);
    await flush();
    expect(values, [10, 12]);
    await signals.close();
  });
}
