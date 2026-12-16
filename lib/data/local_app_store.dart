import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../core/formatters.dart';
import '../core/utils/allocation_financial_gate.dart';
import '../core/utils/allocation_seat_occupancy.dart';
import '../core/utils/domain_calculations.dart';
import '../core/utils/passage_financial_calculator.dart';
import '../core/utils/passage_deletion_impact.dart' as passage_deletion;
import '../core/utils/passenger_removal_impact.dart' as passenger_removal;
import '../core/utils/payment_allocation_builder.dart';
import '../domain/authorization/authorization_models.dart';
import '../domain/authorization/operational_authorization_bridge.dart';
import '../domain/authorization/sct_permission.dart';
import '../domain/models.dart';
import 'seed_data.dart';

class LocalAppStore extends ChangeNotifier {
  static const _prefsKey = 'sct_local_state_v3';
  static const _prefsBackupKey = 'sct_local_state_v3_backup';
  static const _legacyV2Key = 'sct_local_state_v2';
  static const _legacyV2OrphanKey = 'sct_local_state_v2_orphan_backup';
  final _uuid = const Uuid();

  /// Etapa F: quando habilitado (AuthMode.supabase), mutações usam OperationGuard.
  OperationalAuthorizationBridge? _authBridge;

  AppUser? _user;
  List<TransportEvent> _events = [];
  List<EventDay> _days = [];
  List<Vehicle> _vehicles = [];
  List<VehicleDaySchedule> _vehicleDaySchedules = [];
  List<Passenger> _passengers = [];
  List<Allocation> _allocations = [];
  List<PassageGroup> _passages = [];
  List<CheckInRecord> _checkIns = [];
  List<PersonMemory> _people = [];
  List<ActivityEntry> _activity = [];
  bool _hydrated = false;
  String? _lastPersistError;
  bool _persistenceBlocked = false;
  bool _storageCorrupted = false;
  final List<String> _loadErrors = [];
  Future<void> _persistChain = Future<void>.value();

  /// Quando true, a próxima gravação falha de propósito (somente testes).
  @visibleForTesting
  bool failNextPersist = false;

  /// [applyOperationalSeed] fica falso quando o backend operacional já é
  /// o Supabase: o seed e o JSON local não entram na sessão como se fossem
  /// dados remotos. O arquivo em SharedPreferences não é apagado.
  LocalAppStore({bool applyOperationalSeed = true}) {
    if (applyOperationalSeed) applySeed();
  }

  /// Anexa/remove a ponte de autorização remota (não altera regras financeiras).
  void attachOperationalAuthorization(OperationalAuthorizationBridge? bridge) {
    _authBridge = bridge;
  }

  bool get _usesRemoteAuthGates => _authBridge?.enabled == true;

  /// `null` = permitido (seguir fluxo). Caso contrário, erro fail-closed.
  StoreResult? _denyUnless(
    SctPermission permission, {
    required String eventId,
    String? vehicleId,
  }) {
    if (!_usesRemoteAuthGates) return null;
    final bridge = _authBridge!;
    final result = bridge.guard.require(
      permission,
      eventId: eventId,
      vehicleId: vehicleId,
      context: bridge.readContext(),
    );
    return result.allowed ? null : result.toStoreResult();
  }

  StoreResult? _denyUnlessTripCheck({
    required String eventId,
    required String vehicleId,
    required String direction,
    required TripCheckOperation operation,
  }) {
    if (!_usesRemoteAuthGates) return null;
    final bridge = _authBridge!;
    final result = bridge.vehicleCheck.authorize(
      context: bridge.readContext(),
      eventId: eventId,
      vehicleId: vehicleId,
      direction: direction,
      operation: operation,
    );
    return result.allowed ? null : result.toStoreResult();
  }

  AppUser? get user => _user;
  List<CheckInRecord> get checkIns => List.unmodifiable(_checkIns);
  bool get hydrated => _hydrated;
  String? get lastPersistError => _lastPersistError;
  bool get persistenceBlocked => _persistenceBlocked;
  bool get storageCorrupted => _storageCorrupted;
  List<String> get loadErrors => List.unmodifiable(_loadErrors);

  void clearPersistError() {
    if (_lastPersistError == null) return;
    _lastPersistError = null;
    notifyListeners();
  }

  /// Desbloqueia explicitamente a persistência (por decisão intencional do operador).
  void unblockPersistence() {
    _persistenceBlocked = false;
    _storageCorrupted = false;
    _loadErrors.clear();
    _lastPersistError = null;
    notifyListeners();
  }

  void applySeed() {
    _events = [SeedData.demoEvent];
    _days = List.from(SeedData.days);
    _vehicles = List.from(SeedData.vehicles);
    _vehicleDaySchedules = [];
    _passengers = List.from(SeedData.passengers);
    _allocations = List.from(SeedData.allocations);
    _passages = List.from(SeedData.passages);
    _checkIns = [];
    _people = List.from(SeedData.people);
    _activity = List.from(SeedData.activities);
  }

  void _clearState() {
    _user = null;
    _events = [];
    _days = [];
    _vehicles = [];
    _vehicleDaySchedules = [];
    _passengers = [];
    _allocations = [];
    _passages = [];
    _checkIns = [];
    _people = [];
    _activity = [];
  }

  Future<void> hydrate() async {
    _loadErrors.clear();
    try {
      final prefs = await SharedPreferences.getInstance();
      var raw = prefs.getString(_prefsKey);
      if (raw == null) {
        final legacyV2 = prefs.getString(_legacyV2Key);
        if (legacyV2 != null) {
          await prefs.setString(_legacyV2OrphanKey, legacyV2);
          final legacyBackup = prefs.getString('sct_local_state_v2_backup');
          if (legacyBackup != null) {
            await prefs.setString('${_legacyV2OrphanKey}_copy', legacyBackup);
          }
          applySeed();
          _storageCorrupted = false;
          _persistenceBlocked = false;
          _loadErrors.clear();
          _lastPersistError = null;
          try {
            await _persist();
          } catch (e, st) {
            debugPrint('LocalAppStore: falha ao migrar v2→v3: $e\n$st');
          }
        }
      }
      raw = prefs.getString(_prefsKey);
      if (raw != null) {
        dynamic decoded;
        try {
          decoded = jsonDecode(raw);
        } catch (e, st) {
          debugPrint('LocalAppStore.hydrate: JSON corrompido: $e\n$st');
          _storageCorrupted = true;
          _persistenceBlocked = true;
          _loadErrors.add('JSON corrompido: $e');
          await prefs.setString(_prefsBackupKey, raw);
          _clearState();
          _lastPersistError =
              'Falha ao ler dados salvos (JSON corrompido). '
              'A gravação automática foi bloqueada para proteger o arquivo salvo.';
          _hydrated = true;
          notifyListeners();
          return;
        }

        if (decoded is! Map<String, dynamic>) {
          _storageCorrupted = true;
          _persistenceBlocked = true;
          _loadErrors.add('Estrutura inválida: raiz do JSON não é um objeto');
          await prefs.setString(_prefsBackupKey, raw);
          _clearState();
          _lastPersistError =
              'Formato de dados incompatível. A gravação foi bloqueada para proteger o arquivo salvo.';
          _hydrated = true;
          notifyListeners();
          return;
        }

        final errors = _fromMap(decoded);
        if (errors.isNotEmpty) {
          _loadErrors.addAll(errors);
          _storageCorrupted = true;
          _persistenceBlocked = true;
          await prefs.setString(_prefsBackupKey, raw);
          _lastPersistError =
              'Atenção: foram encontrados dados corrompidos no arquivo salvo. '
              'A gravação foi bloqueada para evitar descarte silencioso de registros.';
        } else {
          _storageCorrupted = false;
          _persistenceBlocked = false;
          _lastPersistError = null;
        }
      }
    } catch (e, st) {
      debugPrint('LocalAppStore.hydrate falhou: $e\n$st');
      _storageCorrupted = true;
      _persistenceBlocked = true;
      _loadErrors.add('Falha inesperada no hydrate: $e');
      _lastPersistError =
          'Não foi possível carregar os dados salvos neste aparelho. '
          'A gravação foi bloqueada para segurança.';
    }
    _hydrated = true;
    notifyListeners();
  }

  /// Aguarda a fila de gravações pendentes (útil em testes e ao sair da tela).
  Future<void> flushPersist() => _persistChain;

  /// Alinha a memória ao estado anterior quando a persistência falhou após
  /// `updatePassage`. Não agenda nova gravação (`_changed`), pois o disco
  /// já permanece com a versão antiga.
  void revertPassageInMemory({
    required PassageGroup passage,
    required List<Passenger> passengersSnapshot,
    List<Allocation>? allocationsToRestore,
    List<CheckInRecord>? checkInsToRestore,
  }) {
    final index = _passages.indexWhere((p) => p.id == passage.id);
    if (index < 0) return;

    final snapshotIds = passengersSnapshot.map((p) => p.id).toSet();
    _passengers.removeWhere(
      (p) => p.passageId == passage.id && !snapshotIds.contains(p.id),
    );
    for (final passenger in passengersSnapshot) {
      final pi = _passengers.indexWhere((p) => p.id == passenger.id);
      if (pi >= 0) {
        _passengers[pi] = passenger;
      } else {
        _passengers.add(passenger);
      }
    }
    _passages[index] = passage;

    if (allocationsToRestore != null) {
      for (final a in allocationsToRestore) {
        final ai = _allocations.indexWhere((x) => x.id == a.id);
        if (ai >= 0) {
          _allocations[ai] = a;
        } else {
          _allocations.add(a);
        }
      }
    }
    if (checkInsToRestore != null) {
      for (final c in checkInsToRestore) {
        final exists = _checkIns.any(
          (x) =>
              x.allocationId == c.allocationId &&
              x.direction == c.direction &&
              x.at == c.at,
        );
        if (!exists) {
          _checkIns.add(c);
        }
      }
    }
    notifyListeners();
  }

  /// Remove passagem criada em memória quando a persistência falhou.
  /// Não agenda gravação — o disco não chegou a receber o registro.
  void discardUnpersistedPassageInMemory(String passageId) {
    _passengers.removeWhere((p) => p.passageId == passageId);
    _passages.removeWhere((p) => p.id == passageId);
    notifyListeners();
  }

  /// Restaura passagem excluída em memória quando `flushPersist` falhou.
  /// Não agenda nova gravação — o disco permanece com a versão anterior.
  void restoreDeletedPassageInMemory({
    required PassageGroup passage,
    required List<Passenger> passengersSnapshot,
    List<Allocation>? allocationsToRestore,
    List<CheckInRecord>? checkInsToRestore,
  }) {
    final index = _passages.indexWhere((p) => p.id == passage.id);
    if (index >= 0) {
      _passages[index] = passage;
    } else {
      _passages.add(passage);
    }

    for (final passenger in passengersSnapshot) {
      final pi = _passengers.indexWhere((p) => p.id == passenger.id);
      if (pi >= 0) {
        _passengers[pi] = passenger;
      } else {
        _passengers.add(passenger);
      }
    }

    if (allocationsToRestore != null) {
      for (final a in allocationsToRestore) {
        final ai = _allocations.indexWhere((x) => x.id == a.id);
        if (ai >= 0) {
          _allocations[ai] = a;
        } else {
          _allocations.add(a);
        }
      }
    }
    if (checkInsToRestore != null) {
      for (final c in checkInsToRestore) {
        final exists = _checkIns.any(
          (x) =>
              x.allocationId == c.allocationId &&
              x.direction == c.direction &&
              x.at == c.at,
        );
        if (!exists) {
          _checkIns.add(c);
        }
      }
    }
    notifyListeners();
  }

  Future<void> _persist() async {
    if (_persistenceBlocked) {
      throw StateError(
        'Gravação em disco bloqueada para proteger dados salvos que falharam ao carregar.',
      );
    }
    if (failNextPersist) {
      failNextPersist = false;
      throw StateError('Falha simulada de persistência');
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsKey, jsonEncode(_toMap()));
  }

  void _changed() {
    notifyListeners();
    _persistChain = _persistChain.then((_) async {
      try {
        await _persist();
        if (_lastPersistError != null) {
          _lastPersistError = null;
          notifyListeners();
        }
      } catch (e, st) {
        debugPrint('LocalAppStore.persist falhou: $e\n$st');
        _lastPersistError = _persistenceBlocked
            ? 'Gravação bloqueada: dados corrompidos detectados no aparelho.'
            : 'Não foi possível salvar as alterações neste aparelho. Tente de novo.';
        notifyListeners();
      }
    });
  }

  Future<void> resetDemo() async {
    _persistenceBlocked = false;
    _storageCorrupted = false;
    _loadErrors.clear();
    _lastPersistError = null;
    applySeed();
    _changed();
    await flushPersist();
  }

  void signIn({
    required String name,
    required UserRole role,
    String? assignedVehicleId,
  }) {
    _user = AppUser(
      id: 'local-user',
      name: name,
      email: '${name.toLowerCase().replaceAll(' ', '.')}@demo.local',
      role: role,
      assignedVehicleId: assignedVehicleId,
    );
    _changed();
  }

  void signOut() {
    _user = null;
    _changed();
  }

  List<TransportEvent> listEvents({bool includeDeleted = false}) =>
      List.unmodifiable(_events.where((e) => includeDeleted || !e.isDeleted));

  TransportEvent? eventById(String id, {bool includeDeleted = false}) {
    for (final e in _events) {
      if (e.id == id && (includeDeleted || !e.isDeleted)) return e;
    }
    return null;
  }

  List<EventDay> daysForEvent(String eventId) =>
      _days.where((d) => d.eventId == eventId).toList()
        ..sort((a, b) => a.date.compareTo(b.date));

  List<Vehicle> vehiclesForEvent(String eventId) =>
      _vehicles.where((v) => v.eventId == eventId).toList();

  /// Programações de saída persistidas (somente leitura).
  List<VehicleDaySchedule> get vehicleDaySchedules =>
      List.unmodifiable(_vehicleDaySchedules);

  List<VehicleDaySchedule> schedulesForVehicle(String vehicleId) =>
      _vehicleDaySchedules.where((s) => s.vehicleId == vehicleId).toList();

  /// Retorna a programação de [vehicleId] em [dayId], ou null se ausente.
  VehicleDaySchedule? vehicleDaySchedule(String vehicleId, String dayId) {
    for (final s in _vehicleDaySchedules) {
      if (s.vehicleId == vehicleId && s.dayId == dayId) return s;
    }
    return null;
  }

  /// Minutos de saída, ou null quando não configurado (sem default).
  int? departureMinutesFor(String vehicleId, String dayId) =>
      vehicleDaySchedule(vehicleId, dayId)?.departureMinutes;

  /// Rótulo `HH:mm`, ou null quando não configurado.
  String? departureLabelFor(String vehicleId, String dayId) =>
      vehicleDaySchedule(vehicleId, dayId)?.departureLabel;

  List<Passenger> passengersForEvent(String eventId) =>
      _passengers.where((p) => p.eventId == eventId).toList();

  List<PassageGroup> passagesForEvent(String eventId) =>
      _passages.where((p) => p.eventId == eventId).toList();

  List<Allocation> allocationsForEvent(
    String eventId, {
    bool activeOnly = true,
  }) {
    final ids = passengersForEvent(eventId).map((p) => p.id).toSet();
    return _allocations
        .where(
          (a) => ids.contains(a.passengerId) && (!activeOnly || a.isActive),
        )
        .toList();
  }

  List<Allocation> allocationsForVehicleDay(String vehicleId, String dayId) {
    return _allocations
        .where((a) => a.vehicleId == vehicleId && a.dayId == dayId)
        .toList()
      ..sort((a, b) => a.position.compareTo(b.position));
  }

  List<Passenger> unallocatedOnDay(String eventId, String dayId) {
    final allocated = _allocations
        .where((a) => a.dayId == dayId && a.isActive)
        .map((a) => a.passengerId)
        .toSet();
    return passengersForEvent(eventId)
        .where((p) => p.dayIds.contains(dayId) && !allocated.contains(p.id))
        .toList();
  }

  Passenger? passengerById(String id) {
    for (final p in _passengers) {
      if (p.id == id) return p;
    }
    return null;
  }

  Vehicle? vehicleById(String id) {
    for (final v in _vehicles) {
      if (v.id == id) return v;
    }
    return null;
  }

  EventDay? dayById(String id) {
    for (final d in _days) {
      if (d.id == id) return d;
    }
    return null;
  }

  PassageGroup? passageById(String id) {
    for (final p in _passages) {
      if (p.id == id) return p;
    }
    return null;
  }

  List<VehicleDayStats> vehicleDayStats(String eventId) {
    final result = <VehicleDayStats>[];
    for (final vehicle in vehiclesForEvent(eventId)) {
      for (final day in daysForEvent(eventId)) {
        final count = _seatOccupancyForVehicleDay(vehicle.id, day.id);
        result.add(
          VehicleDayStats(
            vehicleId: vehicle.id,
            vehicleName: vehicle.name,
            dayId: day.id,
            dayLabel: day.label,
            occupied: count.occupiedSeats,
            capacity: vehicle.localCapacity,
            peopleTransported: count.peopleTransported,
            coloCount: count.coloCount,
          ),
        );
      }
    }
    return result;
  }

  SeatOccupancyCount _seatOccupancyForVehicleDay(
    String vehicleId,
    String dayId, {
    Set<String> excludePassengerIds = const {},
  }) {
    return countContextualSeatOccupancy(
      event: eventById(vehicleById(vehicleId)?.eventId ?? ''),
      activeAllocations: _allocations.where(
        (a) => a.vehicleId == vehicleId && a.dayId == dayId && a.isActive,
      ),
      resolvePassenger: passengerById,
      excludePassengerIds: excludePassengerIds,
    );
  }

