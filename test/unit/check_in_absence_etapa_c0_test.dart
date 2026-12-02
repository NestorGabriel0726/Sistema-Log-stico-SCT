import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/repositories/supabase_check_in_repository.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  LocalAppStore signedStore({UserRole role = UserRole.coordinator}) {
    final store = LocalAppStore();
    store.signIn(
      name: role == UserRole.captain ? 'Capitão' : 'Carlos',
      role: role,
      assignedVehicleId:
          role == UserRole.captain || role == UserRole.captainHelper
          ? 'bus-1'
          : null,
    );
    return store;
  }

  group('estados do trecho', () {
    test('ida e volta pendentes sem registro', () {
      final store = signedStore();
      expect(
        store.checkInSegmentStatus('a1', 'OUTBOUND'),
        CheckInSegmentStatus.pending,
      );
      expect(
        store.checkInSegmentStatus('a1', 'RETURN'),
        CheckInSegmentStatus.pending,
      );
      expect(store.hasCheckIn('a1', 'OUTBOUND'), isFalse);
      expect(store.hasCheckIn('a1', 'RETURN'), isFalse);
    });

    test('ida confirmada e volta pendente', () {
      final store = signedStore();
      expect(store.performCheckIn('a1', 'OUTBOUND').ok, isTrue);
      expect(
        store.checkInSegmentStatus('a1', 'OUTBOUND'),
        CheckInSegmentStatus.attended,
      );
      expect(
        store.checkInSegmentStatus('a1', 'RETURN'),
        CheckInSegmentStatus.pending,
      );
    });

    test('ida pendente e volta confirmada', () {
      final store = signedStore();
      expect(store.performCheckIn('a1', 'RETURN').ok, isTrue);
      expect(
        store.checkInSegmentStatus('a1', 'OUTBOUND'),
        CheckInSegmentStatus.pending,
      );
      expect(
        store.checkInSegmentStatus('a1', 'RETURN'),
        CheckInSegmentStatus.attended,
      );
    });

    test('não embarcou na ida sem alterar a volta', () {
      final store = signedStore();
      expect(
        store
            .setCheckInOutcome(
              allocationId: 'a1',
              direction: 'OUTBOUND',
              outcome: CheckInOutcome.absent,
            )
            .ok,
        isTrue,
      );
      expect(
        store.checkInSegmentStatus('a1', 'OUTBOUND'),
        CheckInSegmentStatus.absent,
      );
      expect(
        store.checkInSegmentStatus('a1', 'RETURN'),
        CheckInSegmentStatus.pending,
      );
      expect(store.hasCheckIn('a1', 'OUTBOUND'), isFalse);
      // Passagem e pagamentos intactos.
      expect(store.passageById('pass-1')!.paidCents, 15000);
      expect(
        store.allocationsForEvent(SeedData.eventId).any((a) => a.id == 'a1'),
        isTrue,
      );
    });

    test('não retornou na volta sem alterar a ida', () {
      final store = signedStore();
      expect(store.performCheckIn('a1', 'OUTBOUND').ok, isTrue);
      expect(
        store
            .setCheckInOutcome(
              allocationId: 'a1',
              direction: 'RETURN',
              outcome: CheckInOutcome.absent,
            )
            .ok,
        isTrue,
      );
      expect(
        store.checkInSegmentStatus('a1', 'OUTBOUND'),
        CheckInSegmentStatus.attended,
      );
      expect(
        store.checkInSegmentStatus('a1', 'RETURN'),
        CheckInSegmentStatus.absent,
      );
    });

    test('comparecimento na ida e ausência na volta', () {
      final store = signedStore();
      expect(
        store
            .setCheckInOutcome(
              allocationId: 'a1',
              direction: 'OUTBOUND',
              outcome: CheckInOutcome.attended,
            )
            .ok,
        isTrue,
      );
      expect(
        store
            .setCheckInOutcome(
              allocationId: 'a1',
              direction: 'RETURN',
              outcome: CheckInOutcome.absent,
            )
            .ok,
        isTrue,
      );
      expect(
        store.checkInSegmentStatus('a1', 'OUTBOUND'),
        CheckInSegmentStatus.attended,
      );
      expect(
        store.checkInSegmentStatus('a1', 'RETURN'),
        CheckInSegmentStatus.absent,
      );
    });

    test('ausência na ida e comparecimento na volta', () {
      final store = signedStore();
      expect(
        store
            .setCheckInOutcome(
              allocationId: 'a1',
              direction: 'OUTBOUND',
              outcome: CheckInOutcome.absent,
            )
            .ok,
        isTrue,
      );
      expect(
        store
            .setCheckInOutcome(
              allocationId: 'a1',
              direction: 'RETURN',
              outcome: CheckInOutcome.attended,
            )
            .ok,
        isTrue,
      );
      expect(
        store.checkInSegmentStatus('a1', 'OUTBOUND'),
        CheckInSegmentStatus.absent,
      );
      expect(
        store.checkInSegmentStatus('a1', 'RETURN'),
        CheckInSegmentStatus.attended,
      );
    });

    test('correção de ausência para comparecimento', () {
      final store = signedStore();
      expect(
        store
            .setCheckInOutcome(
              allocationId: 'a1',
              direction: 'OUTBOUND',
              outcome: CheckInOutcome.absent,
            )
            .ok,
        isTrue,
      );
      expect(
        store
            .setCheckInOutcome(
              allocationId: 'a1',
              direction: 'OUTBOUND',
              outcome: CheckInOutcome.attended,
            )
            .ok,
        isTrue,
      );
      expect(
        store.checkInSegmentStatus('a1', 'OUTBOUND'),
        CheckInSegmentStatus.attended,
      );
      expect(store.checkInRecordFor('a1', 'RETURN'), isNull);
    });

    test('reversão para pendente', () {
      final store = signedStore();
      expect(
        store
            .setCheckInOutcome(
              allocationId: 'a1',
              direction: 'RETURN',
              outcome: CheckInOutcome.absent,
            )
            .ok,
        isTrue,
      );
      expect(store.revertCheckIn('a1', 'RETURN').ok, isTrue);
      expect(
        store.checkInSegmentStatus('a1', 'RETURN'),
        CheckInSegmentStatus.pending,
      );
      expect(
        store.checkInSegmentStatus('a1', 'OUTBOUND'),
        CheckInSegmentStatus.pending,
      );
    });
  });

  group('persistência e legado', () {
    test('persistência local após reinicialização', () async {
      SharedPreferences.setMockInitialValues({});
      final store = signedStore();
      expect(
        store
            .setCheckInOutcome(
              allocationId: 'a1',
              direction: 'OUTBOUND',
              outcome: CheckInOutcome.absent,
            )
            .ok,
        isTrue,
      );
      expect(store.performCheckIn('a1', 'RETURN').ok, isTrue);
      await store.flushPersist();

      final reloaded = LocalAppStore();
      await reloaded.hydrate();
      reloaded.signIn(name: 'Carlos', role: UserRole.coordinator);
      expect(
        reloaded.checkInSegmentStatus('a1', 'OUTBOUND'),
        CheckInSegmentStatus.absent,
      );
      expect(
        reloaded.checkInSegmentStatus('a1', 'RETURN'),
        CheckInSegmentStatus.attended,
      );
    });

    test('registro legado sem outcome é comparecimento', () {
      final legacy = CheckInRecord.fromJson({
        'allocationId': 'a1',
        'direction': 'OUTBOUND',
        'at': '2026-10-16T10:00:00.000',
      });
      expect(legacy.outcome, CheckInOutcome.attended);
      expect(legacy.segmentStatus, CheckInSegmentStatus.attended);
      expect(legacy.isAbsent, isFalse);
    });

    test('JSON com outcome absent round-trip', () {
      final original = CheckInRecord(
        allocationId: 'a9',
        direction: 'RETURN',
        at: DateTime(2026, 10, 16, 12),
        outcome: CheckInOutcome.absent,
      );
      final restored = CheckInRecord.fromJson(original.toJson());
      expect(restored.outcome, CheckInOutcome.absent);
      expect(restored.allocationId, 'a9');
      expect(restored.direction, 'RETURN');
    });
  });

  group('permissões e realocação', () {
    test('coordenador e ajudante podem registrar ausência', () {
      for (final role in [UserRole.coordinator, UserRole.coordinatorHelper]) {
        final store = signedStore(role: role);
        expect(
          store
              .setCheckInOutcome(
                allocationId: 'a1',
                direction: 'OUTBOUND',
                outcome: CheckInOutcome.absent,
              )
              .ok,
          isTrue,
        );
      }
    });

    test('capitão no próprio veículo pode; em outro não', () {
      final store = signedStore(role: UserRole.captain);
      // Garantir flag ligada no seed
      expect(store.eventById(SeedData.eventId)!.captainCheckinEnabled, isTrue);
      expect(
        store
            .setCheckInOutcome(
              allocationId: 'a1',
              direction: 'OUTBOUND',
              outcome: CheckInOutcome.absent,
            )
            .ok,
        isTrue,
      );
      final other = store.setCheckInOutcome(
        allocationId: 'a3',
        direction: 'OUTBOUND',
        outcome: CheckInOutcome.absent,
      );
      expect(other.ok, isFalse);
      expect(other.message, contains('veículo'));
    });

    test('realocação não transfere registros de check-in', () {
      final store = signedStore();
      final fare = store.eventById(SeedData.eventId)!.dailyFareCents;
      final before = store
          .passagesForEvent(SeedData.eventId)
          .map((p) => p.id)
          .toSet();
      expect(
        store
            .createPassage(
              eventId: SeedData.eventId,
              buyerName: 'C0 Realoc',
              paidCents: fare,
              method: PaymentMethod.pix,
              confirmBypass: true,
              passengers: const [
                PassengerDraft(
                  name: 'Passageiro C0',
                  category: PassengerCategory.adult,
                  dayIds: ['day-1'],
                ),
              ],
              paymentAllocations: [
                PaymentAllocationSpec(
                  passengerDraftIndex: 0,
                  dayId: 'day-1',
                  amountCents: fare,
                ),
              ],
            )
            .ok,
        isTrue,
      );
      final passage = store
          .passagesForEvent(SeedData.eventId)
          .firstWhere((p) => !before.contains(p.id));
      final passengerId = passage.passengerIds.first;
      expect(
        store
            .allocate(
              passengerId: passengerId,
              vehicleId: 'car-1',
              dayId: 'day-1',
            )
            .ok,
        isTrue,
      );
      final allocationId = store
          .allocationsForVehicleDay('car-1', 'day-1')
          .firstWhere((a) => a.passengerId == passengerId)
          .id;

      expect(
        store
            .setCheckInOutcome(
              allocationId: allocationId,
              direction: 'OUTBOUND',
              outcome: CheckInOutcome.absent,
            )
            .ok,
        isTrue,
      );
      expect(store.performCheckIn(allocationId, 'RETURN').ok, isTrue);

      final reloc = store.relocate(
        allocationId: allocationId,
        targetVehicleId: 'bus-2',
        confirmed: true,
      );
      expect(reloc.ok, isTrue);

      final newAlloc = store
          .allocationsForVehicleDay('bus-2', 'day-1')
          .firstWhere((a) => a.passengerId == passengerId && a.isActive);
      expect(
        store.checkInSegmentStatus(newAlloc.id, 'OUTBOUND'),
        CheckInSegmentStatus.pending,
      );
      expect(
        store.checkInSegmentStatus(newAlloc.id, 'RETURN'),
        CheckInSegmentStatus.pending,
      );
      // Registros antigos ficam na alocação inativa original.
      expect(
        store.checkInSegmentStatus(allocationId, 'OUTBOUND'),
        CheckInSegmentStatus.absent,
      );
    });
  });

  group('Supabase', () {
    test(
      'ausência remota delega para RPC set_checkin_outcome (sem bloqueio legado)',
      () async {
        final repo = SupabaseCheckInRepository(
          SupabaseClient('https://example.supabase.co', 'public-anon-key'),
        );
        final result = await repo.setCheckInOutcome(
          'x',
          'OUTBOUND',
          CheckInOutcome.absent,
        );
        // Sem backend conectado no teste unitário, falha de rede/cliente é esperada,
        // mas NÃO deve mais retornar a limitação legada de "não está disponível no modo remoto".
        expect(result.ok, isFalse);
        expect(result.message, isNot(contains('ainda não está disponível')));
      },
    );
  });
}
