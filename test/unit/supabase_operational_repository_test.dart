import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:transport_logistics/data/repositories/supabase_allocations_repository.dart';
import 'package:transport_logistics/domain/models.dart';

class _RpcInvocation {
  final String fn;
  final Map<String, dynamic>? params;

  const _RpcInvocation(this.fn, this.params);
}

class _FakePostgrestFilterBuilder<T> implements PostgrestFilterBuilder<T> {
  final Future<T> _future;

  _FakePostgrestFilterBuilder(this._future);

  @override
  Future<R> then<R>(
    FutureOr<R> Function(T value) onValue, {
    Function? onError,
  }) => _future.then(onValue, onError: onError);

  @override
  Future<T> catchError(Function onError, {bool Function(Object error)? test}) =>
      _future.catchError(onError, test: test);

  @override
  Future<T> whenComplete(FutureOr<void> Function() action) =>
      _future.whenComplete(action);

  @override
  Stream<T> asStream() => _future.asStream();

  @override
  Future<T> timeout(Duration timeLimit, {FutureOr<T> Function()? onTimeout}) =>
      _future.timeout(timeLimit, onTimeout: onTimeout);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSupabaseClient implements SupabaseClient {
  final Future<dynamic> Function(String fn, Map<String, dynamic>? params) onRpc;
  final List<_RpcInvocation> calls = [];

  _FakeSupabaseClient({required this.onRpc});

  @override
  PostgrestFilterBuilder<T> rpc<T>(
    String fn, {
    Map<String, dynamic>? params,
    dynamic get = false,
  }) {
    calls.add(_RpcInvocation(fn, params));
    return _FakePostgrestFilterBuilder<T>(
      onRpc(fn, params).then((value) => value as T),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('remote allocation uses authenticated wrapper and rejects unpaid', () async {
    final client = _FakeSupabaseClient(onRpc:(fn,params) async {
      throw const PostgrestException(message:'FINANCIAL_COVERAGE_PENDING',code:'P0001');
    });
    final repo = SupabaseAllocationsRepository(client);
    final result = await repo.allocate(passengerId:'pax',vehicleId:'bus',dayId:'day',stopId:'stop');
    expect(result.ok,isFalse);
    expect(result.errorCode,'FINANCIAL_COVERAGE_PENDING');
    expect(client.calls.single.fn,'allocate_passenger_for_day');
    expect(client.calls.single.params,{'p_passenger_id':'pax','p_event_day_id':'day','p_vehicle_id':'bus','p_stop_id':'stop'});
  });
  test('group operations require confirmation and validate count',() async {
    final client = _FakeSupabaseClient(onRpc:(fn,params) async=>{'success':true,'count':2,'allocation_ids':['a2','b2']});
    final repo = SupabaseAllocationsRepository(client);
    expect((await repo.relocateGroup(allocationIds:['a','b'],targetVehicleId:'bus')).needsConfirm,isTrue);
    expect(client.calls,isEmpty);
    expect((await repo.relocateGroup(allocationIds:['a','b'],targetVehicleId:'bus',confirmed:true)).ok,isTrue);
    expect(client.calls.single.fn,'relocate_travel_group');
    expect(client.calls.single.params?['p_allocation_ids'],['a','b']);
    expect((await repo.markDesistedGroup(allocationIds:['a'],confirmed:true)).ok,isFalse);
  });
  test('substitution needs a registered ID and no silent success',() async {
    final client = _FakeSupabaseClient(onRpc:(fn,params) async=>{'success':true,'replaced_allocation_id':'wrong'});
    final repo = SupabaseAllocationsRepository(client);
    expect((await repo.markDesisted(allocationId:'a',substitute:const PassengerDraft(name:'New',dayIds:['day']))).ok,isFalse);
    expect(client.calls,isEmpty);
    expect((await repo.markDesisted(allocationId:'a',substitute:const PassengerDraft(id:'pax',name:'Registered',dayIds:['day']))).ok,isFalse);
    expect(client.calls.single.fn,'substitute_allocated_passenger');
    expect(client.calls.single.params?['p_substitute_passenger_id'],'pax');
  });
  test('stop and desist reject malformed confirmation',() async {
    final client = _FakeSupabaseClient(onRpc:(_,_) async=>null);
    final repo = SupabaseAllocationsRepository(client);
    expect((await repo.updateAllocationStop(allocationId:'a',stopId:null)).ok,isFalse);
    expect((await repo.markDesisted(allocationId:'a')).ok,isFalse);
  });
}