  /// Snapshot das alocações para rollback em memória após falha de persistência.
  List<Allocation> allocationsSnapshot() =>
      _allocations.map((a) => a).toList(growable: false);

  /// Restaura alocações em memória sem agendar nova gravação.
  void restoreAllocationsInMemory(List<Allocation> snapshot) {
    _allocations
      ..clear()
      ..addAll(snapshot);
    notifyListeners();
  }

  Allocation? _activeAllocationForPassengerDay(
    String passengerId,
    String dayId,
  ) {
    for (final a in _allocations) {
      if (a.passengerId == passengerId && a.dayId == dayId && a.isActive) {
        return a;
      }
    }
    return null;
  }

  List<Allocation> _activeColoAllocationsForResponsible({
    required String responsiblePassengerId,
    required String dayId,
  }) {
    final result = <Allocation>[];
    for (final a in _allocations) {
      if (!a.isActive || a.dayId != dayId) continue;
      final p = passengerById(a.passengerId);
      if (p == null) continue;
      if (p.category != PassengerCategory.colo) continue;
      if (p.responsiblePassengerId != responsiblePassengerId) continue;
      result.add(a);
    }
    return result;
  }

  /// Grupo operacional (responsável + COLOs ativos) no dia da alocação.
  AllocationTravelGroup? travelGroupForAllocation(String allocationId) {
    final allocation = _allocations.cast<Allocation?>().firstWhere(
      (a) => a?.id == allocationId,
      orElse: () => null,
    );
    if (allocation == null || !allocation.isActive) return null;
    final passenger = passengerById(allocation.passengerId);
    if (passenger == null) return null;

    late final Passenger responsible;
    late final Allocation responsibleAllocation;
    if (passenger.category == PassengerCategory.colo) {
      final rid = passenger.responsiblePassengerId?.trim();
      if (rid == null || rid.isEmpty) return null;
      final resp = passengerById(rid);
      if (resp == null) return null;
      final respAlloc = _activeAllocationForPassengerDay(rid, allocation.dayId);
      if (respAlloc == null) return null;
      responsible = resp;
      responsibleAllocation = respAlloc;
    } else {
      responsible = passenger;
      responsibleAllocation = allocation;
    }

    final coloAllocs = _activeColoAllocationsForResponsible(
      responsiblePassengerId: responsible.id,
      dayId: allocation.dayId,
    );
    final members = <Allocation>[responsibleAllocation, ...coloAllocs];
    final seen = <String>{};
    final unique = <Allocation>[];
    for (final m in members) {
      if (seen.add(m.id)) unique.add(m);
    }

    var seats = 0;
    final names = <String>[];
    final passengerIds = <String>[];
    for (final m in unique) {
      final p = passengerById(m.passengerId);
      if (p == null) continue;
      passengerIds.add(p.id);
      names.add(p.name);
      if (p.occupiesSeatForEvent(eventById(responsible.eventId))) seats += 1;
    }

    return AllocationTravelGroup(
      dayId: allocation.dayId,
      vehicleId: responsibleAllocation.vehicleId,
      responsiblePassengerId: responsible.id,
      responsibleName: responsible.name,
      allocationIds: unique.map((a) => a.id).toList(),
      passengerIds: passengerIds,
      passengerNames: names,
      seatsOccupied: seats,
      peopleCount: unique.length,
    );
  }

  StoreResult? _unresolvedPassengerBlock({
    required String vehicleId,
    required String dayId,
  }) {
    final count = _seatOccupancyForVehicleDay(vehicleId, dayId);
    if (!count.hasUnresolvedPassenger) return null;
    return const StoreResult.error(
      'Inconsistência: há alocação ativa sem passageiro resolvido. '
      'Corrija os dados antes de alterar a capacidade.',
    );
  }

  StoreResult? _capacitySeatBlock({
    required Vehicle vehicle,
    required String dayId,
    required int additionalSeats,
    Set<String> excludePassengerIds = const {},
  }) {
    final unresolved = _unresolvedPassengerBlock(
      vehicleId: vehicle.id,
      dayId: dayId,
    );
    if (unresolved != null) return unresolved;
    final count = _seatOccupancyForVehicleDay(
      vehicle.id,
      dayId,
      excludePassengerIds: excludePassengerIds,
    );
    final nextSeats = count.occupiedSeats + additionalSeats;
    if (nextSeats > vehicle.localCapacity) {
      return StoreResult.error(
        'Veículo lotado neste dia (${vehicle.localCapacity} vagas locais).',
      );
    }
    if (nextSeats > vehicle.physicalCapacity) {
      return StoreResult.error(
        'Capacidade física esgotada neste dia '
        '(${vehicle.physicalCapacity} vagas físicas).',
      );
    }
    return null;
  }

  /// Valida substituto COLO pelo próprio vínculo (sem herdar responsável antigo).
  StoreResult? _validateSubstituteColoCoAllocation({
    required PassengerDraft substitute,
    required String vehicleId,
    required String dayId,
    required String passageId,
  }) {
    final fieldsErr = PassengerDomain.validateColoRequiredFields(
      birthDate: substitute.birthDate,
      documentType: substitute.documentType,
      documentNumber: substitute.documentNumber,
    );
    if (fieldsErr != null) return StoreResult.error(fieldsErr);
    final rid = substitute.responsiblePassengerId?.trim();
    final responsible = (rid == null || rid.isEmpty)
        ? null
        : passengerById(rid);
    final linkErr = PassengerDomain.validateColoResponsibleLink(
      coloPassengerId: substitute.id ?? 'substitute-colo',
      responsiblePassengerId: substitute.responsiblePassengerId,
      coloDayIds: substitute.dayIds.isEmpty ? [dayId] : substitute.dayIds,
      responsible: responsible,
      expectedPassageId: passageId,
    );
    if (linkErr != null) return StoreResult.error(linkErr);
    final respAlloc = _activeAllocationForPassengerDay(rid!, dayId);
    if (respAlloc == null) {
      return StoreResult.error(
        'Aloque primeiro o responsável (${responsible!.name}) neste dia '
        'antes de substituir por este Colo.',
      );
    }
    if (respAlloc.vehicleId != vehicleId) {
      final vName = vehicleById(respAlloc.vehicleId)?.name ?? 'outro veículo';
      return StoreResult.error(
        'O substituto Colo deve viajar no mesmo veículo do seu responsável '
        '(${responsible!.name} está em $vName).',
      );
    }
    return null;
  }

  StoreResult? _validateColoAllocationAgainstResponsible({
    required Passenger colo,
    required String vehicleId,
    required String dayId,
  }) {
    if (colo.category != PassengerCategory.colo) return null;
    final rid = colo.responsiblePassengerId?.trim();
    final linkErr = PassengerDomain.validateColoResponsibleLink(
      coloPassengerId: colo.id,
      responsiblePassengerId: colo.responsiblePassengerId,
      coloDayIds: colo.dayIds,
      responsible: (rid == null || rid.isEmpty) ? null : passengerById(rid),
      expectedPassageId: colo.passageId,
    );
    if (linkErr != null) return StoreResult.error(linkErr);
    final responsibleId = rid!;
    final responsible = passengerById(responsibleId)!;
    if (!colo.dayIds.contains(dayId)) {
      return const StoreResult.error('Este passageiro não viaja neste dia.');
    }
    if (!responsible.dayIds.contains(dayId)) {
      return const StoreResult.error(
        'O responsável não possui este dia nos dias de transporte.',
      );
    }
    final respAlloc = _activeAllocationForPassengerDay(responsibleId, dayId);
    if (respAlloc == null) {
      return StoreResult.error(
        'Aloque primeiro o responsável (${responsible.name}) neste dia '
        'antes de alocar o Colo.',
      );
    }
    if (respAlloc.vehicleId != vehicleId) {
      final vName = vehicleById(respAlloc.vehicleId)?.name ?? 'outro veículo';
      return StoreResult.error(
        'O Colo deve ser alocado no mesmo veículo do responsável '
        '(${responsible.name} está em $vName).',
      );
    }
    return null;
  }

  List<DayCount> passengersPerDay(String eventId) {
    return daysForEvent(eventId).map((d) {
      final count = passengersForEvent(
        eventId,
      ).where((p) => p.dayIds.contains(d.id)).length;
      return DayCount(dayId: d.id, label: d.label, passengers: count);
    }).toList();
  }

  int expectedCentsForPassenger(Passenger p, TransportEvent event) {
    return PassageFinancialCalculator.expectedCentsForPassenger(p, event);
  }

  /// Valor esperado contratado da passagem.
  ///
  /// Base: passageiros cadastrados na passagem × dias × tarifa, com isenção
  /// de Colo por idade na data do evento. Desistência/realocação operacional
  /// no veículo **não** reduzem este valor — só a remoção do passageiro da
  /// lista (ou exclusão da passagem).
  int expectedCentsForPassage(PassageGroup group) {
    final event = eventById(group.eventId);
    if (event == null) return 0;
    return PassageFinancialCalculator.expectedCentsForPassage(
      passage: group,
      event: event,
      passengerById: passengerById,
    );
  }

  FinancialStatus financialStatus(PassageGroup group) {
    final event = eventById(group.eventId);
    if (event == null) {
      final code = DomainCalculations.calculateFinancialStatus(
        expectedCents: 0,
        paidCents: group.paidCents,
      );
      return AppFormatters.fromCode(code);
    }
    return PassageFinancialCalculator.financialStatus(
      passage: group,
      event: event,
      passengerById: passengerById,
    );
  }

  final Map<String, List<EventStaffMember>> _eventStaff = {};

  FinanceSummary financeSummary(String eventId) {
    final event = eventById(eventId);
    if (event == null) {
      return const FinanceSummary(expectedCents: 0, paidCents: 0);
    }
    // Mesma base contratual de [expectedCentsForPassenger]: lista de
    // passageiros do evento, sem influenciar por desistência/realocação.
    var expected = 0;
    for (final p in passengersForEvent(eventId)) {
      expected += expectedCentsForPassenger(p, event);
    }
    final paid = _passages
        .where((g) => g.eventId == eventId)
        .fold<int>(0, (s, g) => s + g.paidCents);
    return FinanceSummary(expectedCents: expected, paidCents: paid);
  }

  /// Calcula os recebimentos separados por método de pagamento.
  ///
  /// - [pixCents]: soma dos [PaymentRecord] com método PIX.
  /// - [cashCents]: soma dos [PaymentRecord] com método Espécie.
  /// - [unknownCents]: `paidCents` de passagens sem nenhum [PaymentRecord]
  ///   (registros anteriores à funcionalidade de rastreamento por método).
  FinanceSummaryByMethod financeSummaryByMethod(String eventId) {
    var pix = 0;
    var cash = 0;
    var unknown = 0;
    for (final g in _passages.where((p) => p.eventId == eventId)) {
      if (g.paymentRecords.isEmpty) {
        // Passagem antiga — contabiliza paidCents sem método rastreado.
        unknown += g.paidCents;
      } else {
        for (final r in g.paymentRecords) {
          if (r.method == PaymentMethod.pix) {
            pix += r.amountCents;
          } else {
            cash += r.amountCents;
          }
        }
      }
    }
    return FinanceSummaryByMethod(
      pixCents: pix,
      cashCents: cash,
      unknownCents: unknown,
    );
  }

  List<ActivityEntry> activityForEvent(String eventId) =>
      _activity.where((a) => a.eventId == eventId).toList()
        ..sort((a, b) => b.at.compareTo(a.at));

  List<PersonMemory> suggestPeople(String query) {
    final q = query.trim().toLowerCase();
    if (q.length < 2) return const [];
    return _people.where((p) => p.fullName.toLowerCase().contains(q)).toList();
  }

  /// Resolve referência de responsável: id de draft da mesma operação → UUID.
  String? _resolveResponsiblePassengerId({
    required String? rawId,
    required Map<String, String> draftIdToRealId,
  }) {
    final rid = rawId?.trim();
    if (rid == null || rid.isEmpty) return null;
    return draftIdToRealId[rid] ?? rid;
  }

  Passenger? _passengerForColoLink({
    required String? responsiblePassengerId,
    required List<PassengerDraft> drafts,
    required int excludeIndex,
    String? passageId,
    String eventId = '',
  }) {
    final rid = responsiblePassengerId?.trim();
    if (rid == null || rid.isEmpty) return null;
    final persisted = passengerById(rid);
    if (persisted != null) return persisted;
    for (var j = 0; j < drafts.length; j++) {
      if (j == excludeIndex) continue;
      final other = drafts[j];
      if (other.id == rid) {
        return Passenger(
          id: rid,
          eventId: eventId,
          passageId: passageId ?? '',
          name: other.name.trim(),
          category: other.category,
          dayIds: List<String>.from(other.dayIds),
        );
      }
    }
    return null;
  }

  StoreResult? _validateColoLinks({
    required List<PassengerDraft> passengers,
    String? passageId,
    String eventId = '',
  }) {
    for (var i = 0; i < passengers.length; i++) {
      final d = passengers[i];
      if (d.category != PassengerCategory.colo) continue;
      final label = d.name.trim().isEmpty ? 'Colo' : d.name.trim();
      final fieldsErr = PassengerDomain.validateColoRequiredFields(
        birthDate: d.birthDate,
        documentType: d.documentType,
        documentNumber: d.documentNumber,
      );
      if (fieldsErr != null) {
        return StoreResult.error('$label: $fieldsErr');
      }
      final event = eventById(eventId);
      if (event == null || !_validColoContext(d.birthDate, event)) {
        return StoreResult.error('$label: data de nascimento incompatível com o início do evento.');
      }
      final coloId = d.id ?? 'draft_$i';
      final responsible = _passengerForColoLink(
        responsiblePassengerId: d.responsiblePassengerId,
        drafts: passengers,
        excludeIndex: i,
        passageId: passageId,
        eventId: eventId,
      );
      final err = PassengerDomain.validateColoResponsibleLink(
        coloPassengerId: coloId,
        responsiblePassengerId: d.responsiblePassengerId,
        coloDayIds: d.dayIds,
        responsible: responsible,
        expectedPassageId: passageId,
      );
      if (err != null) {
        return StoreResult.error('$label: $err');
      }
    }
    return null;
  }

  /// Impede encolher dias do responsável abaixo do necessário para COLOs.
  StoreResult? _validateResponsibleDayCoverage({
    required List<PassengerDraft> passengers,
  }) {
    final byId = <String, PassengerDraft>{};
    for (final d in passengers) {
      final id = d.id?.trim();
      if (id != null && id.isNotEmpty) byId[id] = d;
    }
    for (final colo in passengers) {
      if (colo.category != PassengerCategory.colo) continue;
      final rid = colo.responsiblePassengerId?.trim();
      if (rid == null || rid.isEmpty) continue;
      final responsible = byId[rid];
      if (responsible == null) continue;
      for (final dayId in colo.dayIds) {
        if (!responsible.dayIds.contains(dayId)) {
          final label = responsible.name.trim().isEmpty
              ? 'Responsável'
              : responsible.name.trim();
          return StoreResult.error(
            '$label: não é possível remover dias ainda utilizados '
                    'pelo Colo ${colo.name.trim().isEmpty ? '' : colo.name.trim()}.'
                .trim(),
          );
        }
      }
    }
    return null;
  }

  List<Passenger> _colosDependingOn(String passengerId) {
    return _passengers
        .where(
          (p) =>
              p.category == PassengerCategory.colo &&
              p.responsiblePassengerId == passengerId,
        )
        .toList();
  }

  StoreResult createEvent({
    required String theme,
    required EventKind kind,
    required DateTime start,
    required DateTime end,
    required int dailyFareCents,
    int minimumPayingAge = 6,
    DateTime? passageDeadline,
    DateTime? preliminaryListDeadline,
    DateTime? finalListDeadline,
  }) {
    if (!_canManageEvent()) {
      return const StoreResult.error('Sem permissão.');
    }
    if (theme.trim().isEmpty) return const StoreResult.error('Informe o tema.');
    if (end.isBefore(start)) {
      return const StoreResult.error('Data final inválida.');
    }
    if (minimumPayingAge < 0) {
      return const StoreResult.error('Idade mínima para cobrança inválida.');
    }
    final id = _uuid.v4();
    _events.add(
      TransportEvent(
        id: id,
        theme: theme.trim(),
        kind: kind,
        lifecycle: EventLifecycle.open,
        startDate: start,
        endDate: end,
        dailyFareCents: dailyFareCents,
        minimumPayingAge: minimumPayingAge,
        passageDeadline: passageDeadline,
        preliminaryListDeadline: preliminaryListDeadline,
        finalListDeadline: finalListDeadline,
      ),
    );
    final daysResult = _syncEventDays(id, start, end);
    if (!daysResult.ok) {
      _events.removeWhere((e) => e.id == id);
      return daysResult;
    }
    _log(id, 'Evento "$theme" criado.');
    _changed();
    return StoreResult.ok(id);
  }

  bool _validColoContext(DateTime? birthDate, TransportEvent event) =>
      birthDate != null && event.minimumPayingAge >= 0 &&
      !_dateOnly(birthDate).isAfter(_dateOnly(event.startDate));

