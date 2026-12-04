import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:transport_logistics/core/config/auth_mode.dart';
import 'package:transport_logistics/core/config/backend_mode.dart';
import 'package:transport_logistics/data/authorization_providers.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/data/repositories/supabase_events_repository.dart';
import 'package:transport_logistics/domain/authorization/authorization_hydration.dart';
import 'package:transport_logistics/domain/authorization/authorization_models.dart';
import 'package:transport_logistics/domain/models.dart';

class _RpcCall {
  final String fn;
  final Map<String, dynamic>? params;

  const _RpcCall(this.fn, this.params);
}

class _FakePostgrestFilterBuilder extends Fake
    implements PostgrestFilterBuilder<dynamic> {
  final Future<dynamic> _future;

  _FakePostgrestFilterBuilder(this._future);

  @override
  Future<U> then<U>(
    FutureOr<U> Function(dynamic value) onValue, {
    Function? onError,
  }) {
    return _future.then(onValue, onError: onError);
  }

  @override
  Future<dynamic> catchError(
    Function onError, {
    bool Function(Object error)? test,
  }) {
    return _future.catchError(onError, test: test);
  }

  @override
  Future<dynamic> whenComplete(FutureOr<void> Function() action) {
    return _future.whenComplete(action);
  }

  @override
  Future<dynamic> timeout(
    Duration timeLimit, {
    FutureOr<dynamic> Function()? onTimeout,
  }) {
    return _future.timeout(timeLimit, onTimeout: onTimeout);
  }

  @override
  Stream<dynamic> asStream() => _future.asStream();
}

class _FakeSupabaseClient extends Fake implements SupabaseClient {
  final Future<dynamic> Function(String fn, Map<String, dynamic>? params) onRpc;
  final List<_RpcCall> rpcCalls = <_RpcCall>[];
  final List<String> fromCalls = <String>[];

  _FakeSupabaseClient({required this.onRpc});

  @override
  PostgrestFilterBuilder<T> rpc<T>(
    String fn, {
    Map<String, dynamic>? params,
    dynamic get = false,
  }) {
    rpcCalls.add(_RpcCall(fn, params == null ? null : Map.of(params)));
    return _FakePostgrestFilterBuilder(onRpc(fn, params))
        as PostgrestFilterBuilder<T>;
  }

  @override
  SupabaseQueryBuilder from(String table) {
    fromCalls.add(table);
    throw StateError('Tabela "$table" não deve ser acessada diretamente.');
  }
}

class _FixedHydrationNotifier extends AuthorizationHydrationNotifier {
  final AuthorizationSnapshot _snapshot;

  _FixedHydrationNotifier(this._snapshot);

  @override
  AuthorizationSnapshot build() => _snapshot;

  @override
  Future<void> refresh() async {}
}

