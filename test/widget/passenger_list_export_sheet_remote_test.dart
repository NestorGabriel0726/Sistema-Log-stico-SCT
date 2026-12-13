import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/config/auth_mode.dart';
import 'package:transport_logistics/core/config/backend_mode.dart';
import 'package:transport_logistics/data/authorization_providers.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/domain/authorization/authorization_hydration.dart';
import 'package:transport_logistics/domain/authorization/authorization_models.dart';
import 'package:transport_logistics/domain/authorization/permission_resolver.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/domain/repositories/repositories_provider.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_sheet.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const eventId = 'ev-remote-w1';
  const vehicleId = 'veh-remote-w1';
  const otherVehicleId = 'veh-remote-w2';
  const dayId = 'day-remote-w1';
  const dayLabel = 'Sábado 15/08';
  const vehicleName = 'Ônibus Remoto W1';
  final event = TransportEvent(id: eventId, theme: 'Remote export', kind: EventKind.circuitAssembly,
    lifecycle: EventLifecycle.open, startDate: DateTime(2026, 8, 15),
    endDate: DateTime(2026, 8, 15), dailyFareCents: 0, minimumPayingAge: 6);

  final remoteDays = [
    EventDay(
      id: dayId,
      eventId: eventId,
      date: DateTime(2026, 8, 15),
      label: dayLabel,
    ),
  ];

  const remoteVehicles = [
    Vehicle(
      id: vehicleId,
      eventId: eventId,
      name: vehicleName,
      type: VehicleType.bus,
      physicalCapacity: 46,
      localCapacity: 42,
      stops: [
        VehicleStop(id: 's1', name: 'Praça Central', sequence: 1),
        VehicleStop(id: 's2', name: 'Terminal Norte', sequence: 2),
      ],
      captainPersonId: 'person-cap-w1',
      captainName: 'Fallback Cap',
      helperPersonId: 'person-hlp-w1',
      helperName: 'Fallback Hlp',
    ),
  ];

  const remotePassengers = [
    Passenger(
      id: 'ep-w1',
      personId: 'person-cap-w1',
      eventId: eventId,
      passageId: 'psg-w1',
      name: 'Carlos Capitão',
      documentType: 'CPF',
      documentNumber: '111.222.333-44',
      category: PassengerCategory.adult,
      dayIds: [dayId],
    ),
    Passenger(
      id: 'ep-w2',
      personId: 'person-hlp-w1',
      eventId: eventId,
      passageId: 'psg-w1',
      name: 'Fernanda Ajudante',
      documentType: 'RG',
      documentNumber: '55.666.777-8',
      category: PassengerCategory.adult,
      dayIds: [dayId],
    ),
  ];

  const remoteAllocations = [
    Allocation(
      id: 'al-w1',
      passengerId: 'ep-w1',
      vehicleId: vehicleId,
      dayId: dayId,
      position: 1,
      stopId: 's1',
    ),
    Allocation(
      id: 'al-w2',
      passengerId: 'ep-w2',
      vehicleId: vehicleId,
      dayId: dayId,
      position: 2,
      stopId: 's2',
    ),
  ];

  EventEffectiveAccess buildAccess({
    required AuthorizationLoadState loadState,
    required AuthorizationContext context,
    List<EventAccessRole> roles = const [],
    List<String> authorizedVehicleIds = const [],
    bool hasVehicleScopeRestriction = false,
    String? errorMessage,
  }) {
    return EventEffectiveAccess(
      eventId: eventId,
      loadState: loadState,
      isRemote: true,
      context: context,
      resolver: const PermissionResolver(),
      roles: roles,
      authorizedVehicleIds: authorizedVehicleIds,
      hasVehicleScopeRestriction: hasVehicleScopeRestriction,
      errorMessage: errorMessage,
    );
  }

  final coordinatorAccess = buildAccess(
    loadState: AuthorizationLoadState.ready,
    context: const AuthorizationContext(
      userId: 'u-coord',
      congregationId: 'c1',
      isCongregationMember: true,
      membershipActive: true,
      assignments: [
        AccessAssignment(
          id: 'r1',
          congregationId: 'c1',
          userId: 'u-coord',
          role: EventAccessRole.coordinator,
          scopeKind: AssignmentScopeKind.specificEvent,
          eventIds: [eventId],
        ),
      ],
      eventCongregationIds: {eventId: 'c1'},
      vehicleEventIds: {vehicleId: eventId, otherVehicleId: eventId},
    ),
    roles: const [EventAccessRole.coordinator],
  );

  // Override obrigatório em todos os testes remotos: qualquer leitura de
  // localStoreProvider no modo Supabase lança StateError imediatamente.
  Override forbidLocalStoreOverride() => localStoreProvider.overrideWith(
    (ref) => throw StateError(
      'localStoreProvider não pode ser consultado no modo Supabase',
    ),
  );

  Widget wrapSheet({required List<Override> overrides}) {
    return ProviderScope(
      overrides: [eventDetailProvider(eventId).overrideWith((_) async => event), ...overrides],
      child: const MaterialApp(
        home: Scaffold(
          body: PassengerListExportSheet(
            eventId: eventId,
            vehicleId: vehicleId,
            dayId: dayId,
            dayLabel: dayLabel,
            vehicleName: vehicleName,
          ),
        ),
      ),
    );
  }

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('PassengerListExportSheet — modo Supabase', () {
    testWidgets(
      'autorização concedida carrega opções e gera PDF sem consultar LocalAppStore',
      (tester) async {
        await tester.pumpWidget(
          wrapSheet(
            overrides: [
              backendModeProvider.overrideWithValue(BackendMode.supabase),
              authModeProvider.overrideWithValue(AuthMode.supabase),
              forbidLocalStoreOverride(),
              eventEffectiveAccessProvider(
                eventId,
              ).overrideWithValue(coordinatorAccess),
              eventVehiclesProvider(
                eventId,
              ).overrideWith((_) => Stream.value(remoteVehicles)),
              eventDaysProvider(eventId).overrideWith((_) async => remoteDays),
              eventAllocationsProvider(
                eventId,
              ).overrideWith((_) => Stream.value(remoteAllocations)),
              eventPassengersProvider(
                eventId,
              ).overrideWith((_) => Stream.value(remotePassengers)),
            ],
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Exportar lista'), findsOneWidget);
        expect(find.text('Tipo da lista'), findsOneWidget);
        expect(find.text('Formato'), findsOneWidget);
        expect(find.text('Ordenação'), findsOneWidget);

        final buttonBefore = tester.widget<FilledButton>(
          find.widgetWithText(FilledButton, 'Gerar documento'),
        );
        expect(buttonBefore.onPressed, isNull);

        await tester.tap(find.text('Completa — Capitão'));
        await tester.pump();
        await tester.tap(find.text('PDF'));
        await tester.pump();
        await tester.tap(find.text('Ordem alfabética'));
        await tester.pump();

        final generateFinder = find.widgetWithText(
          FilledButton,
          'Gerar documento',
        );
        await tester.ensureVisible(generateFinder);
        await tester.tap(generateFinder);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        // Diálogo de entrega comprova que o PDF foi gerado em modo remoto
        // sem fechar o sheet prematuramente e sem tocar no LocalAppStore.
        expect(find.text('Documento PDF gerado'), findsOneWidget);
        expect(find.text('Exportar lista'), findsOneWidget);

        await tester.tap(find.text('Cancelar'));
        await tester.pumpAndSettle();
        expect(find.text('Documento PDF gerado'), findsNothing);
        expect(find.text('Exportar lista'), findsOneWidget);
      },
    );

    for (final action in ['Salvar arquivo', 'Pré-visualizar']) {
      testWidgets('nega entrega de PDF já gerado após revogação: $action', (tester) async {
        var effective = coordinatorAccess;
        final revoked = buildAccess(
          loadState: AuthorizationLoadState.ready,
          context: const AuthorizationContext(
            userId: 'u-coord',
            congregationId: 'c1',
            isCongregationMember: true,
            membershipActive: true,
            assignments: [],
            eventCongregationIds: {eventId: 'c1'},
            vehicleEventIds: {vehicleId: eventId},
          ),
        );
        await tester.pumpWidget(wrapSheet(overrides: [
          backendModeProvider.overrideWithValue(BackendMode.supabase),
          authModeProvider.overrideWithValue(AuthMode.supabase),
          forbidLocalStoreOverride(),
          eventEffectiveAccessProvider(eventId).overrideWith((_) => effective),
          eventVehiclesProvider(eventId).overrideWith((_) => Stream.value(remoteVehicles)),
          eventDaysProvider(eventId).overrideWith((_) async => remoteDays),
          eventAllocationsProvider(eventId).overrideWith((_) => Stream.value(remoteAllocations)),
          eventPassengersProvider(eventId).overrideWith((_) => Stream.value(remotePassengers)),
        ]));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Completa — Capitão'));
        await tester.pump();
        await tester.tap(find.text('PDF'));
        await tester.pump();
        await tester.tap(find.text('Ordem alfabética'));
        await tester.pump();
        final generate = find.widgetWithText(FilledButton, 'Gerar documento');
        await tester.ensureVisible(generate);
        await tester.tap(generate);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Documento PDF gerado'), findsOneWidget);

        // Controlled UI-level authorization transition, same account/context.
        final container = ProviderScope.containerOf(
          tester.element(find.byType(PassengerListExportSheet)), listen: false);
        effective = revoked;
        container.invalidate(eventEffectiveAccessProvider(eventId));
        await tester.pumpAndSettle();
        expect(container.read(eventEffectiveAccessProvider(eventId))
          .canExportVehicleList(vehicleId), isFalse);
        expect(find.text('Documento PDF gerado'), findsOneWidget);
        await tester.tap(find.text(action));
        await tester.pumpAndSettle();
        expect(find.text('Documento PDF gerado'), findsNothing);
        expect(find.text('Você não tem mais permissão para entregar este documento.'), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('bloqueia exportação quando canExportLists for falso', (
      tester,
    ) async {
      final noExportAccess = buildAccess(
        loadState: AuthorizationLoadState.ready,
        context: const AuthorizationContext(
          userId: 'u-member',
          congregationId: 'c1',
          isCongregationMember: true,
          membershipActive: true,
          assignments: [],
          eventCongregationIds: {eventId: 'c1'},
          vehicleEventIds: {vehicleId: eventId},
        ),
      );
      expect(noExportAccess.canExportLists, isFalse);

      await tester.pumpWidget(
        wrapSheet(
          overrides: [
            backendModeProvider.overrideWithValue(BackendMode.supabase),
            authModeProvider.overrideWithValue(AuthMode.supabase),
            forbidLocalStoreOverride(),
            eventEffectiveAccessProvider(
              eventId,
            ).overrideWithValue(noExportAccess),
            eventVehiclesProvider(
              eventId,
            ).overrideWith((_) => Stream.value(remoteVehicles)),
            eventDaysProvider(eventId).overrideWith((_) async => remoteDays),
            eventAllocationsProvider(
              eventId,
            ).overrideWith((_) => Stream.value(remoteAllocations)),
            eventPassengersProvider(
              eventId,
            ).overrideWith((_) => Stream.value(remotePassengers)),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.text('Você não tem permissão para exportar listas deste veículo.'),
        findsOneWidget,
      );
      expect(find.text('Gerar documento'), findsNothing);
      expect(find.text('Fechar'), findsOneWidget);
    });

    testWidgets(
      'Capitão pode exportar lista de outro veículo do mesmo evento',
      (tester) async {
        final otherVehicleCaptainAccess = buildAccess(
          loadState: AuthorizationLoadState.ready,
          context: const AuthorizationContext(
            userId: 'u-cap-other',
            congregationId: 'c1',
            isCongregationMember: true,
            membershipActive: true,
            assignments: [
              AccessAssignment(
                id: 'r-cap-other',
                congregationId: 'c1',
                userId: 'u-cap-other',
                role: EventAccessRole.busCaptain,
                scopeKind: AssignmentScopeKind.specificEvent,
                eventIds: [eventId],
                authorizedVehicleIds: [otherVehicleId],
              ),
            ],
            eventCongregationIds: {eventId: 'c1'},
            vehicleEventIds: {vehicleId: eventId, otherVehicleId: eventId},
          ),
          roles: const [EventAccessRole.busCaptain],
          authorizedVehicleIds: const [otherVehicleId],
          hasVehicleScopeRestriction: true,
        );

        expect(otherVehicleCaptainAccess.canExportLists, isTrue);
        expect(otherVehicleCaptainAccess.canAccessVehicle(vehicleId), isFalse);
        expect(otherVehicleCaptainAccess.canExportVehicleList(vehicleId), isTrue);

        await tester.pumpWidget(
          wrapSheet(
            overrides: [
              backendModeProvider.overrideWithValue(BackendMode.supabase),
              authModeProvider.overrideWithValue(AuthMode.supabase),
              forbidLocalStoreOverride(),
              eventEffectiveAccessProvider(
                eventId,
              ).overrideWithValue(otherVehicleCaptainAccess),
              eventVehiclesProvider(
                eventId,
              ).overrideWith((_) => Stream.value(remoteVehicles)),
              eventDaysProvider(eventId).overrideWith((_) async => remoteDays),
              eventAllocationsProvider(
                eventId,
              ).overrideWith((_) => Stream.value(remoteAllocations)),
              eventPassengersProvider(
                eventId,
              ).overrideWith((_) => Stream.value(remotePassengers)),
            ],
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Exportar lista'), findsOneWidget);
        expect(find.text('Tipo da lista'), findsOneWidget);
        expect(find.text('Gerar documento'), findsOneWidget);
        expect(find.text('Você não tem permissão para exportar listas deste veículo.'), findsNothing);
      },
    );

    testWidgets(
      'bloqueia exportação de veículo pertencente a outro evento',
      (tester) async {
        final otherVehicleCaptainAccess = buildAccess(
          loadState: AuthorizationLoadState.ready,
          context: const AuthorizationContext(
            userId: 'u-cap-other',
            congregationId: 'c1',
            isCongregationMember: true,
            membershipActive: true,
            assignments: [
              AccessAssignment(
                id: 'r-cap-other',
                congregationId: 'c1',
                userId: 'u-cap-other',
                role: EventAccessRole.busCaptain,
                scopeKind: AssignmentScopeKind.specificEvent,
                eventIds: [eventId],
                authorizedVehicleIds: [otherVehicleId],
              ),
            ],
            eventCongregationIds: {eventId: 'c1'},
            vehicleEventIds: {vehicleId: 'different-event', otherVehicleId: eventId},
          ),
          roles: const [EventAccessRole.busCaptain],
          authorizedVehicleIds: const [otherVehicleId],
          hasVehicleScopeRestriction: true,
        );

        expect(otherVehicleCaptainAccess.canExportLists, isTrue);
        expect(otherVehicleCaptainAccess.canAccessVehicle(vehicleId), isFalse);
        expect(otherVehicleCaptainAccess.canExportVehicleList(vehicleId), isFalse);

        await tester.pumpWidget(
          wrapSheet(
            overrides: [
              backendModeProvider.overrideWithValue(BackendMode.supabase),
              authModeProvider.overrideWithValue(AuthMode.supabase),
              forbidLocalStoreOverride(),
              eventEffectiveAccessProvider(
                eventId,
              ).overrideWithValue(otherVehicleCaptainAccess),
              eventVehiclesProvider(
                eventId,
              ).overrideWith((_) => Stream.value(remoteVehicles)),
              eventDaysProvider(eventId).overrideWith((_) async => remoteDays),
              eventAllocationsProvider(
                eventId,
              ).overrideWith((_) => Stream.value(remoteAllocations)),
              eventPassengersProvider(
                eventId,
              ).overrideWith((_) => Stream.value(remotePassengers)),
            ],
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.text(
            'Você não tem permissão para exportar listas deste veículo.',
          ),
          findsOneWidget,
        );
        expect(find.text('Gerar documento'), findsNothing);
      },
    );

    testWidgets(
      'exibe estado de carregamento enquanto providers remotos resolvem',
      (tester) async {
        final daysCompleter = Completer<List<EventDay>>();

        await tester.pumpWidget(
          wrapSheet(
            overrides: [
              backendModeProvider.overrideWithValue(BackendMode.supabase),
              authModeProvider.overrideWithValue(AuthMode.supabase),
              forbidLocalStoreOverride(),
              eventEffectiveAccessProvider(
                eventId,
              ).overrideWithValue(coordinatorAccess),
              eventVehiclesProvider(
                eventId,
              ).overrideWith((_) => Stream.value(remoteVehicles)),
              eventDaysProvider(
                eventId,
              ).overrideWith((_) => daysCompleter.future),
              eventAllocationsProvider(
                eventId,
              ).overrideWith((_) => Stream.value(remoteAllocations)),
              eventPassengersProvider(
                eventId,
              ).overrideWith((_) => Stream.value(remotePassengers)),
            ],
          ),
        );
        await tester.pump();

        expect(find.byType(CircularProgressIndicator), findsOneWidget);
        expect(
          find.text('Carregando dados remotos para exportação...'),
          findsOneWidget,
        );
        expect(find.text('Gerar documento'), findsNothing);

        daysCompleter.complete(remoteDays);
        await tester.pumpAndSettle();

        expect(find.text('Gerar documento'), findsOneWidget);
      },
    );

    testWidgets(
      'exibe estado de erro e recupera após acionar Tentar novamente',
      (tester) async {
        var attempt = 0;

        await tester.pumpWidget(
          wrapSheet(
            overrides: [
              backendModeProvider.overrideWithValue(BackendMode.supabase),
              authModeProvider.overrideWithValue(AuthMode.supabase),
              forbidLocalStoreOverride(),
              eventEffectiveAccessProvider(
                eventId,
              ).overrideWithValue(coordinatorAccess),
              eventVehiclesProvider(
                eventId,
              ).overrideWith((_) => Stream.value(remoteVehicles)),
              eventDaysProvider(eventId).overrideWith((_) async {
                attempt++;
                if (attempt == 1) {
                  throw Exception('Falha temporária de rede');
                }
                return remoteDays;
              }),
              eventAllocationsProvider(
                eventId,
              ).overrideWith((_) => Stream.value(remoteAllocations)),
              eventPassengersProvider(
                eventId,
              ).overrideWith((_) => Stream.value(remotePassengers)),
            ],
          ),
        );
        await tester.pumpAndSettle();

        expect(
          find.text(
            'Não foi possível carregar os dados remotos para exportação.',
          ),
          findsOneWidget,
        );
        expect(find.text('Tentar novamente'), findsOneWidget);
        expect(find.text('Gerar documento'), findsNothing);

        await tester.tap(find.text('Tentar novamente'));
        await tester.pumpAndSettle();

        expect(attempt, 2);
        expect(find.text('Gerar documento'), findsOneWidget);
      },
    );
  });

  group('PassengerListExportSheet — preservação do modo local', () {
    testWidgets('continua funcionando via LocalAppStore no BackendMode.local', (
      tester,
    ) async {
      final store = LocalAppStore();
      store.signIn(name: 'Coord Local', role: UserRole.coordinator);

      const fare = 2000;
      final created = store.createEvent(
        theme: 'Evento Local Sheet',
        kind: EventKind.circuitAssembly,
        start: DateTime(2026, 10, 10),
        end: DateTime(2026, 10, 10),
        dailyFareCents: fare,
      );
      expect(created.ok, isTrue);
      final localEventId = created.message;
      final localDay = store.daysForEvent(localEventId).single;
      expect(
        store
            .addVehicle(
              eventId: localEventId,
              name: 'Ônibus Local Sheet',
              type: VehicleType.bus,
              physicalCapacity: 40,
              localCapacity: 40,
            )
            .ok,
        isTrue,
      );
      final localVehicle = store.vehiclesForEvent(localEventId).single;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            backendModeProvider.overrideWithValue(BackendMode.local),
            authModeProvider.overrideWithValue(AuthMode.local),
            localStoreProvider.overrideWith((ref) => store),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: PassengerListExportSheet(
                eventId: localEventId,
                vehicleId: localVehicle.id,
                dayId: localDay.id,
                dayLabel: localDay.label,
                vehicleName: localVehicle.name,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Exportar lista'), findsOneWidget);
      expect(find.text('Gerar documento'), findsOneWidget);

      await tester.tap(find.text('Simplificada — Passageiros'));
      await tester.pump();
      await tester.tap(find.text('PDF'));
      await tester.pump();
      await tester.tap(find.text('Ordem alfabética'));
      await tester.pump();

      final generateFinder = find.widgetWithText(
        FilledButton,
        'Gerar documento',
      );
      await tester.ensureVisible(generateFinder);
      await tester.tap(generateFinder);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Documento PDF gerado'), findsOneWidget);
      await tester.tap(find.text('Cancelar'));
      await tester.pumpAndSettle();
    });
  });
}