  StoreResult? _eventContextBlock(TransportEvent old, TransportEvent updated) {
    if (updated.minimumPayingAge < 0) {
      return const StoreResult.error('Idade mínima para cobrança inválida.');
    }
    if (old.startDate == updated.startDate &&
        old.minimumPayingAge == updated.minimumPayingAge) {
      return null;
    }
    for (final p in _passengers.where((p) => p.eventId == old.id)) {
      if (p.category == PassengerCategory.colo && !_validColoContext(p.birthDate, updated)) {
        return StoreResult.error('${p.name}: data de nascimento incompatível com o início do evento.');
      }
    }
    // Preserve active allocations and explicit funding before changing dates
    // or the threshold. Neither payment records nor family links are rewritten.
    for (final v in vehiclesForEvent(old.id)) {
      for (final d in daysForEvent(old.id)) {
        final active = _allocations.where((a) => a.isActive && a.vehicleId == v.id && a.dayId == d.id);
        final count = countContextualSeatOccupancy(
          activeAllocations: active, resolvePassenger: passengerById, event: updated);
        if (count.hasUnresolvedPassenger) return const StoreResult.error('Dados operacionais incompletos.');
        for (final a in active) {
          final p = passengerById(a.passengerId)!;
          final passage = passageById(p.passageId);
          final before = AllocationFinancialGate.evaluate(passenger: p, dayId: d.id,
            dayLabel: d.label, event: old, passage: passage);
          final after = AllocationFinancialGate.evaluate(passenger: p, dayId: d.id,
            dayLabel: d.label, event: updated, passage: passage);
          if (after.pendingCents > before.pendingCents) {
            return const StoreResult.error('A alteração deixaria uma alocação sem cobertura financeira.');
          }
        }
        if (count.occupiedSeats > v.localCapacity || count.occupiedSeats > v.physicalCapacity) {
          return const StoreResult.error('A alteração ultrapassaria a capacidade do veículo.');
        }
      }
    }
    for (final p in _passengers.where((p) => p.eventId == old.id)) {
      if (p.isPayingForEvent(old) && !p.isPayingForEvent(updated)) {
        final passage = passageById(p.passageId);
        if (passage != null && passage.paymentRecords.any((r) =>
            (r.allocations ?? const <PaymentAllocation>[]).any((a) => a.passengerId == p.id && a.amountCents > 0))) {
          return const StoreResult.error('A alteração invalidaria destinações financeiras existentes.');
        }
      }
    }
    return null;
  }

  StoreResult updateEvent(TransportEvent updated) {
    if (!_canManageEvent()) {
      return const StoreResult.error('Sem permissão.');
    }
    final i = _events.indexWhere((e) => e.id == updated.id);
    if (i < 0) return const StoreResult.error('Evento não encontrado.');
    final old = _events[i];
    final contextBlock = _eventContextBlock(old, updated);
    if (contextBlock != null) return contextBlock;
    if (old.startDate != updated.startDate || old.endDate != updated.endDate) {
      final daysResult = _syncEventDays(
        updated.id,
        updated.startDate,
        updated.endDate,
      );
      if (!daysResult.ok) return daysResult;
    }
    _events[i] = updated;
    _log(updated.id, 'Configurações do evento atualizadas.');
    _changed();
    return const StoreResult.ok();
  }

  EventDeletionImpact describeEventDeletionImpact(String eventId) {
    final event = eventById(eventId, includeDeleted: true);
    final passengers = passengersForEvent(eventId);
    final passages = passagesForEvent(eventId);
    final vehicles = vehiclesForEvent(eventId);
    final allocations = allocationsForEvent(eventId, activeOnly: false);
    final checkIns = allocations
        .map((a) => _checkIns.where((c) => c.allocationId == a.id).length)
        .fold<int>(0, (sum, count) => sum + count);
    final paidCents = passages.fold<int>(0, (sum, p) => sum + p.paidCents);

    return EventDeletionImpact(
      eventTheme: event?.theme ?? '',
      passengerCount: passengers.length,
      passageCount: passages.length,
      vehicleCount: vehicles.length,
      allocationCount: allocations.length,
      checkInCount: checkIns,
      paidCents: paidCents,
      hasFinancialRecords: paidCents > 0,
    );
  }

  StoreResult deleteEvent(String eventId, {bool confirmed = false}) {
    if (!_canManageEvent()) {
      return const StoreResult.error(
        'Apenas o coordenador pode excluir eventos.',
      );
    }
    final index = _events.indexWhere((e) => e.id == eventId);
    if (index < 0) {
      return const StoreResult.error('Evento não encontrado.');
    }
    final impact = describeEventDeletionImpact(eventId);
    if (!confirmed) {
      final reason = impact.hasFinancialRecords
          ? 'Este evento possui ${AppFormatters.cents(impact.paidCents)} recebidos. A exclusão arquivará o evento com segurança para preservar os dados financeiros.'
          : 'Deseja realmente excluir este evento? Todos os vínculos sem histórico financeiro serão removidos.';
      return StoreResult.confirm(reason);
    }

    final event = _events[index];
    if (impact.hasFinancialRecords || impact.checkInCount > 0) {
      // Exclusão lógica (soft delete) para proteger integridade financeira e histórico
      _events[index] = event.copyWith(deletedAt: DateTime.now());
      _log(eventId, 'Evento "${event.theme}" arquivado (exclusão lógica).');
    } else {
      // Exclusão física limpa quando não há pagamentos ou histórico crítico
      _events.removeAt(index);
      _days.removeWhere((d) => d.eventId == eventId);
      final pIds = _passengers
          .where((p) => p.eventId == eventId)
          .map((p) => p.id)
          .toSet();
      _passengers.removeWhere((p) => p.eventId == eventId);
      _passages.removeWhere((p) => p.eventId == eventId);
      final vIds = _vehicles
          .where((v) => v.eventId == eventId)
          .map((v) => v.id)
          .toSet();
      _vehicles.removeWhere((v) => v.eventId == eventId);
      _vehicleDaySchedules.removeWhere((s) => vIds.contains(s.vehicleId));
      _allocations.removeWhere(
        (a) => pIds.contains(a.passengerId) || vIds.contains(a.vehicleId),
      );
      _log(eventId, 'Evento "${event.theme}" e dependências excluídos.');
    }
    _changed();
    return const StoreResult.ok();
  }

  /// Mantém IDs de dias cujas datas continuam no intervalo; só cria IDs novos
  /// para datas novas; bloqueia remoção de dias com dependências.
  StoreResult _syncEventDays(String eventId, DateTime start, DateTime end) {
    if (end.isBefore(start)) {
      return const StoreResult.error('Data final inválida.');
    }

    final existing = _days.where((d) => d.eventId == eventId).toList();
    final existingByDate = <DateTime, EventDay>{
      for (final d in existing) _dateOnly(d.date): d,
    };

    final desiredDates = <DateTime>[];
    var cursor = _dateOnly(start);
    final last = _dateOnly(end);
    while (!cursor.isAfter(last)) {
      desiredDates.add(cursor);
      cursor = cursor.add(const Duration(days: 1));
    }
    final desiredSet = desiredDates.toSet();

    for (final day in existing) {
      final key = _dateOnly(day.date);
      if (desiredSet.contains(key)) continue;
      final deps = _describeDayDependencies(eventId, day.id);
      if (deps != null) {
        return StoreResult.error(
          'Não é possível remover o dia ${day.label} (${AppFormatters.date(day.date)}): '
          'existem $deps. Reatribua ou remova esses vínculos antes de alterar as datas.',
        );
      }
    }

    final next = <EventDay>[];
    for (final date in desiredDates) {
      final kept = existingByDate[date];
      if (kept != null) {
        next.add(
          EventDay(
            id: kept.id,
            eventId: eventId,
            date: date,
            label: AppFormatters.weekday(date),
          ),
        );
      } else {
        next.add(
          EventDay(
            id: _uuid.v4(),
            eventId: eventId,
            date: date,
            label: AppFormatters.weekday(date),
          ),
        );
      }
    }

    _days
      ..removeWhere((d) => d.eventId == eventId)
      ..addAll(next);
    _pruneOrphanVehicleDaySchedules();
    return const StoreResult.ok();
  }

  DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

  /// Retorna descrição das dependências ou null se o dia puder ser removido.
  String? _describeDayDependencies(String eventId, String dayId) {
    final passengerCount = _passengers
        .where((p) => p.eventId == eventId && p.dayIds.contains(dayId))
        .length;
    final allocationCount = _allocations.where((a) {
      if (a.dayId != dayId) return false;
      final p = passengerById(a.passengerId);
      return p != null && p.eventId == eventId;
    }).length;

    // Pagamentos ficam na passagem (paidCents), não por dia; a dependência
    // financeira relevante para o dia é via passageiros daquele dia.
    if (passengerCount == 0 && allocationCount == 0) return null;

    final parts = <String>[];
    if (passengerCount > 0) {
      parts.add(
        passengerCount == 1
            ? '1 passageiro vinculado'
            : '$passengerCount passageiros vinculados',
      );
    }
    if (allocationCount > 0) {
      parts.add(
        allocationCount == 1 ? '1 alocação' : '$allocationCount alocações',
      );
    }
    return parts.join(' e ');
  }

  VehicleStop? stopById(String vehicleId, String stopId) {
    final v = vehicleById(vehicleId);
    if (v == null) return null;
    for (final s in v.stops) {
      if (s.id == stopId) return s;
    }
    return null;
  }

  List<Allocation> allocationsForStop(
    String vehicleId,
    String stopId, {
    bool activeOnly = true,
  }) {
    return _allocations
        .where(
          (a) =>
              a.vehicleId == vehicleId &&
              a.stopId == stopId &&
              (!activeOnly || a.isActive),
        )
        .toList();
  }

  StoreResult addVehicle({
    required String eventId,
    required String name,
    required VehicleType type,
    required int physicalCapacity,
    required int localCapacity,
    List<VehicleStop> stops = const [],
  }) {
    final remote = _denyUnless(SctPermission.createVehicles, eventId: eventId);
    if (remote != null) return remote;
    if (!_usesRemoteAuthGates && !_canEdit()) {
      return const StoreResult.error('Sem permissão.');
    }
    if (name.trim().isEmpty) {
      return const StoreResult.error('Informe o nome do veículo.');
    }
    if (localCapacity <= 0 || physicalCapacity <= 0) {
      return const StoreResult.error('Capacidade inválida.');
    }
    if (localCapacity > physicalCapacity) {
      return const StoreResult.error(
        'O limite local não pode ultrapassar a capacidade física.',
      );
    }
    final sortedStops = List<VehicleStop>.from(stops)
      ..sort((a, b) => a.sequence.compareTo(b.sequence));
    _vehicles.add(
      Vehicle(
        id: _uuid.v4(),
        eventId: eventId,
        name: name.trim(),
        type: type,
        physicalCapacity: physicalCapacity,
        localCapacity: localCapacity,
        stops: sortedStops,
      ),
    );
    _log(
      eventId,
      'Veículo "${name.trim()}" criado ($localCapacity vagas locais).',
    );
    _changed();
    return const StoreResult.ok();
  }

  StoreResult updateVehicle(
    Vehicle vehicle, {
    Map<String, String>? reassignStops,
  }) {
    if (!_canEdit()) return const StoreResult.error('Sem permissão.');
    final i = _vehicles.indexWhere((v) => v.id == vehicle.id);
    if (i < 0) return const StoreResult.error('Veículo não encontrado.');
    if (vehicle.localCapacity > vehicle.physicalCapacity) {
      return const StoreResult.error(
        'O limite local não pode ultrapassar a capacidade física.',
      );
    }
    final oldVehicle = _vehicles[i];
    if (vehicle.localCapacity < oldVehicle.localCapacity ||
        vehicle.physicalCapacity < oldVehicle.physicalCapacity) {
      for (final day in daysForEvent(vehicle.eventId)) {
        final seats = _seatOccupancyForVehicleDay(
          vehicle.id,
          day.id,
        ).occupiedSeats;
        if (seats > vehicle.localCapacity) {
          return StoreResult.error(
            'Não é possível reduzir o limite local: há $seats vaga(s) '
            'ocupada(s) em ${day.label}.',
          );
        }
        if (seats > vehicle.physicalCapacity) {
          return StoreResult.error(
            'Não é possível reduzir a capacidade física: há $seats vaga(s) '
            'ocupada(s) em ${day.label}.',
          );
        }
      }
    }
    final newStopIds = vehicle.stops.map((s) => s.id).toSet();
    final removedStops = oldVehicle.stops
        .where((s) => !newStopIds.contains(s.id))
        .toList();

    // Validate all remaps before touching any allocation. Otherwise an invalid
    // later stop can leave an earlier move visible after a rejected edit.
    final stopRemaps = <String, String>{};
    for (final removed in removedStops) {
      final activeWithStop = _allocations
          .where(
            (a) =>
                a.vehicleId == vehicle.id &&
                a.stopId == removed.id &&
                a.isActive,
          )
          .toList();
      if (activeWithStop.isNotEmpty) {
        final targetStopId = reassignStops?[removed.id];
        if (targetStopId == null || !newStopIds.contains(targetStopId)) {
          final count = activeWithStop.length;
          return StoreResult.error(
            'A parada "${removed.name}" possui $count passageiro(s) associado(s). '
            'Selecione uma parada de destino antes de removê-la.',
          );
        }
        stopRemaps[removed.id] = targetStopId;
      }
    }

    if (stopRemaps.isNotEmpty) {
      for (var j = 0; j < _allocations.length; j++) {
        final allocation = _allocations[j];
        if (allocation.vehicleId != vehicle.id || !allocation.isActive) {
          continue;
        }
        final targetStopId = stopRemaps[allocation.stopId];
        if (targetStopId != null) {
          _allocations[j] = allocation.copyWith(stopId: targetStopId);
        }
      }
    }

    final sortedStops = List<VehicleStop>.from(vehicle.stops)
      ..sort((a, b) => a.sequence.compareTo(b.sequence));
    _vehicles[i] = vehicle.copyWith(stops: sortedStops);
    _log(vehicle.eventId, 'Veículo "${vehicle.name}" atualizado.');
    _changed();
    return const StoreResult.ok();
  }

  /// Define ou atualiza o horário de saída de um veículo em um dia do evento.
  ///
  /// Proteção administrativa: [AppUser.canManageEvent].
  /// Unicidade: no máximo um registro por (`vehicleId`, `dayId`).
  StoreResult setVehicleDayDeparture({
    required String vehicleId,
    required String dayId,
    required int departureMinutes,
  }) {
    if (!_canManageEvent()) {
      return const StoreResult.error('Sem permissão.');
    }
    if (!VehicleDaySchedule.isValidDepartureMinutes(departureMinutes)) {
      return const StoreResult.error(
        'Horário de saída inválido. Informe um valor entre 00:00 e 23:59.',
      );
    }
    final vehicle = vehicleById(vehicleId);
    if (vehicle == null) {
      return const StoreResult.error('Veículo não encontrado.');
    }
    final day = dayById(dayId);
    if (day == null || day.eventId != vehicle.eventId) {
      return const StoreResult.error(
        'Dia do evento inválido para este veículo.',
      );
    }

    final schedule = VehicleDaySchedule(
      vehicleId: vehicleId,
      dayId: dayId,
      departureMinutes: departureMinutes,
    );
    final index = _vehicleDaySchedules.indexWhere(
      (s) => s.vehicleId == vehicleId && s.dayId == dayId,
    );
    if (index >= 0) {
      _vehicleDaySchedules[index] = schedule;
    } else {
      _vehicleDaySchedules.add(schedule);
    }
    _log(
      vehicle.eventId,
      'Horário de saída de ${vehicle.name} em ${day.label}: '
      '${schedule.departureLabel}.',
    );
    _changed();
    return const StoreResult.ok();
  }

  /// Remove a programação de saída do veículo no dia (sem inventar horário).
  StoreResult clearVehicleDayDeparture({
    required String vehicleId,
    required String dayId,
  }) {
    if (!_canManageEvent()) {
      return const StoreResult.error('Sem permissão.');
    }
    final vehicle = vehicleById(vehicleId);
    if (vehicle == null) {
      return const StoreResult.error('Veículo não encontrado.');
    }
    final before = _vehicleDaySchedules.length;
    _vehicleDaySchedules.removeWhere(
      (s) => s.vehicleId == vehicleId && s.dayId == dayId,
    );
    if (_vehicleDaySchedules.length == before) {
      return const StoreResult.ok();
    }
    final day = dayById(dayId);
    _log(
      vehicle.eventId,
      'Horário de saída de ${vehicle.name}'
      '${day != null ? ' em ${day.label}' : ''} removido.',
    );
    _changed();
    return const StoreResult.ok();
  }

  void _pruneOrphanVehicleDaySchedules() {
    final vehicleIds = _vehicles.map((v) => v.id).toSet();
    final dayIds = _days.map((d) => d.id).toSet();
    _vehicleDaySchedules.removeWhere(
      (s) => !vehicleIds.contains(s.vehicleId) || !dayIds.contains(s.dayId),
    );
  }

