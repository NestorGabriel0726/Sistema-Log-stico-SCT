import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/config/app_config.dart';
import 'package:transport_logistics/core/config/backend_mode.dart';
import 'package:transport_logistics/core/config/supabase_client.dart';
import 'package:transport_logistics/core/formatters.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/data/repositories/local_events_repository.dart';
import 'package:transport_logistics/data/repositories/supabase_error_mapper.dart';
import 'package:transport_logistics/data/repositories/supabase_mappers.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/domain/repositories/repositories_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  group('Configuração e Modo de Backend (AppConfig & BackendMode)', () {
    test(
      'Padrão inicial é BackendMode.local quando sem flags de inicialização',
      () {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        final mode = container.read(backendModeProvider);
        expect(mode, equals(BackendMode.local));
        expect(AppConfig.canUseSupabase, isFalse);
      },
    );

    test(
      'tryGetSupabaseClient retorna null seguro quando não inicializado',
      () {
        expect(tryGetSupabaseClient(), isNull);
      },
    );

    test(
      'eventsRepositoryProvider resolve para LocalEventsRepository por padrão',
      () {
        final container = ProviderContainer();
        addTearDown(container.dispose);

        final repo = container.read(eventsRepositoryProvider);
        expect(repo, isA<LocalEventsRepository>());
      },
    );
  });

  group(
    'Mapeamento Bidirecional Supabase / PostgreSQL (supabase_mappers.dart)',
    () {
      test('Enums: conversões corretas entre Dart e PostgreSQL', () {
        // EventKind
        expect(
          pgEventType(EventKind.circuitAssembly),
          equals('CIRCUIT_ASSEMBLY'),
        );
        expect(
          pgEventType(EventKind.regionalConvention),
          equals('REGIONAL_CONVENTION'),
        );
        expect(pgEventType(EventKind.other), equals('OTHER'));
        expect(
          eventKindFromPg('CIRCUIT_ASSEMBLY'),
          equals(EventKind.circuitAssembly),
        );
        expect(
          eventKindFromPg('REGIONAL_CONVENTION'),
          equals(EventKind.regionalConvention),
        );
        expect(eventKindFromPg('UNKNOWN'), equals(EventKind.other));

        // VehicleType
        expect(pgVehicleType(VehicleType.bus), equals('BUS'));
        expect(pgVehicleType(VehicleType.car), equals('CAR'));
        expect(vehicleTypeFromPg('BUS'), equals(VehicleType.bus));
        expect(vehicleTypeFromPg('CAR'), equals(VehicleType.car));

        // PassengerCategory
        expect(pgPassengerCategory(PassengerCategory.adult), equals('ADULT'));
        expect(pgPassengerCategory(PassengerCategory.colo), equals('COLO'));
        expect(
          passengerCategoryFromPg('ADULT'),
          equals(PassengerCategory.adult),
        );
        expect(passengerCategoryFromPg('COLO'), equals(PassengerCategory.colo));
        expect(
          () => passengerCategoryFromPg('EXEMPT'),
          throwsA(isA<RemoteSchemaIncompatibleException>()),
        );
        final mapped = mapSupabaseError(
          const RemoteSchemaIncompatibleException('EXEMPT bloqueado'),
        );
        expect(mapped.ok, isFalse);
        expect(mapped.message, contains('EXEMPT'));

        // PaymentMethod
        expect(pgPaymentMethod(PaymentMethod.pix), equals('PIX'));
        expect(pgPaymentMethod(PaymentMethod.cash), equals('CASH'));
        expect(paymentMethodFromPg('PIX'), equals(PaymentMethod.pix));
        expect(paymentMethodFromPg('CASH'), equals(PaymentMethod.cash));

        // AllocationStatus
        expect(pgAllocationStatus(AllocationStatus.active), equals('ACTIVE'));
        expect(
          pgAllocationStatus(AllocationStatus.relocated),
          equals('RELOCATED'),
        );
        expect(
          pgAllocationStatus(AllocationStatus.desisted),
          equals('DESISTED'),
        );
        expect(
          allocationStatusFromPg('ACTIVE'),
          equals(AllocationStatus.active),
        );
        expect(
          allocationStatusFromPg('RELOCATED'),
          equals(AllocationStatus.relocated),
        );
        expect(
          allocationStatusFromPg('DESISTED'),
          equals(AllocationStatus.desisted),
        );
      });

      test(
        'strongestRole: hierarquia de permissões respeitada estritamente',
        () {
          expect(
            strongestRole([UserRole.captain, UserRole.captainHelper]),
            equals(UserRole.captain),
          );
          expect(
            strongestRole([UserRole.captain, UserRole.coordinatorHelper]),
            equals(UserRole.coordinatorHelper),
          );
          expect(
            strongestRole([UserRole.coordinatorHelper, UserRole.coordinator]),
            equals(UserRole.coordinator),
          );
          expect(
            strongestRole([UserRole.captainHelper]),
            equals(UserRole.captainHelper),
          );
        },
      );

      test(
        'eventFromRow: desserialização com suporte a toggles de check-in',
        () {
          final row = {
            'id': 'evt-100',
            'theme': 'Assembleia 2026',
            'type': 'CIRCUIT_ASSEMBLY',
            'status': 'OPEN',
            'start_date': '2026-11-20',
            'end_date': '2026-11-21',
            'daily_fare_cents': 3500,
            'captain_checkin_enabled': true,
            'helper_checkin_enabled': false,
            'updated_at': '2026-11-10T12:00:00Z',
          };

          final event = eventFromRow(row);
          expect(event.id, equals('evt-100'));
          expect(event.theme, equals('Assembleia 2026'));
          expect(event.kind, equals(EventKind.circuitAssembly));
          expect(event.dailyFareCents, equals(3500));
          expect(event.captainCheckinEnabled, isTrue);
          expect(event.helperCheckinEnabled, isFalse);
          expect(event.isDeleted, isFalse);
        },
      );

      test(
        'vehicleFromRow: inclui pontos de parada ordenados por sequência',
        () {
          final row = {
            'id': 'veh-1',
            'event_id': 'evt-100',
            'name': 'Ônibus Central',
            'type': 'BUS',
            'physical_capacity': 48,
            'local_capacity': 46,
            'vehicle_stops': [
              {
                'id': 'stop-2',
                'name': 'Ponto B',
                'reference': 'Praça',
                'sequence': 2,
              },
              {
                'id': 'stop-1',
                'name': 'Ponto A',
                'reference': 'Igreja',
                'sequence': 1,
              },
            ],
          };

          final vehicle = vehicleFromRow(row);
          expect(vehicle.id, equals('veh-1'));
          expect(vehicle.stops.length, equals(2));
          expect(vehicle.stops[0].name, equals('Ponto A'));
          expect(vehicle.stops[0].sequence, equals(1));
          expect(vehicle.stops[1].name, equals('Ponto B'));
          expect(vehicle.stops[1].sequence, equals(2));
        },
      );

      test('passageFromRow: calcula valor pago e agrupa registros e notas', () {
        final row = {
          'id': 'pas-1',
          'event_id': 'evt-100',
          'buyer_name_snapshot': 'Carlos Silva',
          'created_at': '2026-11-10T10:00:00Z',
          'deadline_bypass': true,
          'passage_passengers': [
            {'event_passenger_id': 'pax-1'},
            {'event_passenger_id': 'pax-2'},
          ],
          'payments': [
            {
              'id': 'pay-1',
              'amount_cents': 3500,
              'payment_method': 'PIX',
              'notes': 'Entrada',
              'status': 'ACTIVE',
              'allocations_known': false,
              'payment_allocations': [],
            },
            {
              'id': 'pay-2',
              'amount_cents': 3500,
              'payment_method': 'CASH',
              'notes': 'Restante',
              'status': 'ACTIVE',
              'allocations_known': true,
              'payment_allocations': [],
            },
          ],
        };

        final passage = passageFromRow(row);
        expect(passage.id, equals('pas-1'));
        expect(passage.buyerName, equals('Carlos Silva'));
        expect(passage.deadlineBypass, isTrue);
        expect(passage.passengerIds, equals(['pax-1', 'pax-2']));
        expect(passage.paidCents, equals(7000));
        expect(passage.paymentRecords.length, equals(2));
        expect(passage.paymentRecords[0].amountCents, equals(3500));
        expect(passage.paymentRecords[0].method, equals(PaymentMethod.pix));
        expect(passage.paymentRecords[1].method, equals(PaymentMethod.cash));
        expect(passage.receiptNotes, equals(['Entrada', 'Restante']));
      });

      test(
        'passengerDraftToRpc: converte DTO para payload compatível com PostgreSQL',
        () {
          final draft = PassengerDraft(
            id: 'pax-1',
            name: 'Maria Silva',
            documentType: 'RG',
            documentNumber: '1234567',
            birthDate: DateTime(2015, 5, 20),
            category: PassengerCategory.minor,
            responsibleName: 'Carlos Silva',
            dayIds: ['day-1', 'day-2'],
          );

          final rpcMap = passengerDraftToRpc(draft);
          expect(rpcMap['name'], equals('Maria Silva'));
          expect(rpcMap['birth_date'], equals('2015-05-20'));
          expect(rpcMap['category'], equals('MINOR'));
          expect(rpcMap['day_ids'], equals(['day-1', 'day-2']));
        },
      );
    },
  );

  group('Tratamento e Mapeamento de Erros Supabase (mapSupabaseError)', () {
    test('Traduz códigos de erro PostgreSQL para mensagens amigáveis', () {
      expect(
        mapSupabaseError(Exception('PostgrestException: VEHICLE_FULL')).message,
        equals('Veículo lotado neste dia.'),
      );
      expect(
        mapSupabaseError(
          Exception('PostgrestException: PERMISSION_DENIED'),
        ).message,
        equals('Sem permissão para esta operação.'),
      );
      expect(
        mapSupabaseError(
          Exception('PostgrestException: CHECKIN_DISABLED_FOR_CAPTAIN'),
        ).message,
        equals('Check-in de capitão desativado pelo coordenador.'),
      );
      expect(
        mapSupabaseError(
          Exception('PostgrestException: CAPTAIN_NOT_ASSIGNED_TO_THIS_VEHICLE'),
        ).message,
        equals('Você só pode realizar check-in no seu veículo atribuído.'),
      );
      expect(
        mapSupabaseError(
          Exception('PostgrestException: STOP_HAS_PASSENGERS'),
        ).message,
        equals(
          'Este ponto possui passageiros vinculados. Reatribua-os antes de excluir.',
        ),
      );
      expect(
        mapSupabaseError(
          Exception(
            'PostgrestException: DAYS_HAVE_PASSENGERS_CANNOT_SHRINK_PERIOD',
          ),
        ).message,
        equals(
          'Não é possível reduzir o período: existem passageiros vinculados aos dias removidos.',
        ),
      );
      expect(
        mapSupabaseError(Exception('Unknown network exception')).message,
        equals('Falha de comunicação com o servidor.'),
      );
    });
  });

  group('Gestão de Equipe, Capitães e Permissões por Veículo', () {
    test(
      'assignVehicleStaff atribui capitão e ajudante e rejeita mesma pessoa',
      () {
        final store = LocalAppStore();
        store.applySeed();
        store.signIn(name: 'Carlos', role: UserRole.coordinator);

        final resSame = store.assignVehicleStaff(
          eventId: SeedData.eventId,
          vehicleId: 'bus-1',
          captainPassengerId: 'p1',
          helperPassengerId: 'p1',
        );
        expect(resSame.ok, isFalse);
        expect(resSame.message, contains('não pode ser capitão e ajudante'));

        final resOk = store.assignVehicleStaff(
          eventId: SeedData.eventId,
          vehicleId: 'bus-1',
          captainPassengerId: 'p1',
          helperPassengerId: 'p2',
        );
        expect(resOk.ok, isTrue);

        final v = store.vehicleById('bus-1');
        expect(v?.captainPassengerId, equals('p1'));
        expect(v?.helperPassengerId, equals('p2'));

        // Etapa C: designação operacional não cria EventStaffMember.
        final team = store.getEventTeam(SeedData.eventId);
        expect(
          team.any((m) => m.role == UserRole.captain && m.personId == 'p1'),
          isFalse,
        );
        expect(
          team.any(
            (m) => m.role == UserRole.captainHelper && m.personId == 'p2',
          ),
          isFalse,
        );
      },
    );

    test('removeEventStaff impede remoção do último coordenador', () {
      final store = LocalAppStore();
      store.applySeed();
      store.signIn(name: 'Carlos', role: UserRole.coordinator);

      final team = store.getEventTeam(SeedData.eventId);
      final coord = team.firstWhere((m) => m.role == UserRole.coordinator);

      final res = store.removeEventStaff(SeedData.eventId, coord.userId ?? '');
      expect(res.ok, isFalse);
      expect(
        res.message,
        contains('Não é possível remover o único coordenador'),
      );
    });

    test('Capitão só pode dar check-in no próprio veículo e não em outro', () {
      final store = LocalAppStore();
      store.applySeed();

      store.signIn(
        name: 'Capitão João',
        role: UserRole.captain,
        assignedVehicleId: 'bus-1',
      );

      // a3 está no bus-2
      final resOtherBus = store.performCheckIn('a3', 'OUTBOUND');
      expect(resOtherBus.ok, isFalse);
      expect(resOtherBus.message, contains('veículo designado'));
    });

    test('Capitão sem veículo atribuído é bloqueado de check-in', () {
      final store = LocalAppStore();
      store.applySeed();

      store.signIn(
        name: 'Capitão Sem Ônibus',
        role: UserRole.captain,
        assignedVehicleId: null,
      );

      final res = store.performCheckIn('a1', 'OUTBOUND');
      expect(res.ok, isFalse);
      expect(res.message, contains('veículo designado'));
    });
  });

  group('Ajustes de UI/UX — Formatadores de Entrada Monetária e Documentos', () {
    test(
      'CentsInputFormatter formata da direita para a esquerda em centavos inteiros',
      () {
        const formatter = CentsInputFormatter();

        var res = formatter.formatEditUpdate(
          const TextEditingValue(text: ''),
          const TextEditingValue(text: '1'),
        );
        expect(res.text, equals('0,01'));

        res = formatter.formatEditUpdate(
          const TextEditingValue(text: '0,01'),
          const TextEditingValue(text: '0,015'),
        );
        expect(res.text, equals('0,15'));

        res = formatter.formatEditUpdate(
          const TextEditingValue(text: '0,15'),
          const TextEditingValue(text: '0,150'),
        );
        expect(res.text, equals('1,50'));

        res = formatter.formatEditUpdate(
          const TextEditingValue(text: '1,50'),
          const TextEditingValue(text: '1,500'),
        );
        expect(res.text, equals('15,00'));
      },
    );

    test(
      'DocumentInputFormatter formata CPF com máscara progressiva não travante',
      () {
        const formatter = DocumentInputFormatter(documentType: 'CPF');

        var res = formatter.formatEditUpdate(
          const TextEditingValue(text: ''),
          const TextEditingValue(text: '12345678901'),
        );
        expect(res.text, equals('123.456.789-01'));
      },
    );

    test(
      'financeSummary reaproveita tarifa sem cobrança duplicada após desistência com substituto',
      () {
        final store = LocalAppStore();
        store.applySeed();
        store.signIn(name: 'Coordenador', role: UserRole.coordinator);
        final fare = store.eventById(SeedData.eventId)!.dailyFareCents;
        final day1 = store.daysForEvent(SeedData.eventId).first;

        // Etapa G: substituto adulto novo sem quitação não pode assumir a vaga.
        final blocked = store.markDesisted(
          allocationId: 'a1',
          substitute: const PassengerDraft(
            name: 'Substituto Teste',
            category: PassengerCategory.adult,
            dayIds: ['day-1'],
          ),
        );
        expect(blocked.ok, isFalse);
        expect(
          store
              .allocationsForEvent(SeedData.eventId)
              .any((a) => a.id == 'a1' && a.isActive),
          isTrue,
        );

        // Fluxo válido: dois passageiros quitados; um desiste e o outro assume.
        final beforePassages = store
            .passagesForEvent(SeedData.eventId)
            .map((p) => p.id)
            .toSet();
        expect(
          store
              .createPassage(
                eventId: SeedData.eventId,
                buyerName: 'Nestor H',
                paidCents: fare * 2,
                method: PaymentMethod.pix,
                confirmBypass: true,
                passengers: [
                  PassengerDraft(
                    name: 'Titular H',
                    category: PassengerCategory.adult,
                    dayIds: [day1.id],
                  ),
                  PassengerDraft(
                    name: 'Reserva H',
                    category: PassengerCategory.adult,
                    dayIds: [day1.id],
                  ),
                ],
                paymentAllocations: [
                  PaymentAllocationSpec(
                    passengerDraftIndex: 0,
                    dayId: day1.id,
                    amountCents: fare,
                  ),
                  PaymentAllocationSpec(
                    passengerDraftIndex: 1,
                    dayId: day1.id,
                    amountCents: fare,
                  ),
                ],
              )
              .ok,
          isTrue,
        );
        final passage = store
            .passagesForEvent(SeedData.eventId)
            .firstWhere((p) => !beforePassages.contains(p.id));
        final titularId = passage.passengerIds[0];
        final reservaId = passage.passengerIds[1];

        expect(
          store
              .allocate(
                passengerId: titularId,
                vehicleId: 'car-1',
                dayId: day1.id,
              )
              .ok,
          isTrue,
        );
        final allocationId = store
            .allocationsForVehicleDay('car-1', day1.id)
            .firstWhere((a) => a.passengerId == titularId)
            .id;

        final summaryBefore = store.financeSummary(SeedData.eventId);
        final res = store.markDesisted(
          allocationId: allocationId,
          substitute: PassengerDraft(
            name: 'Reserva H',
            category: PassengerCategory.adult,
            dayIds: [day1.id],
          ),
        );
        expect(res.ok, isTrue);

        final summaryAfter = store.financeSummary(SeedData.eventId);
        // Desistência operacional não reduz o esperado: titular e reserva
        // permanecem na lista da passagem. Recebidos inalterados; sem cobrança
        // duplicada (esperado não sobe).
        expect(summaryAfter.expectedCents, equals(summaryBefore.expectedCents));
        expect(summaryAfter.paidCents, equals(summaryBefore.paidCents));
        expect(store.passengerById(reservaId), isNotNull);
        expect(store.passengerById(titularId), isNotNull);
        expect(
          store.expectedCentsForPassage(store.passageById(passage.id)!),
          fare * 2,
        );
        final titularAllocAfter = store
            .allocationsForEvent(SeedData.eventId, activeOnly: false)
            .firstWhere((a) => a.id == allocationId);
        expect(titularAllocAfter.status, AllocationStatus.desisted);
      },
    );
  });
}
