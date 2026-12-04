import 'dart:js_interop';

@JS('sctRequestSimulatedWakeup')
external JSPromise<JSBoolean> _requestWakeup();

Future<bool> requestSimulatedWebWakeup() async {
  try { return (await _requestWakeup().toDart).toDart; }
  catch (_) { return false; }
}
