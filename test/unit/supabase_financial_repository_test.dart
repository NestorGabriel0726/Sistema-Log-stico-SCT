import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:transport_logistics/data/repositories/supabase_passages_repository.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/data/repositories/supabase_mappers.dart';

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
  const spec = PaymentAllocationSpec(passengerId: 'pax', dayId: 'day', amountCents: 5000);

  test('maps active and voided records separately and preserves civil snapshots', () {
    Map<String, dynamic> payment(String id, String status, bool known, List<Map<String, dynamic>> allocations) => {
      'id': id, 'status': status, 'allocations_known': known,
      'amount_cents': 5000, 'payment_method': 'PIX',
      'payment_date': '2026-12-04', 'payer_name_snapshot': 'Pagador',
      'payment_allocations': allocations,
      if (status == 'VOIDED') 'voided_at': '2026-12-04T03:00:00Z',
      if (status == 'VOIDED') 'void_reason': 'Correção',
    };
    final allocation = <String, dynamic>{
      'amount_cents': 5000,
      'passenger_name_snapshot': 'Passageiro',
      'event_date_snapshot': '2026-12-05',
      'passenger_days': {'event_passenger_id': 'pax', 'event_day_id': 'day'},
    };
    final group = passageFromRow({
      'id': 'passage', 'event_id': 'event', 'buyer_name_snapshot': 'Buyer',
      'created_at': '2026-12-04T03:00:00Z', 'registration_date': '2026-12-03',
      'passage_passengers': [{'event_passenger_id': 'pax'}],
      'payments': [
        payment('active', 'ACTIVE', true, [allocation]),
        payment('legacy', 'ACTIVE', false, []),
        payment('empty', 'ACTIVE', true, []),
        payment('voided', 'VOIDED', true, [allocation]),
      ],
    });
    expect(group.paidCents, 15000);
    expect(group.registrationDate?.value, '2026-12-03');
    expect(group.paymentRecords[0].paymentDate?.value, '2026-12-04');
    expect(group.paymentRecords[0].payerNameSnapshot, 'Pagador');
    expect(group.paymentRecords[1].allocations, isNull);
    expect(group.paymentRecords[2].allocations, isEmpty);
    expect(group.voidedPaymentRecords.single.voidReason, 'Correção');
    expect(PaymentAllocationTotals.byPassengerDay(group.paymentRecords), {'pax|day': 5000});
    final restored = PassageGroup.fromJson(group.toJson());
    expect(restored.voidedPaymentRecords.single.id, 'voided');
    expect(restored.paidCents, 15000);
    expect(() => paymentRecordFromRow(payment('bad', 'ACTIVE', true, [
      {...allocation, 'passenger_days': null},
    ])), throwsFormatException);
  });

  test('register payment transmits explicit day and civil metadata', () async {
    final client = _FakeSupabaseClient(onRpc: (fn, params) async => {
      'success': true, 'payment_id': 'payment', 'allocations_known': true,
      'allocations_count': 1,
    });
    final repo = SupabasePassagesRepository(client);
    final result = await repo.addPayment(
      passageId: 'passage', extraCents: 5000, method: PaymentMethod.pix,
      paymentDate: CivilDate.parse('2026-12-04'), payerNameSnapshot: 'Pagador',
      paymentAllocations: [spec],
    );
    expect(result.ok, isTrue);
    expect(client.calls.single.fn, 'record_payment');
    expect(client.calls.single.params?['p_payment_date'], '2026-12-04');
    expect(client.calls.single.params?['p_payer_name_snapshot'], 'Pagador');
    expect(client.calls.single.params?['p_allocations_known'], true);
    expect(client.calls.single.params?['p_allocations'], [
      {'passenger_id': 'pax', 'event_day_id': 'day', 'amount_cents': 5000},
    ]);
  });

  test('invalid allocations and unsupported attachments never mutate', () async {
    final client = _FakeSupabaseClient(onRpc: (_, _) async => null);
    final repo = SupabasePassagesRepository(client);
    expect((await repo.addPayment(passageId: 'passage', extraCents: 5000,
      method: PaymentMethod.pix, paymentAllocations: [spec, spec])).ok, isFalse);
    expect((await repo.addPayment(passageId: 'passage', extraCents: 5000,
      method: PaymentMethod.pix, receiptPath: 'local.pdf')).ok, isFalse);
    expect(client.calls, isEmpty);
  });

  test('create maps draft index and preserves dates and explicit empty lists', () async {
    final client = _FakeSupabaseClient(onRpc: (_, _) async => {'success': true, 'passage_id': 'passage'});
    final repo = SupabasePassagesRepository(client);
    final result = await repo.createPassage(
      eventId: 'event', buyerName: 'Buyer', paidCents: 5000, method: PaymentMethod.pix,
      passengers: const [
        PassengerDraft(name: 'A', dayIds: ['day']),
        PassengerDraft(name: 'B', dayIds: ['day']),
      ],
      registrationDate: CivilDate.parse('2026-12-03'),
      paymentDate: CivilDate.parse('2026-12-04'),
      payerNameSnapshot: 'Buyer',
      paymentAllocations: const [PaymentAllocationSpec(passengerDraftIndex: 1, dayId: 'day', amountCents: 5000)],
    );
    expect(result.ok, isTrue);
    expect(client.calls.single.fn, 'create_passage_group_detailed');
    final params = client.calls.single.params!;
    expect(params['p_registration_date'], '2026-12-03');
    expect(params['p_payment_date'], '2026-12-04');
    final drafts = params['p_passengers'] as List;
    expect(drafts[0]['allocations'], isEmpty);
    expect(drafts[1]['allocations'], [{'event_day_id': 'day', 'amount_cents': 5000}]);
  });

  test('reconciliation and void require confirmed matching responses', () async {
    final client = _FakeSupabaseClient(onRpc: (fn, params) async => {
      'success': true, 'payment_id': fn == 'void_payment' ? 'wrong' : 'payment',
      'allocations_known': true, 'allocations_count': 1, 'status': 'VOIDED',
    });
    final repo = SupabasePassagesRepository(client);
    expect((await repo.reconcilePaymentAllocations(paymentId: 'payment', paymentAllocations: [spec])).ok, isTrue);
    expect((await repo.voidPayment(paymentId: 'payment', reason: 'Correction')).ok, isFalse);
    expect(client.calls.map((c) => c.fn), ['reconcile_payment_allocations', 'void_payment']);
    expect((await repo.voidPayment(paymentId: 'payment', reason: ' ')).ok, isFalse);
    expect(client.calls, hasLength(2));
  });

  test('R4.2B-4 unscoped financial list and watch fail before remote reads', () async {
    final client = _FakeSupabaseClient(onRpc: (_, _) async => null);
    for (final repo in [
      SupabasePassagesRepository(client),
      SupabasePassagesRepository(client, readScope: () => null),
    ]) {
      await expectLater(repo.listPassages('event'), throwsStateError);
      await expectLater(repo.getPassage('passage'), throwsStateError);
      await expectLater(repo.watchPassages('event'), emitsError(isA<StateError>()));
    }
    expect(client.calls, isEmpty);
  });
}