  StoreResult assignVehicleStaff({
    required String eventId,
    required String vehicleId,
    String? captainPassengerId,
    String? helperPassengerId,
  }) {
    if (_usesRemoteAuthGates) {
      final needCaptain = captainPassengerId != null;
      final needHelper = helperPassengerId != null;
      if (needCaptain) {
        final d = _denyUnless(SctPermission.designateCaptain, eventId: eventId);
        if (d != null) return d;
      }
      if (needHelper) {
        final d = _denyUnless(SctPermission.designateHelper, eventId: eventId);
        if (d != null) return d;
      }
      if (!needCaptain && !needHelper) {
        // Limpar designações: exige autoridade de designação de capitão.
        final d = _denyUnless(SctPermission.designateCaptain, eventId: eventId);
        if (d != null) return d;
      }
    } else if (!_canManageEvent()) {
      return const StoreResult.error('Sem permissão.');
    }
    final vIndex = _vehicles.indexWhere(
      (v) => v.id == vehicleId && v.eventId == eventId,
    );
    if (vIndex == -1) return const StoreResult.error('Veículo não encontrado.');
    if (captainPassengerId != null &&
        helperPassengerId != null &&
        captainPassengerId == helperPassengerId) {
      return const StoreResult.error(
        'O mesmo passageiro não pode ser capitão e ajudante simultaneamente.',
      );
    }
    final v = _vehicles[vIndex];
    final captain = captainPassengerId != null
        ? passengerById(captainPassengerId)
        : null;
    final helper = helperPassengerId != null
        ? passengerById(helperPassengerId)
        : null;

    // Desvincular de outros veículos do mesmo evento
    for (var i = 0; i < _vehicles.length; i++) {
      if (_vehicles[i].eventId == eventId && _vehicles[i].id != vehicleId) {
        var updated = _vehicles[i];
        if (captainPassengerId != null &&
            updated.captainPassengerId == captainPassengerId) {
          updated = updated.copyWith(clearCaptain: true);
        }
        if (helperPassengerId != null &&
            updated.helperPassengerId == helperPassengerId) {
          updated = updated.copyWith(clearHelper: true);
        }
        _vehicles[i] = updated;
      }
    }

    _vehicles[vIndex] = v.copyWith(
      clearCaptain: captainPassengerId == null,
      captainPassengerId: captainPassengerId,
      captainName: captain?.name,
      clearHelper: helperPassengerId == null,
      helperPassengerId: helperPassengerId,
      helperName: helper?.name,
    );

    // Etapa C: designação operacional NÃO cria EventStaffMember / permissões.
    // Autorização de conta é gerenciada separadamente (access assignments).

    _log(eventId, 'Equipe operacional do veículo "${v.name}" atualizada.');
    _changed();
    return const StoreResult.ok();
  }

  /// Atribuição de acesso por identidade autenticada (Etapa C).
  ///
  /// Não altera [Vehicle.captainPassengerId] / helper — designação operacional
  /// permanece em [assignVehicleStaff].
  StoreResult assignEventAccessStaff({
    required String eventId,
    required String userId,
    required String fullName,
    required UserRole role,
    String? assignedVehicleId,
    String email = '',
    bool canManageAllocations = true,
    bool canViewFinancial = false,
  }) {
    if (!_canManageEvent()) {
      return const StoreResult.error('Sem permissão.');
    }
    final id = userId.trim();
    if (id.isEmpty) {
      return const StoreResult.error('Identidade de usuário obrigatória.');
    }
    if (role == UserRole.coordinatorHelper) {
      canViewFinancial = true;
    }
    final staff = List<EventStaffMember>.from(getEventTeam(eventId));
    staff.removeWhere((s) => s.userId == id);
    final vehicleName = assignedVehicleId == null
        ? null
        : vehicleById(assignedVehicleId)?.name;
    staff.add(
      EventStaffMember(
        userId: id,
        fullName: fullName,
        email: email,
        role: role,
        assignedVehicleId: assignedVehicleId,
        assignedVehicleName: vehicleName,
        canManageAllocations: canManageAllocations,
        canViewFinancial: canViewFinancial,
      ),
    );
    _eventStaff[eventId] = staff;
    _changed();
    return const StoreResult.ok();
  }

  List<EventStaffMember> getEventTeam(String eventId) {
    final list = _eventStaff[eventId] ?? [];
    if (list.isEmpty) {
      final coord = EventStaffMember(
        userId: _user?.id ?? 'local-coord',
        fullName: _user?.name ?? 'Coordenador Principal',
        email: _user?.email ?? 'coordenador@sct.local',
        role: UserRole.coordinator,
        canManageAllocations: true,
        canViewFinancial: true,
      );
      _eventStaff[eventId] = [coord];
      return [coord];
    }
    return List.unmodifiable(list);
  }

  StoreResult updateStaffPermissions(
    String eventId,
    String userId,
    Map<String, bool> permissions,
  ) {
    if (!_canManageEvent()) {
      return const StoreResult.error('Sem permissão.');
    }
    final staff = List<EventStaffMember>.from(getEventTeam(eventId));
    final i = staff.indexWhere(
      (s) => s.userId == userId || s.personId == userId,
    );
    if (i == -1) return const StoreResult.error('Membro não encontrado.');
    var m = staff[i];
    if (permissions.containsKey('can_manage_allocations')) {
      m = m.copyWith(
        canManageAllocations: permissions['can_manage_allocations']!,
      );
    }
    if (permissions.containsKey('can_view_financial')) {
      m = m.copyWith(canViewFinancial: permissions['can_view_financial']!);
    }
    staff[i] = m;
    _eventStaff[eventId] = staff;
    _changed();
    return const StoreResult.ok();
  }

  StoreResult removeEventStaff(String eventId, String userId) {
    if (!_canManageEvent()) {
      return const StoreResult.error('Sem permissão.');
    }
    final staff = List<EventStaffMember>.from(getEventTeam(eventId));
    final member = staff.cast<EventStaffMember?>().firstWhere(
      (s) => s?.userId == userId || s?.personId == userId,
      orElse: () => null,
    );
    if (member == null) {
      return const StoreResult.error('Membro não encontrado.');
    }
    if (member.role == UserRole.coordinator) {
      final coordinators = staff
          .where((s) => s.role == UserRole.coordinator)
          .length;
      if (coordinators <= 1) {
        return const StoreResult.error(
          'Não é possível remover o único coordenador do evento.',
        );
      }
    }
    staff.removeWhere((s) => s.userId == userId || s.personId == userId);
    _eventStaff[eventId] = staff;
    _clearVehicleDesignationForRemovedStaff(eventId, member);
    _changed();
    return const StoreResult.ok();
  }

  /// Etapa C: remover atribuição de conta NÃO limpa designação operacional
  /// do veículo (e o inverso também não se aplica).
  void _clearVehicleDesignationForRemovedStaff(String _, EventStaffMember __) {
    // no-op proposital — ver AccessAssignment / PermissionResolver
  }

  StoreResult updateEventCheckInSettings({
    required String eventId,
    required bool captainCheckinEnabled,
    required bool helperCheckinEnabled,
  }) {
    if (!_canManageEvent()) {
      return const StoreResult.error('Sem permissão.');
    }
    final i = _events.indexWhere((e) => e.id == eventId);
    if (i == -1) return const StoreResult.error('Evento não encontrado.');
    _events[i] = _events[i].copyWith(
      captainCheckinEnabled: captainCheckinEnabled,
      helperCheckinEnabled: helperCheckinEnabled,
    );
    _log(eventId, 'Configurações de check-in da equipe atualizadas.');
    _changed();
    return const StoreResult.ok();
  }

  StoreResult? _validatePassageInput({
    required TransportEvent event,
    required String buyerName,
    required List<PassengerDraft> passengers,
    bool confirmBypass = false,
    bool enforceDeadline = true,
    CivilDate? registrationDate,
    String? passageId,
  }) {
    if (buyerName.trim().isEmpty) {
      return const StoreResult.error('Informe o comprador.');
    }
    if (passengers.isEmpty) {
      return const StoreResult.error('Inclua ao menos um passageiro.');
    }
    // Etapa 2.5: o prazo usa a data civil informada (registrationDate),
    // não DateTime.now() do dispositivo.
    if (enforceDeadline &&
        event.isAfterPassageDeadline(registrationDate) &&
        !confirmBypass) {
      return const StoreResult.confirm(
        'O prazo de passagens já passou. Registrar mesmo assim? A exceção será gravada no histórico.',
      );
    }
    for (final d in passengers) {
      if (d.name.trim().isEmpty) {
        return const StoreResult.error('Nome do passageiro obrigatório.');
      }
      if (d.dayIds.isEmpty) {
        return StoreResult.error('${d.name}: selecione os dias de viagem.');
      }
      if ((d.category == PassengerCategory.minor ||
              d.category == PassengerCategory.student) &&
          (d.responsibleName == null || d.responsibleName!.trim().isEmpty)) {
        return StoreResult.error('${d.name}: informe o responsável.');
      }
    }
    final coloErr = _validateColoLinks(
      passengers: passengers,
      passageId: passageId,
      eventId: event.id,
    );
    if (coloErr != null) return coloErr;
    final daysErr = _validateResponsibleDayCoverage(passengers: passengers);
    if (daysErr != null) return daysErr;
    return null;
  }

  StoreResult createPassage({
    required String eventId,
    required String buyerName,
    required int paidCents,
    required PaymentMethod method,
    required List<PassengerDraft> passengers,
    List<String> receiptNotes = const [],
    List<String> receiptPaths = const [],
    String? receiptPath,
    String? receiptFileName,
    bool confirmBypass = false,
    CivilDate? registrationDate,
    CivilDate? paymentDate,
    String? payerId,
    String? payerNameSnapshot,
    List<PaymentAllocationSpec>? paymentAllocations,
  }) {
    final remote = _denyUnless(
      SctPermission.registerPassages,
      eventId: eventId,
    );
    if (remote != null) return remote;
    if (!_usesRemoteAuthGates && !_canEdit()) {
      return const StoreResult.error('Sem permissão.');
    }
    final event = eventById(eventId);
    if (event == null) return const StoreResult.error('Evento não encontrado.');
    final afterDeadline = event.isAfterPassageDeadline(registrationDate);
    final passageId = _uuid.v4();
    final validation = _validatePassageInput(
      event: event,
      buyerName: buyerName,
      passengers: passengers,
      confirmBypass: confirmBypass,
      registrationDate: registrationDate,
      passageId: passageId,
    );
    if (validation != null) return validation;
    final eventDayIds = daysForEvent(eventId).map((day) => day.id).toSet();
    for (final draft in passengers) {
      if (draft.dayIds.any((id) => !eventDayIds.contains(id))) {
        return StoreResult.error('${draft.name}: dia do evento inválido.');
      }
    }
    final ids = <String>[];
    final createdByDraftIndex = <int, Passenger>{};
    // Mapeia ids temporários de draft → UUID reais para preservar vínculo COLO.
    final draftIdToRealId = <String, String>{};
    for (var i = 0; i < passengers.length; i++) {
      final d = passengers[i];
      final pid = _uuid.v4();
      ids.add(pid);
      final draftKey = d.id?.trim();
      if (draftKey != null && draftKey.isNotEmpty) {
        draftIdToRealId[draftKey] = pid;
      }
    }
    for (var i = 0; i < passengers.length; i++) {
      final d = passengers[i];
      final pid = ids[i];
      final resolvedResponsibleId = _resolveResponsiblePassengerId(
        rawId: d.responsiblePassengerId,
        draftIdToRealId: draftIdToRealId,
      );
      final passenger = Passenger(
        id: pid,
        eventId: eventId,
        passageId: passageId,
        name: d.name.trim(),
        documentType: d.documentType,
        documentNumber: d.documentNumber,
        birthDate: d.birthDate,
        category: d.category,
        responsibleName: d.responsibleName,
        responsiblePassengerId: resolvedResponsibleId,
        dayIds: d.dayIds.toSet().toList(),
      );
      createdByDraftIndex[i] = passenger;
    }

    List<PaymentRecord> records = const [];
    if (paidCents > 0) {
      final daysById = {for (final d in daysForEvent(eventId)) d.id: d};
      final specs = paymentAllocations ?? const <PaymentAllocationSpec>[];
      final positiveSpecs = specs.where((s) => s.amountCents > 0).toList();
      final destinedSum = positiveSpecs.fold<int>(
        0,
        (sum, s) => sum + s.amountCents,
      );
      if (destinedSum > paidCents) {
        return StoreResult.error(
          'A soma das destinações ($destinedSum) ultrapassa o valor '
          'recebido da transação ($paidCents).',
        );
      }
      final built = buildPaymentAllocations(
        specs: positiveSpecs,
        passengersById: {for (final p in createdByDraftIndex.values) p.id: p},
        passengersByDraftIndex: createdByDraftIndex,
        daysById: daysById,
        allowedPassengerIds: ids.toSet(),
        event: event,
      );
      if (built.error != null) {
        return StoreResult.error(built.error!);
      }
      try {
        records = [
          PaymentRecord(
            id: _uuid.v4(),
            amountCents: paidCents,
            method: method,
            receiptPath: receiptPath,
            receiptFileName: receiptFileName,
            notes: receiptNotes.isNotEmpty ? receiptNotes.first : null,
            paymentDate: paymentDate,
            payerId: payerId,
            payerNameSnapshot: (payerNameSnapshot ?? buyerName).trim().isEmpty
                ? buyerName.trim()
                : (payerNameSnapshot ?? buyerName).trim(),
            allocations: built.allocations,
          ),
        ];
      } on ArgumentError catch (e) {
        return StoreResult.error(e.message?.toString() ?? e.toString());
      }
    }

    final allReceiptPaths = <String>[
      ...{...receiptPaths, if (receiptPath != null) receiptPath},
    ];
    final passage = PassageGroup(
      id: passageId,
      eventId: eventId,
      buyerName: buyerName.trim(),
      passengerIds: ids,
      paidCents: paidCents,
      paymentMethod: method,
      receiptNotes: receiptNotes,
      createdAt: DateTime.now(),
      registrationDate: registrationDate,
      deadlineBypass: afterDeadline,
      paymentRecords: records,
      receiptPaths: allReceiptPaths,
    );
    // Só publique passageiros, sugestões e passagem após validar o pagamento.
    _passengers.addAll(createdByDraftIndex.values);
    for (final passenger in createdByDraftIndex.values) {
      _rememberPerson(passenger);
    }
    _passages.add(passage);
    _log(
      eventId,
      'Passagem de ${buyerName.trim()} (${ids.length} passageiro(s))'
      '${afterDeadline ? ' — após o prazo (exceção)' : ''}.',
    );
    _changed();
    return const StoreResult.ok();
  }

  /// Indica se [path] ainda é referenciado por alguma passagem ou pagamento.
  bool isReceiptPathReferenced(String path, {String? excludingPassageId}) {
    for (final p in _passages) {
      if (excludingPassageId != null && p.id == excludingPassageId) continue;
      if (p.receiptPaths.contains(path)) return true;
      for (final r in p.paymentRecords) {
        if (r.receiptPath == path) return true;
      }
    }
    return false;
  }

  /// Análise de impacto da remoção individual de passageiro (Etapa E2).
  passenger_removal.PassengerRemovalImpact? describePassengerRemovalImpact({
    required String passageId,
    required String passengerId,
  }) {
    final passage = passageById(passageId);
    final passenger = passengerById(passengerId);
    if (passage == null || passenger == null) return null;
    final event = eventById(passage.eventId);
    if (event == null) return null;
    final dayLabels = {
      for (final d in daysForEvent(passage.eventId)) d.id: d.label,
    };
    return passenger_removal.describePassengerRemovalImpact(
      passenger: passenger,
      passage: passage,
      expectedCents: expectedCentsForPassenger(passenger, event),
      allocations: List<Allocation>.from(_allocations),
      vehicles: vehiclesForEvent(passage.eventId),
      dayLabelsById: dayLabels,
      checkIns: List<CheckInRecord>.from(_checkIns),
    );
  }

  /// Resultado da remoção segura: mensagem + paths candidatos a limpeza física.
  ({StoreResult result, List<String> orphanReceiptCandidates})
  removePassengerFromPassage({
    required String passageId,
    required String passengerId,
  }) {
    if (!_canEdit()) {
      return (
        result: const StoreResult.error('Sem permissão.'),
        orphanReceiptCandidates: const [],
      );
    }
    final impact = describePassengerRemovalImpact(
      passageId: passageId,
      passengerId: passengerId,
    );
    if (impact == null) {
      return (
        result: const StoreResult.error(
          'Passageiro ou passagem não encontrados.',
        ),
        orphanReceiptCandidates: const [],
      );
    }
    if (!impact.canRemove) {
      return (
        result: StoreResult.error(
          impact.blockMessages.isEmpty
              ? 'Remoção bloqueada.'
              : impact.blockMessages.join('\n'),
        ),
        orphanReceiptCandidates: const [],
      );
    }

    final dependentColos = _colosDependingOn(
      passengerId,
    ).where((p) => p.passageId == passageId).toList();
    if (dependentColos.isNotEmpty) {
      final names = dependentColos.map((p) => p.name).join(', ');
      return (
        result: StoreResult.error(
          'Não é possível remover este passageiro: ele é responsável '
          'pelo(s) Colo $names. Remova ou reatribua o(s) Colo antes.',
        ),
        orphanReceiptCandidates: const [],
      );
    }

    final index = _passages.indexWhere((p) => p.id == passageId);
    if (index < 0) {
      return (
        result: const StoreResult.error('Passagem não encontrada.'),
        orphanReceiptCandidates: const [],
      );
    }
    final current = _passages[index];
    final exclusiveIds = impact.exclusiveRecords
        .map((r) => r.id)
        .whereType<String>()
        .toSet();
    // Também remove exclusivos sem id (legado raro) por identidade de objeto
    // via comparação amount+method+allocations do impacto.
    final exclusiveKeys = impact.exclusiveRecords
        .map(_paymentIdentityKey)
        .toSet();

    final keptRecords = <PaymentRecord>[];
    for (final r in current.paymentRecords) {
      final isExclusive =
          (r.id != null && exclusiveIds.contains(r.id)) ||
          exclusiveKeys.contains(_paymentIdentityKey(r));
      if (isExclusive) continue;
      keptRecords.add(r);
    }

    final subtract = impact.paidCentsToSubtract;
    final nextPaid = current.paidCents - subtract;
    if (nextPaid < 0) {
      return (
        result: const StoreResult.error(
          'Ajuste financeiro inválido: paidCents ficaria negativo.',
        ),
        orphanReceiptCandidates: const [],
      );
    }

    final nextPassengerIds = current.passengerIds
        .where((id) => id != passengerId)
        .toList();
    final orphanCandidates = List<String>.from(
      impact.receiptPathsToMaybeDelete,
    );

    // Limpa receiptPaths da passagem se o path só existia por records removidos
    // e não está em keptRecords / outras refs da própria passagem.
    var nextReceiptPaths = List<String>.from(current.receiptPaths);
    for (final path in orphanCandidates) {
      final stillInRecords = keptRecords.any((r) => r.receiptPath == path);
      if (!stillInRecords) {
        nextReceiptPaths.remove(path);
      }
    }

    _passengers.removeWhere((p) => p.id == passengerId);
    _allocations.removeWhere((a) => a.passengerId == passengerId);
    _checkIns.removeWhere(
      (c) => !_allocations.any((a) => a.id == c.allocationId),
    );

    _passages[index] = current.copyWith(
      passengerIds: nextPassengerIds,
      paidCents: nextPaid,
      paymentRecords: keptRecords,
      receiptPaths: nextReceiptPaths,
    );
    _log(
      current.eventId,
      'Passageiro ${impact.passengerName} removido da passagem de ${current.buyerName}'
      '${subtract > 0 ? ' (−${AppFormatters.cents(subtract)} em recebimentos exclusivos)' : ''}.',
    );
    _changed();
    return (
      result: const StoreResult.ok('Passageiro removido.'),
      orphanReceiptCandidates: orphanCandidates,
    );
  }

