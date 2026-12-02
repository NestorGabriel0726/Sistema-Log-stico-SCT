import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';

/// Etapa P1 — mutações administrativas exigem [AppUser.canManageEvent].
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  LocalAppStore storeAs(UserRole? role, {String? vehicleId}) {
    final store = LocalAppStore();
    if (role != null) {
      store.signIn(
        name: 'User ${role.name}',
        role: role,
        assignedVehicleId: vehicleId,
      );
    }
    return store;
  }

  void expectDenied(StoreResult result) {
    expect(result.ok, isFalse);
    expect(
      result.message,
      anyOf('Sem permissão.', 'Apenas o coordenador pode excluir eventos.'),
    );
  }

  group('Etapa P1 — createEvent', () {
    test('coordenador cria evento', () {
      final store = storeAs(UserRole.coordinator);
      final before = store.listEvents().length;
      final res = store.createEvent(
        theme: 'P1 Novo',
        kind: EventKind.other,
        start: DateTime(2027, 2, 1),
        end: DateTime(2027, 2, 1),
        dailyFareCents: 1000,
      );
      expect(res.ok, isTrue);
      expect(store.listEvents().length, before + 1);
      expect(store.eventById(res.message), isNotNull);
    });

    for (final role in [
      UserRole.coordinatorHelper,
      UserRole.captain,
      UserRole.captainHelper,
    ]) {
      test('${role.name} não cria evento e estado intacto', () {
        final store = storeAs(
          role,
          vehicleId: role == UserRole.coordinatorHelper ? null : 'bus-1',
        );
        final beforeIds = store.listEvents().map((e) => e.id).toSet();
        final res = store.createEvent(
          theme: 'P1 Negado',
          kind: EventKind.other,
          start: DateTime(2027, 3, 1),
          end: DateTime(2027, 3, 1),
          dailyFareCents: 1000,
        );
        expectDenied(res);
        expect(store.listEvents().map((e) => e.id).toSet(), beforeIds);
        expect(store.listEvents().any((e) => e.theme == 'P1 Negado'), isFalse);
      });
    }

    test('sem usuário não cria evento', () {
      final store = storeAs(null);
      final before = store.listEvents().length;
      final res = store.createEvent(
        theme: 'P1 Anônimo',
        kind: EventKind.other,
        start: DateTime(2027, 4, 1),
        end: DateTime(2027, 4, 1),
        dailyFareCents: 1000,
      );
      expectDenied(res);
      expect(store.listEvents().length, before);
    });
  });

  group('Etapa P1 — updateEvent', () {
    test('coordenador atualiza tema', () {
      final store = storeAs(UserRole.coordinator);
      final event = store.eventById(SeedData.eventId)!;
      final res = store.updateEvent(event.copyWith(theme: 'Tema P1'));
      expect(res.ok, isTrue);
      expect(store.eventById(SeedData.eventId)!.theme, 'Tema P1');
    });

    for (final role in [
      UserRole.coordinatorHelper,
      UserRole.captain,
      UserRole.captainHelper,
    ]) {
      test('${role.name} não atualiza evento', () {
        final store = storeAs(
          role,
          vehicleId: role == UserRole.coordinatorHelper ? null : 'bus-1',
        );
        final before = store.eventById(SeedData.eventId)!;
        final res = store.updateEvent(before.copyWith(theme: 'Hack'));
        expectDenied(res);
        expect(store.eventById(SeedData.eventId)!.theme, before.theme);
      });
    }
  });

  group('Etapa P1 — deleteEvent', () {
    test('coordenador arquiva/exclui evento limpo', () {
      final store = storeAs(UserRole.coordinator);
      final created = store.createEvent(
        theme: 'Para excluir',
        kind: EventKind.other,
        start: DateTime(2027, 5, 1),
        end: DateTime(2027, 5, 1),
        dailyFareCents: 500,
      );
      expect(created.ok, isTrue);
      final id = created.message;
      final confirm = store.deleteEvent(id);
      expect(confirm.needsConfirm, isTrue);
      final done = store.deleteEvent(id, confirmed: true);
      expect(done.ok, isTrue);
      expect(store.eventById(id), isNull);
    });

    for (final role in [
      UserRole.coordinatorHelper,
      UserRole.captain,
      UserRole.captainHelper,
    ]) {
      test('${role.name} não exclui evento seed', () {
        final store = storeAs(
          role,
          vehicleId: role == UserRole.coordinatorHelper ? null : 'bus-1',
        );
        final before = store.eventById(SeedData.eventId);
        expect(before, isNotNull);
        final res = store.deleteEvent(SeedData.eventId, confirmed: true);
        expectDenied(res);
        expect(store.eventById(SeedData.eventId), isNotNull);
        expect(store.eventById(SeedData.eventId)!.theme, before!.theme);
      });
    }
  });

  group('Etapa P1 — updateEventCheckInSettings', () {
    test('coordenador altera flags', () {
      final store = storeAs(UserRole.coordinator);
      final res = store.updateEventCheckInSettings(
        eventId: SeedData.eventId,
        captainCheckinEnabled: false,
        helperCheckinEnabled: true,
      );
      expect(res.ok, isTrue);
      final event = store.eventById(SeedData.eventId)!;
      expect(event.captainCheckinEnabled, isFalse);
      expect(event.helperCheckinEnabled, isTrue);
    });

    for (final role in [
      UserRole.coordinatorHelper,
      UserRole.captain,
      UserRole.captainHelper,
    ]) {
      test('${role.name} não altera flags', () {
        final store = storeAs(
          role,
          vehicleId: role == UserRole.coordinatorHelper ? null : 'bus-1',
        );
        final before = store.eventById(SeedData.eventId)!;
        final res = store.updateEventCheckInSettings(
          eventId: SeedData.eventId,
          captainCheckinEnabled: !before.captainCheckinEnabled,
          helperCheckinEnabled: !before.helperCheckinEnabled,
        );
        expectDenied(res);
        final after = store.eventById(SeedData.eventId)!;
        expect(after.captainCheckinEnabled, before.captainCheckinEnabled);
        expect(after.helperCheckinEnabled, before.helperCheckinEnabled);
      });
    }
  });

  group('Etapa P1 — updateStaffPermissions / removeEventStaff', () {
    test('coordenador atualiza e remove membro de acesso (conta)', () {
      final store = storeAs(UserRole.coordinator);
      expect(
        store
            .assignEventAccessStaff(
              eventId: SeedData.eventId,
              userId: 'auth-captain-p1',
              fullName: 'Capitão Conta',
              role: UserRole.captain,
              assignedVehicleId: 'bus-1',
            )
            .ok,
        isTrue,
      );
      // Designação operacional permanece independente.
      expect(
        store
            .assignVehicleStaff(
              eventId: SeedData.eventId,
              vehicleId: 'bus-1',
              captainPassengerId: 'p1',
            )
            .ok,
        isTrue,
      );

      const id = 'auth-captain-p1';
      final updated = store.updateStaffPermissions(SeedData.eventId, id, {
        'can_view_financial': true,
        'can_manage_allocations': false,
      });
      expect(updated.ok, isTrue);
      final afterPerm = store
          .getEventTeam(SeedData.eventId)
          .firstWhere((m) => m.userId == id);
      expect(afterPerm.canViewFinancial, isTrue);
      expect(afterPerm.canManageAllocations, isFalse);

      final removed = store.removeEventStaff(SeedData.eventId, id);
      expect(removed.ok, isTrue);
      expect(
        store.getEventTeam(SeedData.eventId).any((m) => m.userId == id),
        isFalse,
      );
      // Remover conta NÃO limpa designação operacional (Etapa C).
      expect(store.vehicleById('bus-1')!.captainPassengerId, 'p1');
    });

    for (final role in [
      UserRole.coordinatorHelper,
      UserRole.captain,
      UserRole.captainHelper,
    ]) {
      test('${role.name} não altera permissões nem remove staff', () {
        final setup = storeAs(UserRole.coordinator);
        expect(
          setup
              .assignEventAccessStaff(
                eventId: SeedData.eventId,
                userId: 'auth-captain-deny',
                fullName: 'Capitão Conta',
                role: UserRole.captain,
                assignedVehicleId: 'bus-1',
              )
              .ok,
          isTrue,
        );
        const staffId = 'auth-captain-deny';
        final captain = setup
            .getEventTeam(SeedData.eventId)
            .firstWhere((m) => m.userId == staffId);
        final teamBefore = setup.getEventTeam(SeedData.eventId);

        setup.signIn(
          name: 'Attacker',
          role: role,
          assignedVehicleId: role == UserRole.coordinatorHelper
              ? null
              : 'bus-1',
        );

        final perm = setup.updateStaffPermissions(SeedData.eventId, staffId, {
          'can_view_financial': true,
        });
        expectDenied(perm);
        final rem = setup.removeEventStaff(SeedData.eventId, staffId);
        expectDenied(rem);

        final teamAfter = setup.getEventTeam(SeedData.eventId);
        expect(teamAfter.length, teamBefore.length);
        final still = teamAfter.firstWhere((m) => m.userId == staffId);
        expect(still.canViewFinancial, captain.canViewFinancial);
      });
    }
  });

  group('Etapa P1 — assignVehicleStaff', () {
    test('coordenador designa capitão', () {
      final store = storeAs(UserRole.coordinator);
      final res = store.assignVehicleStaff(
        eventId: SeedData.eventId,
        vehicleId: 'bus-2',
        captainPassengerId: 'p2',
      );
      expect(res.ok, isTrue);
      expect(store.vehicleById('bus-2')!.captainPassengerId, 'p2');
    });

    test('coordinatorHelper com canEditOperations ainda é recusado', () {
      final store = storeAs(UserRole.coordinatorHelper);
      expect(store.user!.canEditOperations, isTrue);
      expect(store.user!.canManageEvent, isFalse);
      final before = store.vehicleById('bus-1')!.captainPassengerId;
      final res = store.assignVehicleStaff(
        eventId: SeedData.eventId,
        vehicleId: 'bus-1',
        captainPassengerId: 'p1',
      );
      expectDenied(res);
      expect(store.vehicleById('bus-1')!.captainPassengerId, before);
    });

    for (final role in [UserRole.captain, UserRole.captainHelper]) {
      test('${role.name} não designa equipe', () {
        final store = storeAs(role, vehicleId: 'bus-1');
        final before = store.vehicleById('bus-1')!.captainPassengerId;
        final res = store.assignVehicleStaff(
          eventId: SeedData.eventId,
          vehicleId: 'bus-1',
          captainPassengerId: 'p1',
        );
        expectDenied(res);
        expect(store.vehicleById('bus-1')!.captainPassengerId, before);
      });
    }
  });

  group('Etapa P1 — operações de coordinatorHelper preservadas', () {
    test('helper ainda aloca com canEditOperations', () {
      final store = storeAs(UserRole.coordinator);
      // Garante passageiro pago no seed (já existe alocação); cria um livre.
      final created = store.createPassage(
        eventId: SeedData.eventId,
        buyerName: 'P1 Helper Ops',
        paidCents: 5000,
        method: PaymentMethod.pix,
        confirmBypass: true,
        paymentDate: CivilDate.parse('2026-10-08'),
        passengers: [
          PassengerDraft(
            name: 'Pax Helper Ops',
            category: PassengerCategory.adult,
            dayIds: const ['day-1'],
          ),
        ],
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: 'day-1',
            amountCents: 5000,
          ),
        ],
      );
      expect(created.ok, isTrue);
      final passage = store.passagesForEvent(SeedData.eventId).last;
      final passengerId = passage.passengerIds.single;

      store.signIn(name: 'Helper Ops', role: UserRole.coordinatorHelper);
      final alloc = store.allocate(
        passengerId: passengerId,
        vehicleId: 'bus-1',
        dayId: 'day-1',
      );
      expect(alloc.ok, isTrue, reason: alloc.message);
    });
  });
}