void main() {
  test('remote checkin patch sends only the requested flag and confirms the server response',() async {
    final client=_FakeSupabaseClient(onRpc:(_,__) async=>{
      'success':true,'event_id':'event','captain_checkin_enabled':false,'helper_checkin_enabled':true,
    });
    final repo=SupabaseEventsRepository(client);
    final result=await repo.patchCheckinSettings(eventId:'event',helper:true);
    expect(result.ok,isTrue);
    expect(client.rpcCalls.single.fn,'patch_event_checkin_settings');
    expect(client.rpcCalls.single.params,{
      'p_event_id':'event','p_captain_checkin_enabled':null,'p_helper_checkin_enabled':true,
    });
    expect(client.fromCalls,isEmpty);
    expect((await repo.patchCheckinSettings(eventId:'event',captain:true)).ok,isFalse);
  });
  const createdEventId = '11111111-1111-4111-8111-111111111111';

  group('SupabaseEventsRepository — createEvent e updateEvent', () {
    test(
      'createEvent chama exclusivamente create_transport_event e valida retorno',
      () async {
        final client = _FakeSupabaseClient(
          onRpc: (fn, params) async => {
            'success': true,
            'event_id': createdEventId,
          },
        );
        final repo = SupabaseEventsRepository(client);
        final passageDl = DateTime(2026, 9, 10, 18, 0);
        final preDl = DateTime(2026, 9, 12, 18, 0);
        final finalDl = DateTime(2026, 9, 15, 18, 0);

        final res = await repo.createEvent(
          theme: '  Congresso Remoto C1  ',
          kind: EventKind.regionalConvention,
          start: DateTime(2026, 10, 10),
          end: DateTime(2026, 10, 12),
          dailyFareCents: 4500,
          minimumPayingAge: 5,
          passageDeadline: passageDl,
          preliminaryListDeadline: preDl,
          finalListDeadline: finalDl,
        );

        expect(res.ok, isTrue);
        expect(res.message, createdEventId);
        expect(client.fromCalls, isEmpty);
        expect(client.rpcCalls, hasLength(1));
        expect(client.rpcCalls.single.fn, 'create_transport_event');
        expect(client.rpcCalls.single.params, {
          'p_theme': 'Congresso Remoto C1',
          'p_type': 'REGIONAL_CONVENTION',
          'p_start_date': '2026-10-10',
          'p_end_date': '2026-10-12',
          'p_daily_fare_cents': 4500,
          'p_minimum_paying_age': 5,
          'p_passage_deadline': passageDl.toIso8601String(),
          'p_preliminary_list_deadline': preDl.toIso8601String(),
          'p_final_list_deadline': finalDl.toIso8601String(),
        });
      },
    );

    test(
      'createEvent rejeita entradas inválidas e respostas nulas ou malformadas',
      () async {
        final client = _FakeSupabaseClient(onRpc: (_, __) async => null);
        final repo = SupabaseEventsRepository(client);

        final emptyTheme = await repo.createEvent(
          theme: '   ',
          kind: EventKind.other,
          start: DateTime(2026, 10, 10),
          end: DateTime(2026, 10, 11),
          dailyFareCents: 3000,
        );
        expect(emptyTheme.ok, isFalse);
        expect(client.rpcCalls, isEmpty);

        final badDates = await repo.createEvent(
          theme: 'Teste',
          kind: EventKind.other,
          start: DateTime(2026, 10, 12),
          end: DateTime(2026, 10, 10),
          dailyFareCents: 3000,
        );
        expect(badDates.ok, isFalse);
        expect(client.rpcCalls, isEmpty);

        for (final badPayload in <dynamic>[
          null,
          'ok',
          {'success': false, 'event_id': createdEventId},
          {'success': true},
          {'success': true, 'event_id': '   '},
        ]) {
          final c = _FakeSupabaseClient(onRpc: (_, __) async => badPayload);
          final r = SupabaseEventsRepository(c);
          final res = await r.createEvent(
            theme: 'Congresso',
            kind: EventKind.circuitAssembly,
            start: DateTime(2026, 10, 10),
            end: DateTime(2026, 10, 10),
            dailyFareCents: 2000,
          );
          expect(res.ok, isFalse, reason: 'payload=$badPayload');
        }
      },
    );

    test(
      'updateEvent chama exclusivamente update_transport_event preservando campos não editados',
      () async {
        final client = _FakeSupabaseClient(
          onRpc: (_, __) async => {'success': true},
        );
        final repo = SupabaseEventsRepository(client);
        final event = TransportEvent(
          id: createdEventId,
          theme: 'Tema Atualizado',
          kind: EventKind.circuitAssembly,
          lifecycle: EventLifecycle.inProgress,
          startDate: DateTime(2026, 11, 1),
          endDate: DateTime(2026, 11, 2),
          dailyFareCents: 6000,
          minimumPayingAge: 7,
          captainCheckinEnabled: false,
          helperCheckinEnabled: true,
        );

        final res = await repo.updateEvent(event);

        expect(res.ok, isTrue);
        expect(client.fromCalls, isEmpty);
        expect(client.rpcCalls, hasLength(1));
        expect(client.rpcCalls.single.fn, 'update_transport_event');
        expect(client.rpcCalls.single.params, {
          'p_event_id': createdEventId,
          'p_theme': 'Tema Atualizado',
          'p_type': 'CIRCUIT_ASSEMBLY',
          'p_start_date': '2026-11-01',
          'p_end_date': '2026-11-02',
          'p_daily_fare_cents': 6000,
          'p_minimum_paying_age': 7,
          'p_passage_deadline': null,
          'p_preliminary_list_deadline': null,
          'p_final_list_deadline': null,
          'p_captain_checkin_enabled': false,
          'p_helper_checkin_enabled': true,
          'p_status': 'IN_PROGRESS',
        });
      },
    );

    test(
      'updateEvent rejeita resposta inválida e mapeia códigos de erro das RPCs',
      () async {
        final badClient = _FakeSupabaseClient(
          onRpc: (_, __) async => {'success': false},
        );
        final badRes = await SupabaseEventsRepository(badClient).updateEvent(
          TransportEvent(
            id: createdEventId,
            theme: 'Tema',
            kind: EventKind.other,
            lifecycle: EventLifecycle.open,
            startDate: DateTime(2026, 11, 1),
            endDate: DateTime(2026, 11, 2),
            dailyFareCents: 1000,
          ),
        );
        expect(badRes.ok, isFalse);

        final cases = <String, String>{
          'PERMISSION_DENIED': 'Sem permissão',
          'INVALID_EVENT_DATES': 'anterior ao início',
          'DAYS_HAVE_PASSENGERS_CANNOT_SHRINK_PERIOD': 'reduzir o período',
          'EVENT_NOT_FOUND': 'não encontrado',
          'MULTIPLE_CONGREGATIONS_SPECIFY_ONE': 'Mais de um ambiente ativo',
        };
        for (final entry in cases.entries) {
          final errClient = _FakeSupabaseClient(
            onRpc: (_, __) async =>
                throw PostgrestException(message: entry.key, code: 'P0001'),
          );
          final res = await SupabaseEventsRepository(errClient).createEvent(
            theme: 'Teste',
            kind: EventKind.other,
            start: DateTime(2026, 11, 1),
            end: DateTime(2026, 11, 2),
            dailyFareCents: 1000,
          );
          expect(res.ok, isFalse);
          expect(res.message, contains(entry.value));
        }
      },
    );
  });

  group('eventCreationAccessProvider — autorização fail-closed', () {
    test('Administrador remoto ativo recebe canCreateEvent = true', () {
      final store = LocalAppStore(applyOperationalSeed: false);
      final container = ProviderContainer(
        overrides: [
          localStoreProvider.overrideWith((ref) => store),
          backendModeProvider.overrideWith((ref) => BackendMode.supabase),
          authModeProvider.overrideWith((ref) => AuthMode.supabase),
          authorizationHydrationProvider.overrideWith(
            () => _FixedHydrationNotifier(
              const AuthorizationSnapshot(
                loadState: AuthorizationLoadState.ready,
                context: AuthorizationContext(
                  userId: 'admin-1',
                  congregationId: 'cong-1',
                  isEnvironmentAdmin: true,
                  isCongregationMember: true,
                  membershipActive: true,
                ),
              ),
            ),
          ),
        ],
      );
      addTearDown(container.dispose);

      final access = container.read(eventCreationAccessProvider);
      expect(access.isReady, isTrue);
      expect(access.isRemote, isTrue);
      expect(access.canCreateEvent, isTrue);
    });

    test(
      'Coordenador remoto não-admin recebe canCreateEvent = false mesmo com store.user coordenador',
      () async {
        SharedPreferences.setMockInitialValues({});
        final store = LocalAppStore(applyOperationalSeed: false);
        store.signIn(name: 'Coord Local', role: UserRole.coordinator);
        await store.flushPersist();

        final container = ProviderContainer(
          overrides: [
            localStoreProvider.overrideWith((ref) => store),
            backendModeProvider.overrideWith((ref) => BackendMode.supabase),
            authModeProvider.overrideWith((ref) => AuthMode.supabase),
            authorizationHydrationProvider.overrideWith(
              () => _FixedHydrationNotifier(
                const AuthorizationSnapshot(
                  loadState: AuthorizationLoadState.ready,
                  context: AuthorizationContext(
                    userId: 'coord-1',
                    congregationId: 'cong-1',
                    isEnvironmentAdmin: false,
                    isCongregationMember: true,
                    membershipActive: true,
                    assignments: [
                      AccessAssignment(
                        id: 'a1',
                        userId: 'coord-1',
                        congregationId: 'cong-1',
                        scopeKind: AssignmentScopeKind.specificEvent,
                        eventIds: [createdEventId],
                        role: EventAccessRole.coordinator,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
        addTearDown(container.dispose);

        final access = container.read(eventCreationAccessProvider);
        expect(access.isReady, isTrue);
        expect(access.canCreateEvent, isFalse);
      },
    );

    test(
      'loading, error, idle e BackendMode.supabase sem AuthMode.supabase falham fechados',
      () async {
        SharedPreferences.setMockInitialValues({});

        Future<LocalAppStore> localCoordStore() async {
          final s = LocalAppStore(applyOperationalSeed: false);
          s.signIn(name: 'Coord Local', role: UserRole.coordinator);
          await s.flushPersist();
          return s;
        }

        for (final state in const [
          AuthorizationLoadState.loading,
          AuthorizationLoadState.error,
          AuthorizationLoadState.idle,
        ]) {
          final s = await localCoordStore();
          final container = ProviderContainer(
            overrides: [
              localStoreProvider.overrideWith((ref) => s),
              backendModeProvider.overrideWith((ref) => BackendMode.supabase),
              authModeProvider.overrideWith((ref) => AuthMode.supabase),
              authorizationHydrationProvider.overrideWith(
                () => _FixedHydrationNotifier(
                  AuthorizationSnapshot(
                    loadState: state,
                    errorMessage: 'Falha de hidratação',
                  ),
                ),
              ),
            ],
          );
          final access = container.read(eventCreationAccessProvider);
          expect(access.canCreateEvent, isFalse, reason: 'state=$state');
          expect(access.isReady, isFalse);
          container.dispose();
        }

        // BackendMode.supabase sem AuthMode.supabase -> erro fail-closed
        final sMismatch = await localCoordStore();
        final mismatchContainer = ProviderContainer(
          overrides: [
            localStoreProvider.overrideWith((ref) => sMismatch),
            backendModeProvider.overrideWith((ref) => BackendMode.supabase),
            authModeProvider.overrideWith((ref) => AuthMode.local),
          ],
        );
        addTearDown(mismatchContainer.dispose);
        final mismatch = mismatchContainer.read(eventCreationAccessProvider);
        expect(mismatch.hasError, isTrue);
        expect(mismatch.canCreateEvent, isFalse);
      },
    );

    test('modo local preserva comportamento do LocalAppStore.user', () async {
      SharedPreferences.setMockInitialValues({});
      final store = LocalAppStore();
      store.signIn(name: 'Carlos', role: UserRole.coordinator);
      await store.flushPersist();

      final container = ProviderContainer(
        overrides: [localStoreProvider.overrideWith((ref) => store)],
      );
      addTearDown(container.dispose);

      final access = container.read(eventCreationAccessProvider);
      expect(access.isRemote, isFalse);
      expect(access.isReady, isTrue);
      expect(access.canCreateEvent, isTrue);
    });
  });

  group('SupabaseEventsRepository — Etapa C.2 (arquivamento e impacto real)', () {
    test(
      'describeDeletionImpact chama apenas RPC get_event_deletion_impact e retorna contagens reais',
      () async {
        final client = _FakeSupabaseClient(
          onRpc: (fn, params) async {
            expect(fn, 'get_event_deletion_impact');
            expect(params, {'p_event_id': 'evt-c2'});
            return {
              'event_id': 'evt-c2',
              'event_theme': 'Congresso C2',
              'status': 'OPEN',
              'passenger_count': 12,
              'passage_count': 4,
              'vehicle_count': 2,
              'allocation_count': 10,
              'checkin_count': 6,
              'payment_count': 5,
              'receipt_count': 3,
              'staff_count': 4,
              'paid_cents': 45000,
              'has_financial_records': true,
            };
          },
        );
        final repo = SupabaseEventsRepository(client);

        final impact = await repo.describeDeletionImpact('evt-c2');

        expect(client.fromCalls, isEmpty);
        expect(client.rpcCalls, hasLength(1));
        expect(impact.eventTheme, 'Congresso C2');
        expect(impact.passengerCount, 12);
        expect(impact.passageCount, 4);
        expect(impact.vehicleCount, 2);
        expect(impact.allocationCount, 10);
        expect(impact.checkInCount, 6);
        expect(impact.paymentCount, 5);
        expect(impact.receiptCount, 3);
        expect(impact.staffCount, 4);
        expect(impact.paidCents, 45000);
        expect(impact.hasFinancialRecords, isTrue);
      },
    );

    test(
      'describeDeletionImpact rejeita valor monetário double/não inteiro e payload malformado',
      () async {
        final doubleClient = _FakeSupabaseClient(
          onRpc: (_, __) async => {
            'event_theme': 'Congresso',
            'passenger_count': 1,
            'passage_count': 1,
            'vehicle_count': 1,
            'allocation_count': 0,
            'checkin_count': 0,
            'payment_count': 1,
            'receipt_count': 0,
            'staff_count': 1,
            'paid_cents': 50.5,
            'has_financial_records': true,
          },
        );
        final doubleRepo = SupabaseEventsRepository(doubleClient);

        await expectLater(
          doubleRepo.describeDeletionImpact('evt-c2'),
          throwsA(isA<FormatException>()),
        );

        final badShapeClient = _FakeSupabaseClient(
          onRpc: (_, __) async => ['not-a-map'],
        );
        final badShapeRepo = SupabaseEventsRepository(badShapeClient);

        await expectLater(
          badShapeRepo.describeDeletionImpact('evt-c2'),
          throwsA(isA<FormatException>()),
        );
      },
    );

    test(
      'deleteEvent(confirmed: true) chama archive_transport_event e exige success == true',
      () async {
        final okClient = _FakeSupabaseClient(
          onRpc: (fn, params) async {
            expect(fn, 'archive_transport_event');
            expect(params, {'p_event_id': 'evt-c2'});
            return {
              'success': true,
              'event_id': 'evt-c2',
              'status': 'ARCHIVED',
              'already_archived': false,
            };
          },
        );
        final okRepo = SupabaseEventsRepository(okClient);
        final okRes = await okRepo.deleteEvent('evt-c2', confirmed: true);
        expect(okRes.ok, isTrue);
        expect(okClient.fromCalls, isEmpty);

        // Resposta idempotente já arquivada com success == true
        final idemClient = _FakeSupabaseClient(
          onRpc: (_, __) async => {
            'success': true,
            'event_id': 'evt-c2',
            'status': 'ARCHIVED',
            'already_archived': true,
          },
        );
        final idemRepo = SupabaseEventsRepository(idemClient);
        final idemRes = await idemRepo.deleteEvent('evt-c2', confirmed: true);
        expect(idemRes.ok, isTrue);

        // Resposta sem success == true deve ser rejeitada
        for (final invalidBody in <dynamic>[
          {'success': false},
          {'status': 'ARCHIVED'},
          null,
        ]) {
          final badClient = _FakeSupabaseClient(
            onRpc: (_, __) async => invalidBody,
          );
          final badRepo = SupabaseEventsRepository(badClient);
          final badRes = await badRepo.deleteEvent('evt-c2', confirmed: true);
          expect(badRes.ok, isFalse, reason: 'body=$invalidBody');
          expect(badRes.message, contains('Resposta inválida'));
        }
      },
    );

    test(
      'deleteEvent mapeia PERMISSION_DENIED, EVENT_NOT_FOUND e EVENT_PHYSICAL_DELETE_FORBIDDEN',
      () async {
        for (final entry in const {
          'PERMISSION_DENIED': 'Sem permissão',
          'EVENT_NOT_FOUND': 'Evento não encontrado',
          'EVENT_PHYSICAL_DELETE_FORBIDDEN': 'exclusão física',
        }.entries) {
          final client = _FakeSupabaseClient(
            onRpc: (_, __) async =>
                throw PostgrestException(message: entry.key, code: 'P0001'),
          );
          final repo = SupabaseEventsRepository(client);
          final res = await repo.deleteEvent('evt-c2', confirmed: true);
          expect(res.ok, isFalse);
          expect(res.message, contains(entry.value));
        }

        // ID vazio não chama rede
        final noNet = _FakeSupabaseClient(
          onRpc: (_, __) async => {'success': true},
        );
        final noNetRepo = SupabaseEventsRepository(noNet);
        final emptyRes = await noNetRepo.deleteEvent('   ', confirmed: true);
        expect(emptyRes.ok, isFalse);
        expect(noNet.rpcCalls, isEmpty);
      },
    );

    test(
      'deleteEvent(confirmed: false) consulta impacto e retorna confirmação',
      () async {
        final client = _FakeSupabaseClient(
          onRpc: (fn, params) async {
            expect(fn, 'get_event_deletion_impact');
            expect(params, {'p_event_id': 'evt-c2'});
            return {
              'event_theme': 'Congresso',
              'passenger_count': 2,
              'passage_count': 1,
              'vehicle_count': 1,
              'allocation_count': 1,
              'checkin_count': 1,
              'payment_count': 1,
              'receipt_count': 1,
              'staff_count': 2,
              'paid_cents': 5000,
              'has_financial_records': true,
            };
          },
        );
        final repo = SupabaseEventsRepository(client);
        final res = await repo.deleteEvent('evt-c2', confirmed: false);
        expect(res.ok, isFalse);
        expect(res.needsConfirm, isTrue);
        expect(res.message, contains('arquivamento'));
      },
    );
  });
}