  String _paymentIdentityKey(PaymentRecord r) {
    final allocKey = (r.allocations ?? const <PaymentAllocation>[])
        .map((a) => '${a.passengerId}|${a.dayId}|${a.amountCents}')
        .join(';');
    return '${r.id}|${r.amountCents}|${r.method.name}|${r.paymentDate?.value}|$allocKey';
  }

  /// Análise de impacto da exclusão integral de passagem (Etapa E3).
  passage_deletion.PassageDeletionImpact? describePassageDeletionImpact({
    required String passageId,
  }) {
    final passage = passageById(passageId);
    if (passage == null) return null;
    final event = eventById(passage.eventId);
    if (event == null) return null;
    final passengers = passage.passengerIds
        .map(passengerById)
        .whereType<Passenger>()
        .toList();
    final dayLabels = {
      for (final d in daysForEvent(passage.eventId)) d.id: d.label,
    };
    return passage_deletion.describePassageDeletionImpact(
      passage: passage,
      event: event,
      expectedCents: expectedCentsForPassage(passage),
      passengers: passengers,
      allocations: List<Allocation>.from(_allocations),
      vehicles: vehiclesForEvent(passage.eventId),
      dayLabelsById: dayLabels,
      checkIns: List<CheckInRecord>.from(_checkIns),
    );
  }

  /// Exclusão integral segura: remove a passagem do conjunto ativo do evento.
  ({StoreResult result, List<String> orphanReceiptCandidates}) deletePassage({
    required String passageId,
  }) {
    final preview = _passages.cast<PassageGroup?>().firstWhere(
      (p) => p?.id == passageId,
      orElse: () => null,
    );
    if (preview != null) {
      final remote = _denyUnless(
        SctPermission.deletePassages,
        eventId: preview.eventId,
      );
      if (remote != null) {
        return (result: remote, orphanReceiptCandidates: const []);
      }
    }
    if (!_usesRemoteAuthGates && !_canEdit()) {
      return (
        result: const StoreResult.error('Sem permissão.'),
        orphanReceiptCandidates: const [],
      );
    }
    final impact = describePassageDeletionImpact(passageId: passageId);
    if (impact == null) {
      return (
        result: const StoreResult.error('Passagem não encontrada.'),
        orphanReceiptCandidates: const [],
      );
    }
    if (!impact.canDelete) {
      return (
        result: StoreResult.error(
          impact.blockMessages.isEmpty
              ? 'Exclusão bloqueada.'
              : impact.blockMessages.join('\n'),
        ),
        orphanReceiptCandidates: const [],
      );
    }

    final index = _passages.indexWhere((p) => p.id == passageId);
    if (index < 0) {
      return (
        result: const StoreResult.error('Passagem não encontrada.'),
        orphanReceiptCandidates: const [],
      );
    }
    final current = _passages[index];
    final passengerIds = current.passengerIds.toSet();
    final orphanCandidates = List<String>.from(impact.receiptPaths);

    // Ordem: check-ins → alocações → passageiros → passagem (pagamentos vão junto).
    final allocationIds = _allocations
        .where((a) => passengerIds.contains(a.passengerId))
        .map((a) => a.id)
        .toSet();
    _checkIns.removeWhere((c) => allocationIds.contains(c.allocationId));
    _allocations.removeWhere((a) => passengerIds.contains(a.passengerId));
    _passengers.removeWhere((p) => passengerIds.contains(p.id));
    _passages.removeAt(index);

    _log(
      current.eventId,
      'Passagem de ${current.buyerName} excluída '
      '(${impact.passengerCount} passageiro(s), '
      '${AppFormatters.cents(current.paidCents)} deixam os recebimentos ativos).',
    );
    _changed();
    return (
      result: const StoreResult.ok('Passagem excluída.'),
      orphanReceiptCandidates: orphanCandidates,
    );
  }

  /// Atualiza metadados editáveis e passageiros vinculados.
  /// Preserva `id`, `createdAt`, `paidCents` e `receiptNotes` (histórico financeiro).
  /// Quando [receiptPaths] é informado, atualiza a lista de arquivos e limpa
  /// `PaymentRecord.receiptPath` apenas para paths removidos desta passagem.
  StoreResult updatePassage({
    required String passageId,
    required String eventId,
    required String buyerName,
    required PaymentMethod method,
    required List<PassengerDraft> passengers,
    List<String>? receiptPaths,
  }) {
    final remote = _denyUnless(SctPermission.editPassages, eventId: eventId);
    if (remote != null) return remote;
    if (!_usesRemoteAuthGates && !_canEdit()) {
      return const StoreResult.error('Sem permissão.');
    }
    final index = _passages.indexWhere((p) => p.id == passageId);
    if (index < 0) return const StoreResult.error('Passagem não encontrada.');
    final current = _passages[index];
    if (current.eventId != eventId) {
      return const StoreResult.error('A passagem não pertence a este evento.');
    }
    final event = eventById(eventId);
    if (event == null) return const StoreResult.error('Evento não encontrado.');

    final validation = _validatePassageInput(
      event: event,
      buyerName: buyerName,
      passengers: passengers,
      enforceDeadline: false,
      passageId: passageId,
    );
    if (validation != null) return validation;

    final existingIds = current.passengerIds.toSet();
    bool isExistingPassengerId(String? id) =>
        id != null && existingIds.contains(id);

    final eventDayIds = daysForEvent(eventId).map((day) => day.id).toSet();
    final keptIds = <String>{};
    for (final d in passengers) {
      if (d.dayIds.any((dayId) => !eventDayIds.contains(dayId))) {
        return StoreResult.error('${d.name}: dia do evento inválido.');
      }
      final id = d.id;
      if (!isExistingPassengerId(id)) continue;
      final p = passengerById(id!);
      if (p == null || p.passageId != passageId || p.eventId != eventId) {
        return StoreResult.error('Passageiro inválido na passagem: ${d.name}.');
      }
      if (!keptIds.add(id)) {
        return StoreResult.error('Passageiro repetido na passagem: ${d.name}.');
      }
      final dayError = _removedPassengerDayBlock(
        p,
        current,
        d.dayIds.toSet(),
      );
      if (dayError != null) return dayError;
    }

    final removedIds = existingIds.difference(keptIds);
    // Etapa E2: remoção de passageiros existentes exige fluxo seguro dedicado.
    if (removedIds.isNotEmpty) {
      return const StoreResult.error(
        'A remoção de passageiros cadastrados deve ser confirmada '
        'individualmente pela ação de remoção segura.',
      );
    }

    for (final d in passengers) {
      if (!isExistingPassengerId(d.id)) continue;
      final previous = passengerById(d.id!);
      if (previous == null) continue;
      if (!previous.occupiesSeatForEvent(event) && d.occupiesSeatForEvent(event) &&
          _allocations.any((a) => a.isActive && a.passengerId == previous.id)) {
        return StoreResult.error('${previous.name}: retire a alocação antes de alterar a ocupação de vaga.');
      }
      final wasPaying = previous.isPayingForEvent(event);
      final willPay = PassengerDomain.isPayingPassenger(
        d.category,
        birthDate: d.birthDate,
        eventDate: PassengerDomain.eventReferenceDate(event),
        minimumPayingAge: event.minimumPayingAge,
      );
      if (wasPaying == willPay) continue;
      if (wasPaying && !willPay) {
        final hasExplicit = current.paymentRecords.any(
          (r) => (r.allocations ?? const <PaymentAllocation>[]).any(
            (a) => a.passengerId == previous.id && a.amountCents > 0,
          ),
        );
        if (hasExplicit) {
          return StoreResult.error(
            '${previous.name}: não é possível conceder isenção enquanto '
            'existem destinações explícitas de pagamento para este passageiro. '
            'Os recebimentos não serão redistribuídos automaticamente.',
          );
        }
      }
      // Isento → pagante: expected sobe; paidCents/records permanecem intactos.
    }

    final draftIdToRealId = <String, String>{};
    final resolvedIds = <String>[];
    for (final d in passengers) {
      if (isExistingPassengerId(d.id)) {
        draftIdToRealId[d.id!] = d.id!;
        resolvedIds.add(d.id!);
        continue;
      }
      final pid = _uuid.v4();
      resolvedIds.add(pid);
      final draftKey = d.id?.trim();
      if (draftKey != null && draftKey.isNotEmpty) {
        draftIdToRealId[draftKey] = pid;
      }
    }

    final nextPassengerIds = <String>[];
    for (var i = 0; i < passengers.length; i++) {
      final d = passengers[i];
      final resolvedId = resolvedIds[i];
      final resolvedResponsible = _resolveResponsiblePassengerId(
        rawId: d.responsiblePassengerId,
        draftIdToRealId: draftIdToRealId,
      );
      if (isExistingPassengerId(d.id)) {
        final pi = _passengers.indexWhere((p) => p.id == d.id);
        if (pi < 0) {
          return StoreResult.error('Passageiro não encontrado: ${d.name}.');
        }
        final previous = _passengers[pi];
        final updated = previous.copyWith(
          name: d.name.trim(),
          documentType: d.documentType,
          documentNumber: d.documentNumber,
          birthDate: d.birthDate,
          clearBirthDate: d.birthDate == null,
          category: d.category,
          responsibleName: d.responsibleName,
          clearResponsibleName:
              d.responsibleName == null || d.responsibleName!.trim().isEmpty,
          responsiblePassengerId: resolvedResponsible,
          clearResponsiblePassengerId:
              resolvedResponsible == null || resolvedResponsible.isEmpty,
          dayIds: d.dayIds.toSet().toList(),
        );
        _passengers[pi] = updated;
        _rememberPerson(updated);
        nextPassengerIds.add(resolvedId);
      } else {
        final passenger = Passenger(
          id: resolvedId,
          eventId: eventId,
          passageId: passageId,
          name: d.name.trim(),
          documentType: d.documentType,
          documentNumber: d.documentNumber,
          birthDate: d.birthDate,
          category: d.category,
          responsibleName: d.responsibleName,
          responsiblePassengerId: resolvedResponsible,
          dayIds: d.dayIds.toSet().toList(),
        );
        _passengers.add(passenger);
        _rememberPerson(passenger);
        nextPassengerIds.add(resolvedId);
      }
    }

    // paidCents e receiptNotes permanecem — histórico financeiro intacto.
    final nextReceiptPaths = receiptPaths == null
        ? current.receiptPaths
        : <String>[
            ...{...receiptPaths},
          ];
    final removedPaths = current.receiptPaths
        .where((p) => !nextReceiptPaths.contains(p))
        .toSet();
    final nextRecords = current.paymentRecords.map((r) {
      if (r.receiptPath != null && removedPaths.contains(r.receiptPath)) {
        return r.copyWith(clearReceipt: true);
      }
      return r;
    }).toList();

    _passages[index] = current.copyWith(
      buyerName: buyerName.trim(),
      paymentMethod: method,
      passengerIds: nextPassengerIds,
      receiptPaths: nextReceiptPaths,
      paymentRecords: nextRecords,
    );
    _log(
      eventId,
      'Passagem de ${buyerName.trim()} atualizada (${nextPassengerIds.length} passageiro(s)).',
    );
    _changed();
    return const StoreResult.ok();
  }

  StoreResult addPayment({
    required String passageId,
    required int extraCents,
    required PaymentMethod method,
    String? receiptNote,
    String? receiptPath,
    String? receiptFileName,
    CivilDate? paymentDate,
    String? payerId,
    String? payerNameSnapshot,
    List<PaymentAllocationSpec>? paymentAllocations,
  }) {
    // Escrita financeira: exige editPassages (leitura financeira ≠ escrita).
    final passageForAuth = passageById(passageId);
    if (passageForAuth != null) {
      final remote = _denyUnless(
        SctPermission.editPassages,
        eventId: passageForAuth.eventId,
      );
      if (remote != null) return remote;
    }
    if (!_usesRemoteAuthGates && !_canEdit()) {
      return const StoreResult.error('Sem permissão.');
    }
    final i = _passages.indexWhere((p) => p.id == passageId);
    if (i < 0) return const StoreResult.error('Passagem não encontrada.');
    if (extraCents <= 0) return const StoreResult.error('Valor inválido.');
    final current = _passages[i];
    final event = eventById(current.eventId);
    if (event == null) return const StoreResult.error('Evento não encontrado.');

    final hasPayingPassenger = current.passengerIds
        .map(passengerById)
        .whereType<Passenger>()
        .any((p) => p.isPayingForEvent(event));
    if (!hasPayingPassenger) {
      return const StoreResult.error(
        'Não é possível registrar pagamento: a passagem não possui '
        'passageiros pagantes.',
      );
    }

    final passengersById = <String, Passenger>{};
    for (final id in current.passengerIds) {
      final p = passengerById(id);
      if (p != null) passengersById[id] = p;
    }
    final daysById = {for (final d in daysForEvent(current.eventId)) d.id: d};
    final specs = paymentAllocations ?? const <PaymentAllocationSpec>[];
    final positiveSpecs = specs.where((s) => s.amountCents > 0).toList();
    final destinedSum = positiveSpecs.fold<int>(
      0,
      (sum, s) => sum + s.amountCents,
    );
    if (destinedSum > extraCents) {
      return StoreResult.error(
        'A soma das destinações ($destinedSum) ultrapassa o valor '
        'recebido da transação ($extraCents).',
      );
    }
    final built = buildPaymentAllocations(
      specs: positiveSpecs,
      passengersById: passengersById,
      passengersByDraftIndex: const {},
      daysById: daysById,
      allowedPassengerIds: current.passengerIds.toSet(),
      lookupPassengersById: {for (final p in _passengers) p.id: p},
      event: event,
    );
    if (built.error != null) {
      return StoreResult.error(built.error!);
    }

    final PaymentRecord newRecord;
    try {
      newRecord = PaymentRecord(
        id: _uuid.v4(),
        amountCents: extraCents,
        method: method,
        receiptPath: receiptPath,
        receiptFileName: receiptFileName,
        notes: receiptNote,
        paymentDate: paymentDate,
        payerId: payerId,
        payerNameSnapshot:
            (payerNameSnapshot ?? current.buyerName).trim().isEmpty
            ? current.buyerName
            : (payerNameSnapshot ?? current.buyerName).trim(),
        allocations: built.allocations,
      );
    } on ArgumentError catch (e) {
      return StoreResult.error(e.message?.toString() ?? e.toString());
    }

    final notes = [...current.receiptNotes];
    if (receiptNote != null && receiptNote.trim().isNotEmpty) {
      notes.add(receiptNote.trim());
    }
    final records = [...current.paymentRecords, newRecord];
    final allReceiptPaths = [
      ...current.receiptPaths,
      if (receiptPath != null && !current.receiptPaths.contains(receiptPath))
        receiptPath,
    ];
    _passages[i] = current.copyWith(
      paidCents: current.paidCents + extraCents,
      receiptNotes: notes,
      paymentRecords: records,
      receiptPaths: allReceiptPaths,
    );
    // Classificação informativa pelo paymentDate civil; não altera deadlineBypass
    // histórico da passagem nem reescreve pagamentos anteriores.
    final paymentAfterDeadline = event.isAfterPassageDeadline(paymentDate);
    _log(
      current.eventId,
      'Pagamento extra em ${current.buyerName} (${method.label})'
      '${paymentAfterDeadline ? ' — data de recebimento após o prazo de passagens' : ''}.',
    );
    _changed();
    return const StoreResult.ok();
  }

