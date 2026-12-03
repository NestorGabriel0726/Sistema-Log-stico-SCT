import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:transport_logistics/core/config/backend_mode.dart';
import 'package:transport_logistics/core/config/supabase_client.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/data/repositories/local_allocations_repository.dart';
import 'package:transport_logistics/data/repositories/local_check_in_repository.dart';
import 'package:transport_logistics/data/repositories/local_events_repository.dart';
import 'package:transport_logistics/data/repositories/local_passages_repository.dart';
import 'package:transport_logistics/data/repositories/local_passengers_repository.dart';
import 'package:transport_logistics/data/repositories/local_receipts_repository.dart';
import 'package:transport_logistics/data/repositories/local_vehicles_repository.dart';
import 'package:transport_logistics/data/repositories/supabase_allocations_repository.dart';
import 'package:transport_logistics/data/repositories/supabase_check_in_repository.dart';
import 'package:transport_logistics/data/repositories/supabase_events_repository.dart';
import 'package:transport_logistics/data/repositories/supabase_passages_repository.dart';
import 'package:transport_logistics/data/repositories/supabase_passengers_repository.dart';
import 'package:transport_logistics/data/repositories/supabase_receipts_repository.dart';
import 'package:transport_logistics/data/repositories/supabase_vehicles_repository.dart';
import 'package:transport_logistics/data/repositories/unavailable_events_repository.dart';
import 'package:transport_logistics/data/repositories/unavailable_operational_repositories.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/domain/repositories/repositories_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('modo local seleciona os 7 repositórios locais', () {
    final store = LocalAppStore();
    final container = ProviderContainer(
      overrides: [localStoreProvider.overrideWith((ref) => store)],
    );
    addTearDown(container.dispose);

    expect(
      container.read(eventsRepositoryProvider),
      isA<LocalEventsRepository>(),
    );
    expect(
      container.read(vehiclesRepositoryProvider),
      isA<LocalVehiclesRepository>(),
    );
    expect(
      container.read(passengersRepositoryProvider),
      isA<LocalPassengersRepository>(),
    );
    expect(
      container.read(passagesRepositoryProvider),
      isA<LocalPassagesRepository>(),
    );
    expect(
      container.read(allocationsRepositoryProvider),
      isA<LocalAllocationsRepository>(),
    );
    expect(
      container.read(checkInRepositoryProvider),
      isA<LocalCheckInRepository>(),
    );
    expect(
      container.read(receiptsRepositoryProvider),
      isA<LocalReceiptsRepository>(),
    );
  });

  test('modo Supabase com cliente seleciona os 7 repositórios Supabase', () {
    final store = LocalAppStore();
    final client = SupabaseClient(
      'https://example.supabase.co',
      'public-anon-key',
    );
    addTearDown(client.dispose);
    final container = ProviderContainer(
      overrides: [
        localStoreProvider.overrideWith((ref) => store),
        backendModeProvider.overrideWith((ref) => BackendMode.supabase),
        supabaseClientProvider.overrideWith((ref) => client),
      ],
    );
    addTearDown(container.dispose);

    expect(
      container.read(eventsRepositoryProvider),
      isA<SupabaseEventsRepository>(),
    );
    expect(
      container.read(vehiclesRepositoryProvider),
      isA<SupabaseVehiclesRepository>(),
    );
    expect(
      container.read(passengersRepositoryProvider),
      isA<SupabasePassengersRepository>(),
    );
    expect(
      container.read(passagesRepositoryProvider),
      isA<SupabasePassagesRepository>(),
    );
    expect(
      container.read(allocationsRepositoryProvider),
      isA<SupabaseAllocationsRepository>(),
    );
    expect(
      container.read(checkInRepositoryProvider),
      isA<SupabaseCheckInRepository>(),
    );
    expect(
      container.read(receiptsRepositoryProvider),
      isA<SupabaseReceiptsRepository>(),
    );
  });

  test(
    'modo Supabase sem cliente não faz fallback para LocalAppStore em nenhum provider operacional',
    () {
      final store = LocalAppStore();
      final container = ProviderContainer(
        overrides: [
          localStoreProvider.overrideWith((ref) => store),
          backendModeProvider.overrideWith((ref) => BackendMode.supabase),
          supabaseClientProvider.overrideWith((ref) => null),
        ],
      );
      addTearDown(container.dispose);

      expect(
        container.read(eventsRepositoryProvider),
        isA<UnavailableEventsRepository>(),
      );
      expect(
        container.read(vehiclesRepositoryProvider),
        isA<UnavailableVehiclesRepository>(),
      );
      expect(
        container.read(passengersRepositoryProvider),
        isA<UnavailablePassengersRepository>(),
      );
      expect(
        container.read(passagesRepositoryProvider),
        isA<UnavailablePassagesRepository>(),
      );
      expect(
        container.read(allocationsRepositoryProvider),
        isA<UnavailableAllocationsRepository>(),
      );
      expect(
        container.read(checkInRepositoryProvider),
        isA<UnavailableCheckInRepository>(),
      );
      expect(
        container.read(receiptsRepositoryProvider),
        isA<UnavailableReceiptsRepository>(),
      );
    },
  );

  test(
    'operações indisponíveis falham explicitamente sem tocar no LocalAppStore',
    () async {
      final store = LocalAppStore();
      store.signIn(name: 'Carlos', role: UserRole.coordinator);
      final eventId = store.listEvents().first.id;
      final vehiclesBefore = store.vehiclesForEvent(eventId).length;
      final passagesBefore = store.passagesForEvent(eventId).length;

      final container = ProviderContainer(
        overrides: [
          localStoreProvider.overrideWith((ref) => store),
          backendModeProvider.overrideWith((ref) => BackendMode.supabase),
          supabaseClientProvider.overrideWith((ref) => null),
        ],
      );
      addTearDown(container.dispose);

      final vehiclesRepo = container.read(vehiclesRepositoryProvider);
      await expectLater(
        vehiclesRepo.listVehicles(eventId),
        throwsA(isA<StateError>()),
      );
      await expectLater(
        vehiclesRepo.watchVehicles(eventId).first,
        throwsA(isA<StateError>()),
      );
      await expectLater(
        container.read(eventVehiclesProvider(eventId).future),
        throwsA(isA<StateError>()),
      );
      final addVeh = await vehiclesRepo.addVehicle(
        eventId: eventId,
        name: 'Ônibus Remoto',
        type: VehicleType.bus,
        physicalCapacity: 40,
        localCapacity: 40,
      );
      expect(addVeh.ok, isFalse);
      expect(addVeh.message, isNotEmpty);

      final passengersRepo = container.read(passengersRepositoryProvider);
      await expectLater(
        passengersRepo.listPassengers(eventId),
        throwsA(isA<StateError>()),
      );
      final updDays = await passengersRepo.updatePassengerDays(
        passengerId: 'p1',
        dayIds: const ['day-1'],
      );
      expect(updDays.ok, isFalse);

      final passagesRepo = container.read(passagesRepositoryProvider);
      await expectLater(
        passagesRepo.listPassages(eventId),
        throwsA(isA<StateError>()),
      );
      final addPay = await passagesRepo.addPayment(
        passageId: 'pass-1',
        extraCents: 1000,
        method: PaymentMethod.pix,
      );
      expect(addPay.ok, isFalse);
      final delPass = await passagesRepo.deletePassage(passageId: 'pass-1');
      expect(delPass.result.ok, isFalse);
      expect(delPass.orphanReceiptCandidates, isEmpty);

      final allocationsRepo = container.read(allocationsRepositoryProvider);
      await expectLater(
        allocationsRepo.listForEvent(eventId),
        throwsA(isA<StateError>()),
      );
      final alloc = await allocationsRepo.allocate(
        passengerId: 'p1',
        vehicleId: 'bus-1',
        dayId: 'day-1',
      );
      expect(alloc.ok, isFalse);

      final checkInRepo = container.read(checkInRepositoryProvider);
      await expectLater(
        checkInRepo.hasCheckIn('a1', 'outbound'),
        throwsA(isA<StateError>()),
      );
      final checkIn = await checkInRepo.performCheckIn('a1', 'outbound');
      expect(checkIn.ok, isFalse);

      final receiptsRepo = container.read(receiptsRepositoryProvider);
      final upload = await receiptsRepo.uploadReceipt(
        eventId: eventId,
        paymentId: 'pay-1',
        fileName: 'recibo.pdf',
        bytes: const [1, 2, 3],
        mimeType: 'application/pdf',
      );
      expect(upload.ok, isFalse);
      await expectLater(
        receiptsRepo.signedDownloadUrl('$eventId/pay-1/recibo.pdf'),
        throwsA(isA<StateError>()),
      );

      // Nenhuma gravação silenciosa atingiu o store local.
      expect(store.vehiclesForEvent(eventId).length, vehiclesBefore);
      expect(store.passagesForEvent(eventId).length, passagesBefore);
    },
  );

  test('modo local continua preservando seed e SharedPreferences', () async {
    final store = LocalAppStore();
    await store.hydrate();
    store.signIn(name: 'Carlos', role: UserRole.coordinator);

    final container = ProviderContainer(
      overrides: [localStoreProvider.overrideWith((ref) => store)],
    );
    addTearDown(container.dispose);

    final events = await container.read(eventsRepositoryProvider).listEvents();
    expect(events, isNotEmpty);
    final eventId = events.first.id;
    final vehicles = await container
        .read(vehiclesRepositoryProvider)
        .listVehicles(eventId);
    expect(vehicles, isNotEmpty);

    await store.flushPersist();
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('sct_local_state_v3'), isNotNull);
  });
}