  /// Inclusão operacional de Colo sem pagamento (E2).
  ///
  /// Restrito a [PassengerCategory.colo]. Não cria PaymentRecord, não altera
  /// paidCents nem destinações. Valida tudo antes de mutar.
  ///
  /// Se o Colo não tiver direito à isenção por idade, o valor esperado da
  /// passagem pode aumentar (cobrança normal), sem criar recebimento.
  StoreResult addPassenger({
    required String passageId,
    required PassengerDraft newPassenger,
  }) {
    if (!_canEdit()) return const StoreResult.error('Sem permissão.');
    if (newPassenger.category != PassengerCategory.colo) {
      return const StoreResult.error(
        'A inclusão sem pagamento é permitida apenas para passageiros Colo. '
        'Use o registro de pagamento para incluir passageiros pagantes.',
      );
    }
    final i = _passages.indexWhere((p) => p.id == passageId);
    if (i < 0) return const StoreResult.error('Passagem não encontrada.');
    final current = _passages[i];
    final event = eventById(current.eventId);
    if (event == null) return const StoreResult.error('Evento não encontrado.');

    final name = newPassenger.name.trim();
    if (name.isEmpty) {
      return const StoreResult.error('Nome do passageiro obrigatório.');
    }
    if (newPassenger.dayIds.isEmpty) {
      return StoreResult.error('$name: selecione os dias de viagem.');
    }
    final eventDayIds = daysForEvent(current.eventId).map((d) => d.id).toSet();
    for (final dayId in newPassenger.dayIds) {
      if (!eventDayIds.contains(dayId)) {
        return StoreResult.error('$name: dia do evento inválido.');
      }
    }

    final companions = current.passengerIds
        .map(passengerById)
        .whereType<Passenger>()
        .map(
          (p) => PassengerDraft(
            id: p.id,
            name: p.name,
            documentType: p.documentType,
            documentNumber: p.documentNumber,
            birthDate: p.birthDate,
            category: p.category,
            responsibleName: p.responsibleName,
            responsiblePassengerId: p.responsiblePassengerId,
            dayIds: p.dayIds,
          ),
        )
        .toList();
    final coloErr = _validateColoLinks(
      passengers: [newPassenger, ...companions],
      passageId: passageId,
      eventId: current.eventId,
    );
    if (coloErr != null) return coloErr;

    final normalized = name.toLowerCase();
    for (final id in current.passengerIds) {
      final existing = passengerById(id);
      if (existing != null &&
          existing.name.trim().toLowerCase() == normalized) {
        return StoreResult.error(
          'Já existe um passageiro chamado "$name" nesta passagem.',
        );
      }
    }

    final paidBefore = current.paidCents;
    final recordsBefore = List<PaymentRecord>.from(current.paymentRecords);

    final passengerId = _uuid.v4();
    final passenger = Passenger(
      id: passengerId,
      eventId: current.eventId,
      passageId: passageId,
      name: name,
      documentType: newPassenger.documentType,
      documentNumber: newPassenger.documentNumber,
      birthDate: newPassenger.birthDate,
      category: PassengerCategory.colo,
      responsibleName: newPassenger.responsibleName,
      responsiblePassengerId: newPassenger.responsiblePassengerId,
      dayIds: List<String>.from(newPassenger.dayIds),
    );
    // Mutação em memória sem notificar ainda: só confirma após checagem financeira.
    _passengers.add(passenger);
    _passages[i] = current.copyWith(
      passengerIds: [...current.passengerIds, passengerId],
    );

    final after = _passages[i];
    if (after.paidCents != paidBefore ||
        !_samePaymentRecords(after.paymentRecords, recordsBefore)) {
      // Rollback defensivo — inclusão Colo não pode alterar recebimentos.
      // O esperado pode subir quando não há isenção por idade.
      _passengers.removeWhere((p) => p.id == passengerId);
      _passages[i] = current;
      return const StoreResult.error(
        'A inclusão do Colo alteraria dados financeiros. Operação cancelada.',
      );
    }

    _rememberPerson(passenger);
    final exempt = !passenger.isPayingForEvent(event);
    _log(
      current.eventId,
      'Colo $name incluído na passagem de ${current.buyerName} '
      '${exempt ? 'com isenção por idade' : 'com cobrança (sem isenção por idade)'} '
      'sem registro de pagamento.',
    );
    _changed();
    return StoreResult.ok(passengerId);
  }

  bool _samePaymentRecords(List<PaymentRecord> a, List<PaymentRecord> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].id != b[i].id || a[i].amountCents != b[i].amountCents) {
        return false;
      }
    }
    return true;
  }

  /// Operação atômica: cria um novo passageiro e registra um pagamento
  /// na mesma passagem (Etapa 2.8).
  ///
  /// Valida tudo antes de mutar. Em falha de validação, o estado permanece
  /// intacto. Em sucesso, aplica passageiro + PaymentRecord + paidCents em
  /// uma única atualização lógica e agenda uma persistência via [_changed].
  /// Colo isento por idade deve usar [addPassenger] (sem pagamento).
  StoreResult addPassengerAndPayment({
    required String passageId,
    required PassengerDraft newPassenger,
    required int extraCents,
    required PaymentMethod method,
    String? receiptNote,
    String? receiptPath,
    String? receiptFileName,
    CivilDate? paymentDate,
    String? payerId,
    String? payerNameSnapshot,
    List<PaymentAllocationSpec>? paymentAllocations,
  }) {
    if (!_canEdit()) return const StoreResult.error('Sem permissão.');
    final i = _passages.indexWhere((p) => p.id == passageId);
    if (i < 0) return const StoreResult.error('Passagem não encontrada.');
    if (extraCents <= 0) return const StoreResult.error('Valor inválido.');

    final current = _passages[i];
    final event = eventById(current.eventId);
    if (event == null) return const StoreResult.error('Evento não encontrado.');

    if (newPassenger.category == PassengerCategory.colo) {
      final coloPays = PassengerDomain.isPayingPassenger(
        newPassenger.category,
        birthDate: newPassenger.birthDate,
        eventDate: PassengerDomain.eventReferenceDate(event),
        minimumPayingAge: event.minimumPayingAge,
      );
      if (!coloPays) {
        return const StoreResult.error(
          'Colo com isenção por idade deve ser incluído sem pagamento. '
          'Use a inclusão de Colo.',
        );
      }
    }

    final name = newPassenger.name.trim();
    if (name.isEmpty) {
      return const StoreResult.error('Nome do passageiro obrigatório.');
    }
    if (newPassenger.dayIds.isEmpty) {
      return StoreResult.error('$name: selecione os dias de viagem.');
    }
    final eventDayIds = daysForEvent(current.eventId).map((d) => d.id).toSet();
    for (final dayId in newPassenger.dayIds) {
      if (!eventDayIds.contains(dayId)) {
        return StoreResult.error('$name: dia do evento inválido.');
      }
    }
    if ((newPassenger.category == PassengerCategory.minor ||
            newPassenger.category == PassengerCategory.student) &&
        (newPassenger.responsibleName == null ||
            newPassenger.responsibleName!.trim().isEmpty)) {
      return StoreResult.error('$name: informe o responsável.');
    }
    final coloErr = _validateColoLinks(
      passengers: [
        newPassenger,
        ...current.passengerIds.map((id) {
          final p = passengerById(id);
          if (p == null) return null;
          return PassengerDraft(
            id: p.id,
            name: p.name,
            documentType: p.documentType,
            documentNumber: p.documentNumber,
            birthDate: p.birthDate,
            category: p.category,
            responsibleName: p.responsibleName,
            responsiblePassengerId: p.responsiblePassengerId,
            dayIds: p.dayIds,
          );
        }).whereType<PassengerDraft>(),
      ],
      passageId: passageId,
      eventId: current.eventId,
    );
    if (coloErr != null) return coloErr;

    final normalized = name.toLowerCase();
    for (final id in current.passengerIds) {
      final existing = passengerById(id);
      if (existing != null &&
          existing.name.trim().toLowerCase() == normalized) {
        return StoreResult.error(
          'Já existe um passageiro chamado "$name" nesta passagem.',
        );
      }
    }

    // Monta o passageiro em memória local (ainda sem inserir no store).
    final passengerId = _uuid.v4();
    final passenger = Passenger(
      id: passengerId,
      eventId: current.eventId,
      passageId: passageId,
      name: name,
      documentType: newPassenger.documentType,
      documentNumber: newPassenger.documentNumber,
      birthDate: newPassenger.birthDate,
      category: newPassenger.category,
      responsibleName: newPassenger.responsibleName,
      responsiblePassengerId: newPassenger.responsiblePassengerId,
      dayIds: List<String>.from(newPassenger.dayIds),
    );

    final existingById = <String, Passenger>{};
    for (final id in current.passengerIds) {
      final p = passengerById(id);
      if (p != null) existingById[id] = p;
    }
    final allowedIds = {...current.passengerIds, passengerId};
    final daysById = {for (final d in daysForEvent(current.eventId)) d.id: d};
    final specs = paymentAllocations ?? const <PaymentAllocationSpec>[];
    final positiveSpecs = specs.where((s) => s.amountCents > 0).toList();
    final destinedSum = positiveSpecs.fold<int>(
      0,
      (sum, s) => sum + s.amountCents,
    );
    if (destinedSum > extraCents) {
      return StoreResult.error(
        'A soma das destinações ($destinedSum) ultrapassa o valor '
        'recebido da transação ($extraCents).',
      );
    }
    final built = buildPaymentAllocations(
      specs: positiveSpecs,
      passengersById: {...existingById, passengerId: passenger},
      passengersByDraftIndex: {0: passenger},
      daysById: daysById,
      allowedPassengerIds: allowedIds,
      lookupPassengersById: {
        for (final p in _passengers) p.id: p,
        passengerId: passenger,
      },
      event: event,
    );
    if (built.error != null) {
      return StoreResult.error(built.error!);
    }

    final PaymentRecord newRecord;
    try {
      newRecord = PaymentRecord(
        id: _uuid.v4(),
        amountCents: extraCents,
        method: method,
        receiptPath: receiptPath,
        receiptFileName: receiptFileName,
        notes: receiptNote,
        paymentDate: paymentDate,
        payerId: payerId,
        payerNameSnapshot:
            (payerNameSnapshot ?? current.buyerName).trim().isEmpty
            ? current.buyerName
            : (payerNameSnapshot ?? current.buyerName).trim(),
        allocations: built.allocations,
      );
    } on ArgumentError catch (e) {
      return StoreResult.error(e.message?.toString() ?? e.toString());
    }

    // Única mutação lógica: passageiro + pagamento + paidCents.
    final notes = [...current.receiptNotes];
    if (receiptNote != null && receiptNote.trim().isNotEmpty) {
      notes.add(receiptNote.trim());
    }
    final allReceiptPaths = [
      ...current.receiptPaths,
      if (receiptPath != null && !current.receiptPaths.contains(receiptPath))
        receiptPath,
    ];

    _passengers.add(passenger);
    _rememberPerson(passenger);
    _passages[i] = current.copyWith(
      passengerIds: [...current.passengerIds, passengerId],
      paidCents: current.paidCents + extraCents,
      receiptNotes: notes,
      paymentRecords: [...current.paymentRecords, newRecord],
      receiptPaths: allReceiptPaths,
    );

    final paymentAfterDeadline = event.isAfterPassageDeadline(paymentDate);
    _log(
      current.eventId,
      'Passageiro $name adicionado com pagamento em ${current.buyerName} '
      '(${method.label})'
      '${paymentAfterDeadline ? ' — data de recebimento após o prazo de passagens' : ''}.',
    );
    _changed();
    return const StoreResult.ok();
  }

  StoreResult? _removedPassengerDayBlock(
    Passenger passenger,
    PassageGroup passage,
    Set<String> selectedDays,
  ) {
    final removedDays = passenger.dayIds.toSet().difference(selectedDays);
    if (removedDays.isEmpty) return null;
    if (_allocations.any(
      (a) => a.passengerId == passenger.id && removedDays.contains(a.dayId),
    )) {
      return const StoreResult.error(
        'Não é possível remover dias com histórico de alocação.',
      );
    }
    final hasFinancialHistory = passage.paymentRecords.any(
      (record) => (record.allocations ?? const <PaymentAllocation>[]).any(
        (allocation) =>
            allocation.passengerId == passenger.id &&
            removedDays.contains(allocation.dayId),
      ),
    );
    if (hasFinancialHistory) {
      return const StoreResult.error(
        'Não é possível remover dias com histórico financeiro.',
      );
    }
    return null;
  }

  StoreResult updatePassengerDays({
    required String passengerId,
    required List<String> dayIds,
  }) {
    if (!_canEdit()) return const StoreResult.error('Sem permissão.');
    final i = _passengers.indexWhere((p) => p.id == passengerId);
    if (i < 0) return const StoreResult.error('Passageiro não encontrado.');
    if (dayIds.isEmpty) {
      return const StoreResult.error('Selecione ao menos um dia.');
    }
    final current = _passengers[i];
    final selectedDays = dayIds.toSet();
    if (selectedDays.any((id) => dayById(id)?.eventId != current.eventId)) {
      return const StoreResult.error('Selecione apenas dias deste evento.');
    }
    final passage = passageById(current.passageId);
    if (passage == null) {
      return const StoreResult.error('Passagem não encontrada.');
    }
    final dayError = _removedPassengerDayBlock(current, passage, selectedDays);
    if (dayError != null) return dayError;
    final normalizedDays = selectedDays.toList();
    final drafts = passage.passengerIds
        .map(passengerById)
        .whereType<Passenger>()
        .map((p) {
          final days = p.id == passengerId ? normalizedDays : p.dayIds;
          return PassengerDraft(
            id: p.id,
            name: p.name,
            documentType: p.documentType,
            documentNumber: p.documentNumber,
            birthDate: p.birthDate,
            category: p.category,
            responsibleName: p.responsibleName,
            responsiblePassengerId: p.responsiblePassengerId,
            dayIds: days,
          );
        })
        .toList();
    final coloErr = _validateColoLinks(
      passengers: drafts,
      passageId: passage.id,
      eventId: current.eventId,
    );
    if (coloErr != null) return coloErr;
    final daysErr = _validateResponsibleDayCoverage(passengers: drafts);
    if (daysErr != null) return daysErr;

    _passengers[i] = current.copyWith(dayIds: normalizedDays);
    _log(current.eventId, 'Dias de ${current.name} atualizados.');
    _changed();
    return const StoreResult.ok();
  }

  /// Bloqueio financeiro Etapa G (passageiro/dia). `null` = liberado.
  StoreResult? financialAllocationBlock({
    required String passengerId,
    required String dayId,
  }) {
    final passenger = passengerById(passengerId);
    if (passenger == null) {
      return const StoreResult.error('Passageiro não encontrado.');
    }
    final event = eventById(passenger.eventId);
    if (event == null) {
      return const StoreResult.error('Evento não encontrado.');
    }
    final dayMatches = daysForEvent(
      passenger.eventId,
    ).where((d) => d.id == dayId);
    final dayLabel = dayMatches.isEmpty ? dayId : dayMatches.first.label;
    final evaluation = AllocationFinancialGate.evaluate(
      passenger: passenger,
      dayId: dayId,
      dayLabel: dayLabel,
      event: event,
      passage: passageById(passenger.passageId),
    );
    if (evaluation.canAllocate) return null;
    return StoreResult.error(
      evaluation.blockMessage ?? 'Alocação bloqueada por pendência financeira.',
    );
  }

  StoreResult allocate({
    required String passengerId,
    required String vehicleId,
    required String dayId,
    String? stopId,
  }) {
    final passengerPreview = passengerById(passengerId);
    if (passengerPreview != null) {
      final remote = _denyUnless(
        SctPermission.allocatePassengers,
        eventId: passengerPreview.eventId,
        vehicleId: vehicleId,
      );
      if (remote != null) return remote;
    }
    if (!_usesRemoteAuthGates && !_canEdit()) {
      return const StoreResult.error('Sem permissão.');
    }
    final passenger = passengerById(passengerId);
    final vehicle = vehicleById(vehicleId);
    if (passenger == null || vehicle == null) {
      return const StoreResult.error('Passageiro ou veículo inválido.');
    }
    if (!passenger.dayIds.contains(dayId)) {
      return const StoreResult.error('Este passageiro não viaja neste dia.');
    }
    final financialBlock = financialAllocationBlock(
      passengerId: passengerId,
      dayId: dayId,
    );
    if (financialBlock != null) return financialBlock;
    if (_allocations.any(
      (a) => a.passengerId == passengerId && a.dayId == dayId && a.isActive,
    )) {
      return const StoreResult.error('Passageiro já alocado neste dia.');
    }
    if (vehicle.stops.isNotEmpty) {
      if (stopId == null || !vehicle.stops.any((s) => s.id == stopId)) {
        return const StoreResult.error(
          'Selecione um ponto de parada válido para este veículo.',
        );
      }
    }
    final coloBlock = _validateColoAllocationAgainstResponsible(
      colo: passenger,
      vehicleId: vehicleId,
      dayId: dayId,
    );
    if (coloBlock != null) return coloBlock;

    final seatsNeeded = passenger.occupiesSeatForEvent(eventById(vehicle.eventId)) ? 1 : 0;
    final capacityBlock = _capacitySeatBlock(
      vehicle: vehicle,
      dayId: dayId,
      additionalSeats: seatsNeeded,
    );
    if (capacityBlock != null) return capacityBlock;

    final people = _seatOccupancyForVehicleDay(
      vehicleId,
      dayId,
    ).peopleTransported;
    final next = people + 1;
    _allocations.add(
      Allocation(
        id: _uuid.v4(),
        passengerId: passengerId,
        vehicleId: vehicleId,
        dayId: dayId,
        position: next,
        stopId: stopId,
      ),
    );
    _log(passenger.eventId, '${passenger.name} alocado em ${vehicle.name}.');
    _changed();
    return const StoreResult.ok();
  }

  StoreResult relocate({
    required String allocationId,
    required String targetVehicleId,
    String? targetStopId,
    bool confirmed = false,
  }) {
    final group = travelGroupForAllocation(allocationId);
    if (group != null && group.allocationIds.length > 1) {
      return relocateGroup(
        allocationIds: group.allocationIds,
        targetVehicleId: targetVehicleId,
        targetStopId: targetStopId,
        confirmed: confirmed,
      );
    }
    return relocateGroup(
      allocationIds: [allocationId],
      targetVehicleId: targetVehicleId,
      targetStopId: targetStopId,
      confirmed: confirmed,
    );
  }

  /// Realoca atomicamente um grupo (responsável + COLOs) para o mesmo veículo.
  ///
  /// Com [expandToTravelGroup] true (padrão), uma alocação isolada de membro
  /// do grupo é expandida para o grupo completo. Com false, o conjunto incompleto
  /// é rejeitado (não permite mover COLO sem o responsável).
  StoreResult relocateGroup({
    required List<String> allocationIds,
    required String targetVehicleId,
    String? targetStopId,
    bool confirmed = false,
    bool expandToTravelGroup = true,
  }) {
    if (!_canEdit()) return const StoreResult.error('Sem permissão.');
    if (allocationIds.isEmpty) {
      return const StoreResult.error('Nenhuma alocação informada.');
    }

    final uniqueIds = allocationIds.toSet().toList();
    final members = <Allocation>[];
    for (final id in uniqueIds) {
      final i = _allocations.indexWhere((a) => a.id == id);
      if (i < 0) return const StoreResult.error('Alocação não encontrada.');
      final current = _allocations[i];
      if (!current.isActive) {
        return const StoreResult.error(
          'Somente alocações ativas podem ser realocadas.',
        );
      }
      members.add(current);
    }

    final dayId = members.first.dayId;
    if (members.any((m) => m.dayId != dayId)) {
      return const StoreResult.error(
        'Todas as alocações do grupo devem ser do mesmo dia.',
      );
    }
    final originVehicleId = members.first.vehicleId;
    if (members.any((m) => m.vehicleId != originVehicleId)) {
      return const StoreResult.error(
        'O grupo deve estar no mesmo veículo de origem.',
      );
    }
    if (originVehicleId == targetVehicleId) {
      return const StoreResult.error('O passageiro já está neste veículo.');
    }

    final dest = vehicleById(targetVehicleId);
    final origin = vehicleById(originVehicleId);
    if (dest == null || origin == null) {
      return const StoreResult.error('Dados incompletos.');
    }
    if (dest.stops.isNotEmpty) {
      if (targetStopId == null ||
          !dest.stops.any((s) => s.id == targetStopId)) {
        return const StoreResult.error(
          'Selecione um ponto de parada válido no veículo de destino.',
        );
      }
    }

    final resolvedPassengers = <Passenger>[];
    for (final m in members) {
      final p = passengerById(m.passengerId);
      if (p == null) {
        return const StoreResult.error(
          'Inconsistência: há alocação ativa sem passageiro resolvido.',
        );
      }
      resolvedPassengers.add(p);
    }

    // Expandir automaticamente para o grupo completo se um membro tiver COLOs.
    Passenger? responsible;
    for (final p in resolvedPassengers) {
      if (p.category == PassengerCategory.colo) {
        final rid = p.responsiblePassengerId?.trim();
        if (rid == null || rid.isEmpty) {
          return StoreResult.error(
            'Colo ${p.name} sem responsável válido para realocação.',
          );
        }
        responsible = passengerById(rid);
        if (responsible == null) {
          return StoreResult.error(
            'Responsável do Colo ${p.name} não encontrado.',
          );
        }
      }
    }
    responsible ??= resolvedPassengers.firstWhere(
      (p) => p.category != PassengerCategory.colo,
      orElse: () => resolvedPassengers.first,
    );

    final fullGroup =
        travelGroupForAllocation(
          members
              .firstWhere(
                (m) => m.passengerId == responsible!.id,
                orElse: () => members.first,
              )
              .id,
        ) ??
        AllocationTravelGroup(
          dayId: dayId,
          vehicleId: originVehicleId,
          responsiblePassengerId: responsible.id,
          responsibleName: responsible.name,
          allocationIds: members.map((m) => m.id).toList(),
          passengerIds: resolvedPassengers.map((p) => p.id).toList(),
          passengerNames: resolvedPassengers.map((p) => p.name).toList(),
          seatsOccupied: resolvedPassengers.where((p) => p.occupiesSeatForEvent(eventById(responsible!.eventId))).length,
          peopleCount: members.length,
        );

    // Se o grupo completo for maior, expandir ou bloquear (não realocar COLO isolado).
    final groupIds = fullGroup.allocationIds.toSet();
    final incomplete =
        !groupIds.every(uniqueIds.contains) ||
        !uniqueIds.every(groupIds.contains);
    if (incomplete) {
      if (expandToTravelGroup && uniqueIds.length == 1 && groupIds.length > 1) {
        return relocateGroup(
          allocationIds: fullGroup.allocationIds,
          targetVehicleId: targetVehicleId,
          targetStopId: targetStopId,
          confirmed: confirmed,
          expandToTravelGroup: false,
        );
      }
      return StoreResult.error(
        'Não é permitido realocar Colo isoladamente. '
        'A realocação deve incluir o responsável e todos os Colos ativos: '
        '${fullGroup.passengerNames.join(', ')}.',
      );
    }

    final names = fullGroup.passengerNames.join(', ');
    if (!confirmed) {
      final seats = fullGroup.seatsOccupied;
      return StoreResult.confirm(
        'Transferir o grupo ($names) de ${origin.name} para ${dest.name}?\n'
        'Responsável e Colos serão movidos juntos. '
        'Vagas consumidas no destino: $seats.',
      );
    }

    for (final pid in fullGroup.passengerIds) {
      final financialBlock = financialAllocationBlock(
        passengerId: pid,
        dayId: dayId,
      );
      if (financialBlock != null) return financialBlock;
    }

    final excludeIds = fullGroup.passengerIds.toSet();
    final capacityBlock = _capacitySeatBlock(
      vehicle: dest,
      dayId: dayId,
      additionalSeats: fullGroup.seatsOccupied,
      excludePassengerIds: excludeIds,
    );
    if (capacityBlock != null) {
      return capacityBlock.message.contains('lotado') ||
              capacityBlock.message.contains('física')
          ? const StoreResult.error('Veículo de destino lotado.')
          : capacityBlock;
    }

    // Candidato em memória: marcar origins e criar destinos.
    final snapshot = allocationsSnapshot();
    try {
      final destPeopleBefore = _seatOccupancyForVehicleDay(
        targetVehicleId,
        dayId,
        excludePassengerIds: excludeIds,
      ).peopleTransported;
      var nextPosition = destPeopleBefore;

      for (final allocId in fullGroup.allocationIds) {
        final i = _allocations.indexWhere((a) => a.id == allocId);
        if (i < 0) {
          restoreAllocationsInMemory(snapshot);
          return const StoreResult.error('Alocação não encontrada.');
        }
        final current = _allocations[i];
        final p = passengerById(current.passengerId);
        if (p == null) {
          restoreAllocationsInMemory(snapshot);
          return const StoreResult.error(
            'Inconsistência: há alocação ativa sem passageiro resolvido.',
          );
        }
        _allocations[i] = current.copyWith(
          status: AllocationStatus.relocated,
          relocatedToVehicleId: targetVehicleId,
        );
        nextPosition += 1;
        _allocations.add(
          Allocation(
            id: _uuid.v4(),
            passengerId: current.passengerId,
            vehicleId: targetVehicleId,
            dayId: dayId,
            position: nextPosition,
            stopId: targetStopId,
          ),
        );
      }

      // Validar co-alocação COLO/responsável no estado candidato.
      for (final pid in fullGroup.passengerIds) {
        final p = passengerById(pid);
        if (p == null || p.category != PassengerCategory.colo) continue;
        final block = _validateColoAllocationAgainstResponsible(
          colo: p,
          vehicleId: targetVehicleId,
          dayId: dayId,
        );
        if (block != null) {
          restoreAllocationsInMemory(snapshot);
          return block;
        }
      }

      _log(
        responsible.eventId,
        'Grupo ($names) realocado de ${origin.name} para ${dest.name}.',
      );
      _changed();
      return const StoreResult.ok();
    } catch (e) {
      restoreAllocationsInMemory(snapshot);
      return StoreResult.error('Falha na realocação em grupo: $e');
    }
  }

  StoreResult updateAllocationStop({
    required String allocationId,
    required String? stopId,
  }) {
    if (!_canEdit()) return const StoreResult.error('Sem permissão.');
    final i = _allocations.indexWhere((a) => a.id == allocationId);
    if (i < 0) return const StoreResult.error('Alocação não encontrada.');
    final current = _allocations[i];
    if (!current.isActive) {
      return const StoreResult.error(
        'Somente alocações ativas podem ter o ponto de embarque alterado.',
        errorCode: 'ALLOCATION_NOT_FOUND_OR_INACTIVE',
      );
    }
    final vehicle = vehicleById(current.vehicleId);
    if (vehicle == null) {
      return const StoreResult.error('Veículo não encontrado.');
    }
    if (stopId != null && !vehicle.stops.any((s) => s.id == stopId)) {
      return const StoreResult.error(
        'Ponto de parada inválido para este veículo.',
      );
    }
    _allocations[i] = current.copyWith(
      stopId: stopId,
      clearStopId: stopId == null,
    );
    final p = passengerById(current.passengerId);
    final stopName = stopId != null
        ? vehicle.stops.firstWhere((s) => s.id == stopId).name
        : 'Sem ponto específico';
    if (p != null) {
      _log(
        p.eventId,
        'Ponto de embarque de ${p.name} alterado para "$stopName" em ${vehicle.name}.',
      );
    }
    _changed();
    return const StoreResult.ok();
  }

  StoreResult markDesisted({
    required String allocationId,
    PassengerDraft? substitute,
    String? substituteStopId,
    bool confirmRelocate = false,
    bool confirmGroup = false,
  }) {
    if (!_canEdit()) return const StoreResult.error('Sem permissão.');
    final i = _allocations.indexWhere((a) => a.id == allocationId);
    if (i < 0) return const StoreResult.error('Alocação não encontrada.');
    final current = _allocations[i];
    final passenger = passengerById(current.passengerId);
    if (passenger == null) {
      return const StoreResult.error('Passageiro não encontrado.');
    }
    final event = eventById(passenger.eventId)!;
    final vehicle = vehicleById(current.vehicleId)!;

    if (substitute == null) {
      final dependentColos = passenger.category == PassengerCategory.colo
          ? const <Allocation>[]
          : _activeColoAllocationsForResponsible(
              responsiblePassengerId: passenger.id,
              dayId: current.dayId,
            );
      if (dependentColos.isNotEmpty) {
        if (!confirmGroup) {
          final names = dependentColos
              .map((a) => passengerById(a.passengerId)?.name ?? a.passengerId)
              .join(', ');
          return StoreResult.error(
            'Não é possível desistir apenas de ${passenger.name}: '
            'há Colo(s) ativo(s) neste dia ($names). '
            'Use a desistência coletiva do grupo.',
          );
        }
        return markDesistedGroup(
          allocationIds: [allocationId, ...dependentColos.map((a) => a.id)],
          confirmed: true,
        );
      }
      _allocations[i] = current.copyWith(status: AllocationStatus.desisted);
      _log(
        event.id,
        '${passenger.name} marcado como desistente em ${vehicle.name}. Vaga liberada.',
      );
      _changed();
      return const StoreResult.ok();
    }

    // Substituição não pode deixar COLO órfão nem alterar responsiblePassengerId.
    if (passenger.category != PassengerCategory.colo) {
      final dependentColos = _activeColoAllocationsForResponsible(
        responsiblePassengerId: passenger.id,
        dayId: current.dayId,
      );
      if (dependentColos.isNotEmpty) {
        final names = dependentColos
            .map((a) => passengerById(a.passengerId)?.name ?? a.passengerId)
            .join(', ');
        return StoreResult.error(
          'Não é possível substituir ${passenger.name} enquanto houver '
          'Colo(s) ativo(s) neste dia ($names). '
          'Trate o grupo pela edição de passageiros ou desistência coletiva.',
        );
      }
    } else if (substitute.category == PassengerCategory.colo) {
      // Valida o vínculo do NOVO COLO (não herda o responsável do desistente).
      final subBlock = _validateSubstituteColoCoAllocation(
        substitute: substitute,
        vehicleId: current.vehicleId,
        dayId: current.dayId,
        passageId: passenger.passageId,
      );
      if (subBlock != null) return subBlock;
    }

    Passenger? existing;
    for (final p in _passengers) {
      if (p.eventId == event.id &&
          p.name.toLowerCase() == substitute.name.trim().toLowerCase()) {
        existing = p;
        break;
      }
    }

    if (existing != null) {
      if (existing.category == PassengerCategory.colo) {
        final existingColoBlock = _validateColoAllocationAgainstResponsible(
          colo: existing,
          vehicleId: current.vehicleId,
          dayId: current.dayId,
        );
        if (existingColoBlock != null) return existingColoBlock;
      }

      Allocation? other;
      for (final a in _allocations) {
        if (a.passengerId == existing.id &&
            a.dayId == current.dayId &&
            a.isActive) {
          other = a;
          break;
        }
      }
      if (other != null &&
          other.vehicleId != current.vehicleId &&
          !confirmRelocate) {
        final from = vehicleById(other.vehicleId)?.name ?? 'outro ônibus';
        return StoreResult.confirm(
          '${substitute.name} já está em $from. Transferir para ${vehicle.name}?',
        );
      }

      // Etapa G: validar antes de qualquer mutação.
      final financialBlock = financialAllocationBlock(
        passengerId: existing.id,
        dayId: current.dayId,
      );
      if (financialBlock != null) return financialBlock;

      final existingSeats = existing.occupiesSeatForEvent(event) ? 1 : 0;
      if (other == null) {
        final capacityBlock = _capacitySeatBlock(
          vehicle: vehicle,
          dayId: current.dayId,
          additionalSeats: existingSeats,
          excludePassengerIds: {passenger.id},
        );
        if (capacityBlock != null) return capacityBlock;
      }

      if (other != null && other.vehicleId != current.vehicleId) {
        final relocated = relocate(
          allocationId: other.id,
          targetVehicleId: current.vehicleId,
          targetStopId: substituteStopId,
          confirmed: true,
        );
        if (!relocated.ok) return relocated;
      }
      _allocations[i] = current.copyWith(
        status: AllocationStatus.desisted,
        substitutePassengerId: existing.id,
      );
      if (other == null) {
        final allocated = allocate(
          passengerId: existing.id,
          vehicleId: current.vehicleId,
          dayId: current.dayId,
          stopId: substituteStopId,
        );
        if (!allocated.ok) {
          // Reverte desistência se a alocação do substituto falhar.
          _allocations[i] = current;
          return allocated;
        }
      } else if (substituteStopId != null &&
          other.vehicleId == current.vehicleId) {
        updateAllocationStop(allocationId: other.id, stopId: substituteStopId);
      }
      _log(
        event.id,
        '${passenger.name} desistiu → ${existing.name} assume a vaga.',
      );
      _changed();
      return const StoreResult.ok();
    }

    final passagePeers = passageById(passenger.passageId);
    final coloErr = _validateColoLinks(
      passengers: [
        substitute,
        if (passagePeers != null)
          ...passagePeers.passengerIds
              .map(passengerById)
              .whereType<Passenger>()
              .map(
                (p) => PassengerDraft(
                  id: p.id,
                  name: p.name,
                  documentType: p.documentType,
                  documentNumber: p.documentNumber,
                  birthDate: p.birthDate,
                  category: p.category,
                  responsibleName: p.responsibleName,
                  responsiblePassengerId: p.responsiblePassengerId,
                  dayIds: p.dayIds,
                ),
              ),
      ],
      passageId: passenger.passageId,
      eventId: event.id,
    );
    if (coloErr != null) return coloErr;

    final dayMatches = daysForEvent(
      event.id,
    ).where((d) => d.id == current.dayId);
    final dayLabel = dayMatches.isEmpty
        ? current.dayId
        : dayMatches.first.label;
    final draftEval = AllocationFinancialGate.evaluateDraft(
      passengerName: substitute.name.trim(),
      category: substitute.category,
      birthDate: substitute.birthDate,
      dayId: current.dayId,
      dayLabel: dayLabel,
      event: event,
      passage: passageById(passenger.passageId),
    );
    if (!draftEval.canAllocate) {
      return StoreResult.error(
        draftEval.blockMessage ??
            'Alocação do substituto bloqueada por pendência financeira.',
      );
    }

    final additionalSeats = substitute.occupiesSeatForEvent(event) ? 1 : 0;
    final capacityBlock = _capacitySeatBlock(
      vehicle: vehicle,
      dayId: current.dayId,
      additionalSeats: additionalSeats,
      excludePassengerIds: {passenger.id},
    );
    if (capacityBlock != null) return capacityBlock;

    // Substituição operacional nunca altera responsiblePassengerId de terceiros.
    final newId = _uuid.v4();
    _passengers.add(
      Passenger(
        id: newId,
        eventId: event.id,
        passageId: passenger.passageId,
        name: substitute.name.trim(),
        documentType: substitute.documentType,
        documentNumber: substitute.documentNumber,
        birthDate: substitute.birthDate,
        category: substitute.category,
        responsibleName: substitute.responsibleName,
        responsiblePassengerId: substitute.responsiblePassengerId,
        dayIds: [current.dayId],
      ),
    );
    final passage = passageById(passenger.passageId);
    if (passage != null) {
      final pi = _passages.indexWhere((p) => p.id == passage.id);
      _passages[pi] = passage.copyWith(
        passengerIds: [...passage.passengerIds, newId],
      );
    }
    _allocations[i] = current.copyWith(
      status: AllocationStatus.desisted,
      substitutePassengerId: newId,
    );
    _allocations.add(
      Allocation(
        id: _uuid.v4(),
        passengerId: newId,
        vehicleId: current.vehicleId,
        dayId: current.dayId,
        position: current.position,
        stopId: substituteStopId,
        replacedPassengerId: passenger.id,
      ),
    );
    _rememberPerson(_passengers.last);
    _log(
      event.id,
      '${passenger.name} desistiu → substituto ${substitute.name.trim()}.',
    );
    _changed();
    return const StoreResult.ok();
  }

  /// Desistência atômica do grupo (responsável + COLOs ativos no dia).
  StoreResult markDesistedGroup({
    required List<String> allocationIds,
    bool confirmed = false,
  }) {
    if (!_canEdit()) return const StoreResult.error('Sem permissão.');
    if (allocationIds.isEmpty) {
      return const StoreResult.error('Nenhuma alocação informada.');
    }

    final members = <Allocation>[];
    for (final id in allocationIds.toSet()) {
      final i = _allocations.indexWhere((a) => a.id == id);
      if (i < 0) return const StoreResult.error('Alocação não encontrada.');
      final current = _allocations[i];
      if (!current.isActive) {
        return const StoreResult.error(
          'Somente alocações ativas podem ser marcadas como desistência.',
        );
      }
      members.add(current);
    }

    final dayId = members.first.dayId;
    if (members.any((m) => m.dayId != dayId)) {
      return const StoreResult.error(
        'Todas as alocações do grupo devem ser do mesmo dia.',
      );
    }

    final selectedIds = members.map((a) => a.id).toSet();
    final names = <String>[];
    for (final m in members) {
      final p = passengerById(m.passengerId);
      if (p == null) {
        return const StoreResult.error(
          'Inconsistência: há alocação ativa sem passageiro resolvido.',
        );
      }
      final omittedDependent = _activeColoAllocationsForResponsible(
        responsiblePassengerId: p.id,
        dayId: dayId,
      ).any((a) => !selectedIds.contains(a.id));
      if (omittedDependent) {
        return const StoreResult.error(
          'Inclua todos os Colos ativos do responsável na desistência coletiva.',
        );
      }
      names.add(p.name);
    }

    if (!confirmed) {
      return StoreResult.confirm(
        'Confirmar desistência coletiva de ${names.join(', ')}? '
        'O histórico individual de cada alocação será preservado.',
      );
    }

    final snapshot = allocationsSnapshot();
    try {
      for (final m in members) {
        final i = _allocations.indexWhere((a) => a.id == m.id);
        if (i < 0) {
          restoreAllocationsInMemory(snapshot);
          return const StoreResult.error('Alocação não encontrada.');
        }
        _allocations[i] = _allocations[i].copyWith(
          status: AllocationStatus.desisted,
        );
      }
      final eventId = passengerById(members.first.passengerId)?.eventId;
      if (eventId != null) {
        _log(eventId, 'Desistência coletiva: ${names.join(', ')}.');
      }
      _changed();
      return const StoreResult.ok();
    } catch (e) {
      restoreAllocationsInMemory(snapshot);
      return StoreResult.error('Falha na desistência coletiva: $e');
    }
  }

  /// Registro do trecho, se houver (qualquer [CheckInOutcome]).
  CheckInRecord? checkInRecordFor(String allocationId, String direction) {
    for (final c in _checkIns) {
      if (c.allocationId == allocationId && c.direction == direction) {
        return c;
      }
    }
    return null;
  }

  /// Estado do trecho: pendente (sem registro), compareceu ou ausência.
  CheckInSegmentStatus checkInSegmentStatus(
    String allocationId,
    String direction,
  ) {
    final record = checkInRecordFor(allocationId, direction);
    if (record == null) return CheckInSegmentStatus.pending;
    return record.segmentStatus;
  }

  /// True somente se há comparecimento confirmado neste trecho.
  /// Ausência explícita e pendência retornam false.
  bool hasCheckIn(String allocationId, String direction) {
    final record = checkInRecordFor(allocationId, direction);
    return record != null && record.isAttended;
  }

  StoreResult? _checkInPermissionGate(
    Allocation allocation, {
    required TripCheckOperation operation,
    required String direction,
  }) {
    final passenger = passengerById(allocation.passengerId);
    if (passenger == null) {
      return const StoreResult.error('Passageiro não encontrado.');
    }
    final remote = _denyUnlessTripCheck(
      eventId: passenger.eventId,
      vehicleId: allocation.vehicleId,
      direction: direction,
      operation: operation,
    );
    if (remote != null) return remote;

    if (_usesRemoteAuthGates) return null;

    final eventUser = user;
    final event = eventById(passenger.eventId);
    if (event == null || eventUser == null || !eventUser.canCheckIn(event)) {
      return const StoreResult.error(
        'Você não tem permissão de check-in neste evento.',
      );
    }
    if (eventUser.role == UserRole.captain ||
        eventUser.role == UserRole.captainHelper) {
      if (eventUser.assignedVehicleId == null ||
          allocation.vehicleId != eventUser.assignedVehicleId) {
        return const StoreResult.error(
          'Você só pode realizar check-in no seu veículo designado.',
        );
      }
    }
    return null;
  }

  /// Define o resultado de um trecho (comparecimento ou ausência).
  /// Substitui registro prévio do mesmo trecho; não altera o outro trecho.
  StoreResult setCheckInOutcome({
    required String allocationId,
    required String direction,
    required CheckInOutcome outcome,
    bool confirmEarly = false,
  }) {
    final allocation = _allocations.cast<Allocation?>().firstWhere(
      (a) => a?.id == allocationId,
      orElse: () => null,
    );
    if (allocation == null || !allocation.isActive) {
      return const StoreResult.error('Check-in indisponível para esta linha.');
    }
    final gate = _checkInPermissionGate(
      allocation,
      operation: TripCheckOperation.checkIn,
      direction: direction,
    );
    if (gate != null) return gate;
    final passenger = passengerById(allocation.passengerId)!;
    final event = eventById(passenger.eventId)!;

    if (outcome == CheckInOutcome.attended) {
      final day = dayById(allocation.dayId);
      if (day != null) {
        final now = DateTime.now();
        final today = DateTime(now.year, now.month, now.day);
        final eventDay = DateTime(day.date.year, day.date.month, day.date.day);
        if (eventDay.isAfter(today) && !confirmEarly) {
          return const StoreResult.error(
            'CHECKIN_EARLY_REQUIRES_CONFIRMATION: O evento ainda não começou hoje. Confirma a realização do check-in antecipado?',
          );
        }
      }
    }

    final index = _checkIns.indexWhere(
      (c) => c.allocationId == allocationId && c.direction == direction,
    );
    final record = CheckInRecord(
      allocationId: allocationId,
      direction: direction,
      at: DateTime.now(),
      outcome: outcome,
    );
    if (index >= 0) {
      _checkIns[index] = record;
    } else {
      _checkIns.add(record);
    }

    final leg = direction == 'OUTBOUND' ? 'ida' : 'volta';
    final action = outcome == CheckInOutcome.attended
        ? (direction == 'OUTBOUND' ? 'Compareceu (ida)' : 'Retornou (volta)')
        : (direction == 'OUTBOUND'
              ? 'Não embarcou (ida)'
              : 'Não retornou (volta)');
    _log(event.id, '$action: ${passenger.name} ($leg).');
    _changed();
    return const StoreResult.ok();
  }

  StoreResult performCheckIn(
    String allocationId,
    String direction, {
    bool confirmEarly = false,
  }) {
    final existing = checkInRecordFor(allocationId, direction);
    if (existing != null) {
      return const StoreResult.error('Check-in já registrado neste trecho.');
    }
    return setCheckInOutcome(
      allocationId: allocationId,
      direction: direction,
      outcome: CheckInOutcome.attended,
      confirmEarly: confirmEarly,
    );
  }

  /// Remove o registro do trecho (volta a pendente). Não afeta o outro trecho.
  StoreResult revertCheckIn(String allocationId, String direction) {
    final allocation = _allocations.cast<Allocation?>().firstWhere(
      (a) => a?.id == allocationId,
      orElse: () => null,
    );
    if (allocation == null) {
      return const StoreResult.error('Alocação não encontrada.');
    }
    final gate = _checkInPermissionGate(
      allocation,
      operation: TripCheckOperation.checkOut,
      direction: direction,
    );
    if (gate != null) {
      return StoreResult.error(
        gate.message.contains('permissão') ||
                gate.message.contains('autorização')
            ? 'Você não tem permissão para reverter check-in neste evento.'
            : gate.message,
      );
    }
    final passenger = passengerById(allocation.passengerId)!;
    final event = eventById(passenger.eventId)!;
    final index = _checkIns.indexWhere(
      (c) => c.allocationId == allocationId && c.direction == direction,
    );
    if (index < 0) {
      return const StoreResult.error('Check-in não encontrado.');
    }
    _checkIns.removeAt(index);
    _log(
      event.id,
      'Check-in ${direction == 'OUTBOUND' ? 'ida' : 'volta'} desfeito: ${passenger.name}.',
    );
    _changed();
    return const StoreResult.ok();
  }

  bool _canEdit() {
    final u = _user;
    return u != null && u.canEditOperations;
  }

  /// Administração de evento/equipe: exclusiva do coordenador ([AppUser.canManageEvent]).
  bool _canManageEvent() {
    final u = _user;
    return u != null && u.canManageEvent;
  }

  void _rememberPerson(Passenger p) {
    _people.removeWhere(
      (x) => x.fullName.toLowerCase() == p.name.toLowerCase(),
    );
    _people.add(
      PersonMemory(
        fullName: p.name,
        documentType: p.documentType,
        documentNumber: p.documentNumber,
        birthDate: p.birthDate,
        responsibleName: p.responsibleName,
      ),
    );
  }

  void _log(String eventId, String message) {
    _activity.insert(
      0,
      ActivityEntry(
        id: _uuid.v4(),
        eventId: eventId,
        message: message,
        at: DateTime.now(),
        actorName: _user?.name ?? 'Sistema',
      ),
    );
  }

  Map<String, dynamic> _toMap() => {
    'user': _user?.toJson(),
    'events': _events.map((e) => e.toJson()).toList(),
    'days': _days.map((e) => e.toJson()).toList(),
    'vehicles': _vehicles.map((e) => e.toJson()).toList(),
    'vehicleDaySchedules': _vehicleDaySchedules.map((s) => s.toJson()).toList(),
    'passengers': _passengers.map((e) => e.toJson()).toList(),
    'allocations': _allocations.map((e) => e.toJson()).toList(),
    'passages': _passages.map((e) => e.toJson()).toList(),
    'checkIns': _checkIns.map((e) => e.toJson()).toList(),
    'people': _people.map((e) => e.toJson()).toList(),
    'activity': _activity.map((e) => e.toJson()).toList(),
  };

  List<String> _fromMap(Map<String, dynamic> map) {
    final errors = <String>[];

    AppUser? parsedUser;
    final userRaw = map['user'];
    if (userRaw != null) {
      if (userRaw is Map<String, dynamic>) {
        try {
          parsedUser = AppUser.fromJson(userRaw);
        } catch (e) {
          errors.add('Falha ao ler usuário: $e');
        }
      } else {
        errors.add('Campo "user" com formato inválido');
      }
    }

    final parsedEvents = <TransportEvent>[];
    final eventsRaw = map['events'];
    if (eventsRaw is List) {
      for (var i = 0; i < eventsRaw.length; i++) {
        final item = eventsRaw[i];
        if (item is Map<String, dynamic>) {
          try {
            parsedEvents.add(TransportEvent.fromJson(item));
          } catch (e) {
            errors.add('Evento no índice $i inválido: $e');
          }
        } else {
          errors.add('Evento no índice $i não é um objeto válido');
        }
      }
    } else if (eventsRaw != null) {
      errors.add('Campo "events" deve ser uma lista');
    }

    final parsedDays = <EventDay>[];
    final daysRaw = map['days'];
    if (daysRaw is List) {
      for (var i = 0; i < daysRaw.length; i++) {
        final item = daysRaw[i];
        if (item is Map<String, dynamic>) {
          try {
            parsedDays.add(EventDay.fromJson(item));
          } catch (e) {
            errors.add('Dia no índice $i inválido: $e');
          }
        } else {
          errors.add('Dia no índice $i não é um objeto válido');
        }
      }
    } else if (daysRaw != null) {
      errors.add('Campo "days" deve ser uma lista');
    }

    final parsedVehicles = <Vehicle>[];
    final vehiclesRaw = map['vehicles'];
    if (vehiclesRaw is List) {
      for (var i = 0; i < vehiclesRaw.length; i++) {
        final item = vehiclesRaw[i];
        if (item is Map<String, dynamic>) {
          try {
            parsedVehicles.add(Vehicle.fromJson(item));
          } catch (e) {
            errors.add('Veículo no índice $i inválido: $e');
          }
        } else {
          errors.add('Veículo no índice $i não é um objeto válido');
        }
      }
    } else if (vehiclesRaw != null) {
      errors.add('Campo "vehicles" deve ser uma lista');
    }

    // Coleção aditiva: estados antigos sem a chave carregam lista vazia.
    final parsedSchedules = <VehicleDaySchedule>[];
    final schedulesRaw = map['vehicleDaySchedules'];
    if (schedulesRaw is List) {
      final seenKeys = <String>{};
      for (var i = 0; i < schedulesRaw.length; i++) {
        final item = schedulesRaw[i];
        if (item is Map<String, dynamic>) {
          try {
            final schedule = VehicleDaySchedule.fromJson(item);
            final key = '${schedule.vehicleId}|${schedule.dayId}';
            if (!seenKeys.add(key)) {
              // Mantém o último valor para a chave, sem duplicar.
              parsedSchedules.removeWhere(
                (s) =>
                    s.vehicleId == schedule.vehicleId &&
                    s.dayId == schedule.dayId,
              );
            }
            parsedSchedules.add(schedule);
          } catch (e) {
            errors.add('Programação de saída no índice $i inválida: $e');
          }
        } else {
          errors.add(
            'Programação de saída no índice $i não é um objeto válido',
          );
        }
      }
    } else if (schedulesRaw != null) {
      errors.add('Campo "vehicleDaySchedules" deve ser uma lista');
    }

    final parsedPassengers = <Passenger>[];
    final passengersRaw = map['passengers'];
    if (passengersRaw is List) {
      for (var i = 0; i < passengersRaw.length; i++) {
        final item = passengersRaw[i];
        if (item is Map<String, dynamic>) {
          try {
            parsedPassengers.add(Passenger.fromJson(item));
          } catch (e) {
            errors.add('Passageiro no índice $i inválido: $e');
          }
        } else {
          errors.add('Passageiro no índice $i não é um objeto válido');
        }
      }
    } else if (passengersRaw != null) {
      errors.add('Campo "passengers" deve ser uma lista');
    }

    final parsedAllocations = <Allocation>[];
    final allocationsRaw = map['allocations'];
    if (allocationsRaw is List) {
      for (var i = 0; i < allocationsRaw.length; i++) {
        final item = allocationsRaw[i];
        if (item is Map<String, dynamic>) {
          try {
            parsedAllocations.add(Allocation.fromJson(item));
          } catch (e) {
            errors.add('Alocação no índice $i inválida: $e');
          }
        } else {
          errors.add('Alocação no índice $i não é um objeto válido');
        }
      }
    } else if (allocationsRaw != null) {
      errors.add('Campo "allocations" deve ser uma lista');
    }

    final parsedPassages = <PassageGroup>[];
    final passagesRaw = map['passages'];
    if (passagesRaw is List) {
      for (var i = 0; i < passagesRaw.length; i++) {
        final item = passagesRaw[i];
        if (item is Map<String, dynamic>) {
          try {
            parsedPassages.add(PassageGroup.fromJson(item));
          } catch (e) {
            errors.add('Passagem no índice $i inválida: $e');
          }
        } else {
          errors.add('Passagem no índice $i não é um objeto válido');
        }
      }
    } else if (passagesRaw != null) {
      errors.add('Campo "passages" deve ser uma lista');
    }

    final parsedCheckIns = <CheckInRecord>[];
    final checkInsRaw = map['checkIns'];
    if (checkInsRaw is List) {
      for (var i = 0; i < checkInsRaw.length; i++) {
        final item = checkInsRaw[i];
        if (item is Map<String, dynamic>) {
          try {
            parsedCheckIns.add(CheckInRecord.fromJson(item));
          } catch (e) {
            errors.add('Check-in no índice $i inválido: $e');
          }
        }
      }
    }

    final parsedPeople = <PersonMemory>[];
    final peopleRaw = map['people'];
    if (peopleRaw is List) {
      for (var i = 0; i < peopleRaw.length; i++) {
        final item = peopleRaw[i];
        if (item is Map<String, dynamic>) {
          try {
            parsedPeople.add(PersonMemory.fromJson(item));
          } catch (e) {
            errors.add('Pessoa no índice $i inválida: $e');
          }
        }
      }
    }

    final parsedActivity = <ActivityEntry>[];
    final activityRaw = map['activity'];
    if (activityRaw is List) {
      for (var i = 0; i < activityRaw.length; i++) {
        final item = activityRaw[i];
        if (item is Map<String, dynamic>) {
          try {
            parsedActivity.add(ActivityEntry.fromJson(item));
          } catch (e) {
            errors.add('Histórico no índice $i inválido: $e');
          }
        }
      }
    }

    _user = parsedUser;
    _events = parsedEvents;
    _days = parsedDays;
    _vehicles = parsedVehicles;
    _vehicleDaySchedules = parsedSchedules;
    _passengers = parsedPassengers;
    _allocations = parsedAllocations;
    _passages = parsedPassages;
    _checkIns = parsedCheckIns;
    _people = parsedPeople;
    _activity = parsedActivity;
    _pruneOrphanVehicleDaySchedules();

    return errors;
  }
}
