import '../../../data/local_app_store.dart';
import '../../../domain/models.dart';
import '../check_in_vehicle_team.dart';
import '../colo_responsible_display.dart';
import 'passenger_list_colo_group_colors.dart';
import 'passenger_list_export_models.dart';
import 'passenger_list_sorter.dart';

/// Preparação somente leitura da lista de passageiros por veículo/dia (M3).
///
/// Não escreve no store e não consulta check-in digital.
abstract class PassengerListExportBuilder {
  /// Prepara a lista a partir de [LocalAppStore] (fluxo local), delegando
  /// integralmente para [prepareFromData].
  static PassengerListExportResult prepare({
    required LocalAppStore store,
    required String vehicleId,
    required String dayId,
    required PassengerListSortMode sortMode,
  }) {
    final vehicle = store.vehicleById(vehicleId);
    if (vehicle == null) {
      return prepareFromData(
        vehicle: null,
        vehicleId: vehicleId,
        dayId: dayId,
        allocations: const [],
        passengersById: const {},
        sortMode: sortMode,
      );
    }

    final allocations = store.allocationsForVehicleDay(vehicleId, dayId);
    final passengersById = <String, Passenger>{
      for (final p in store.passengersForEvent(vehicle.eventId)) p.id: p,
    };
    void ensurePassenger(String? id) {
      if (id == null || id.trim().isEmpty || passengersById.containsKey(id)) {
        return;
      }
      final found = store.passengerById(id);
      if (found != null) passengersById[found.id] = found;
    }

    for (final a in allocations) {
      ensurePassenger(a.passengerId);
      final p = passengersById[a.passengerId];
      ensurePassenger(p?.responsiblePassengerId);
    }
    ensurePassenger(vehicle.captainPassengerId);
    ensurePassenger(vehicle.helperPassengerId);

    return prepareFromData(
      event: store.eventById(vehicle.eventId),
      vehicle: vehicle,
      vehicleId: vehicleId,
      dayId: dayId,
      allocations: allocations,
      passengersById: passengersById,
      departureMinutes: store.departureMinutesFor(vehicleId, dayId),
      departureLabel: store.departureLabelFor(vehicleId, dayId),
      sortMode: sortMode,
    );
  }

  /// Preparação pura a partir de dados explícitos (local ou remoto).
  static PassengerListExportResult prepareFromData({
    TransportEvent? event,
    required Vehicle? vehicle,
    required String vehicleId,
    required String dayId,
    required List<Allocation> allocations,
    required Map<String, Passenger> passengersById,
    required PassengerListSortMode sortMode,
    int? departureMinutes,
    String? departureLabel,
  }) {
    if (vehicle == null) {
      return PassengerListExportResult(
        data: PassengerListExportData(
          vehicleId: vehicleId,
          dayId: dayId,
          sortMode: sortMode,
          header: const PassengerListExportHeader(
            vehicleName: '',
            captainName: null,
            helperName: null,
            stopNames: [],
            departureMinutes: null,
            departureLabel: null,
            passengerCount: 0,
          ),
          vehicleStops: const [],
          passengers: const [],
        ),
        activeAllocationCount: 0,
        issues: [
          PassengerListExportIssue(
            kind: PassengerListExportIssueKind.missingPassenger,
            allocationId: '',
            message: 'Veículo não encontrado: $vehicleId',
          ),
        ],
      );
    }

    final vehicleStops = _orderedStops(vehicle);
    final active = allocations
        .where(
          (a) => a.vehicleId == vehicleId && a.dayId == dayId && a.isActive,
        )
        .toList();

    final issues = <PassengerListExportIssue>[];
    final draftRows = <PassengerListPassengerData>[];

    final activeByPassenger = <String, List<Allocation>>{};
    for (final allocation in active) {
      activeByPassenger
          .putIfAbsent(allocation.passengerId, () => <Allocation>[])
          .add(allocation);
    }
    for (final entry in activeByPassenger.entries) {
      if (entry.value.length <= 1) continue;
      for (final allocation in entry.value) {
        issues.add(
          PassengerListExportIssue(
            kind: PassengerListExportIssueKind.duplicateActiveAllocation,
            allocationId: allocation.id,
            passengerId: allocation.passengerId,
            message:
                'Alocação ativa duplicada do passageiro ${allocation.passengerId} '
                'no veículo $vehicleId / dia $dayId (alocação ${allocation.id}).',
          ),
        );
      }
    }

    Passenger? passengerById(String id) => passengersById[id];

    for (final allocation in active) {
      final passenger = passengerById(allocation.passengerId);
      final stopResolution = _resolveStop(
        vehicle: vehicle,
        stopId: allocation.stopId,
      );

      if (stopResolution.unresolvedStopId != null) {
        issues.add(
          PassengerListExportIssue(
            kind: PassengerListExportIssueKind.unresolvedStop,
            allocationId: allocation.id,
            passengerId: allocation.passengerId,
            stopId: stopResolution.unresolvedStopId,
            message:
                'Ponto de embarque não resolvido '
                '(stopId=${stopResolution.unresolvedStopId}) '
                'na alocação ${allocation.id}.',
          ),
        );
      }

      if (passenger == null) {
        issues.add(
          PassengerListExportIssue(
            kind: PassengerListExportIssueKind.missingPassenger,
            allocationId: allocation.id,
            passengerId: allocation.passengerId,
            message:
                'Alocação ativa ${allocation.id} referencia passageiro '
                'inexistente ${allocation.passengerId}.',
          ),
        );
        draftRows.add(
          PassengerListPassengerData(
            allocationId: allocation.id,
            passengerId: allocation.passengerId,
            sequenceNumber: 0,
            fullName: null,
            documentType: null,
            documentNumber: null,
            stopId: stopResolution.stop?.id ?? allocation.stopId,
            stopName: stopResolution.stop?.name,
            stopSequence: stopResolution.stop?.sequence,
            hasUnresolvedStop: stopResolution.hasUnresolvedStop,
            isMinor: false,
            isStudent: false,
            needsResponsible: false,
            responsibleName: null,
            isUnresolvedPassenger: true,
          ),
        );
        continue;
      }

      draftRows.add(
        PassengerListPassengerData(
          allocationId: allocation.id,
          passengerId: passenger.id,
          sequenceNumber: 0,
          fullName: passenger.name,
          documentType: passenger.documentType,
          documentNumber: passenger.documentNumber,
          stopId: stopResolution.stop?.id ?? allocation.stopId,
          stopName: stopResolution.stop?.name,
          stopSequence: stopResolution.stop?.sequence,
          hasUnresolvedStop: stopResolution.hasUnresolvedStop,
          isMinor: passenger.category == PassengerCategory.minor,
          isStudent: passenger.category == PassengerCategory.student,
          needsResponsible: passenger.needsResponsible,
          responsibleName: passenger.responsibleName,
          isUnresolvedPassenger: false,
          isColo: passenger.category == PassengerCategory.colo,
        ),
      );
    }

    final enriched = _enrichColoGroups(
      passengerById: passengerById,
      draftRows: draftRows,
      issues: issues,
    );

    final numbered = PassengerListSorter.sortAndNumber(
      passengers: enriched,
      mode: sortMode,
    );

    final passengersByPersonId = <String, Passenger>{};
    for (final p in passengersById.values) {
      final pid = p.personId?.trim();
      if (pid != null && pid.isNotEmpty) {
        passengersByPersonId.putIfAbsent(pid, () => p);
      }
    }

    final seatEvent = event?.id == vehicle.eventId ? event : null;
    final header = PassengerListExportHeader(
      vehicleName: vehicle.name,
      captainName: CheckInVehicleTeam.captainDisplayName(
        vehicle: vehicle,
        passengerById: passengerById,
        passengerByPersonId: (pid) => passengersByPersonId[pid],
      ),
      helperName: CheckInVehicleTeam.helperDisplayName(
        vehicle: vehicle,
        passengerById: passengerById,
        passengerByPersonId: (pid) => passengersByPersonId[pid],
      ),
      stopNames: vehicleStops.map((s) => s.name).toList(growable: false),
      departureMinutes: departureMinutes,
      departureLabel: departureLabel,
      passengerCount: numbered.where((p) => passengerById(p.passengerId)?.occupiesSeatForEvent(seatEvent) ?? true).length,
      coloCount: numbered.where((p) => p.isColo).length,
      seatedColoCount: numbered.where((p) => p.isColo && (passengerById(p.passengerId)?.occupiesSeatForEvent(seatEvent) ?? true)).length,
    );

    return PassengerListExportResult(
      data: PassengerListExportData(
        vehicleId: vehicleId,
        dayId: dayId,
        sortMode: sortMode,
        header: header,
        vehicleStops: vehicleStops,
        passengers: numbered,
      ),
      activeAllocationCount: active.length,
      issues: List.unmodifiable(issues),
    );
  }

  static List<PassengerListExportStop> _orderedStops(Vehicle vehicle) {
    final stops = List<VehicleStop>.from(vehicle.stops)
      ..sort((a, b) => a.sequence.compareTo(b.sequence));
    return [
      for (final s in stops)
        PassengerListExportStop(id: s.id, name: s.name, sequence: s.sequence),
    ];
  }

  static ({VehicleStop? stop, bool hasUnresolvedStop, String? unresolvedStopId})
  _resolveStop({required Vehicle vehicle, required String? stopId}) {
    if (stopId == null || stopId.trim().isEmpty) {
      return (stop: null, hasUnresolvedStop: true, unresolvedStopId: null);
    }
    for (final s in vehicle.stops) {
      if (s.id == stopId) {
        return (stop: s, hasUnresolvedStop: false, unresolvedStopId: null);
      }
    }
    return (stop: null, hasUnresolvedStop: true, unresolvedStopId: stopId);
  }

  /// Resolve vínculos COLO → responsável e atribui cor de grupo determinística.
  static List<PassengerListPassengerData> _enrichColoGroups({
    required Passenger? Function(String id) passengerById,
    required List<PassengerListPassengerData> draftRows,
    required List<PassengerListExportIssue> issues,
  }) {
    // responsibleId → nomes dos COLOs (lista atual do veículo/dia).
    final colosByResponsible = <String, List<String>>{};
    // passengerId (COLO) → nome resolvido do responsável.
    final coloResolvedName = <String, String>{};
    // passengerId (COLO) → responsibleId (chave de cor).
    final coloGroupKey = <String, String>{};

    for (final row in draftRows) {
      if (!row.isColo || row.isUnresolvedPassenger) continue;
      final colo = passengerById(row.passengerId);
      if (colo == null) continue;

      final display = ColoResponsibleDisplay.resolve(
        colo: colo,
        passengerById: passengerById,
      );
      if (display.inconsistent) {
        issues.add(
          PassengerListExportIssue(
            kind: PassengerListExportIssueKind.inconsistentColoResponsibleLink,
            allocationId: row.allocationId,
            passengerId: row.passengerId,
            message:
                'Colo ${row.passengerId} com vínculo de responsável '
                'inconsistente (alocação ${row.allocationId}).',
          ),
        );
        continue;
      }

      final rid = colo.responsiblePassengerId!.trim();
      final respName = passengerById(rid)!.name;
      coloResolvedName[row.passengerId] = respName;
      coloGroupKey[row.passengerId] = rid;
      colosByResponsible.putIfAbsent(rid, () => <String>[]).add(row.fullName!);
    }

    for (final entry in colosByResponsible.entries) {
      entry.value.sort((a, b) => a.compareTo(b));
    }

    final colors = PassengerListColoGroupColors.assign(colosByResponsible.keys);

    return [
      for (final row in draftRows)
        _applyColoEnrichment(
          row: row,
          coloResolvedName: coloResolvedName,
          coloGroupKey: coloGroupKey,
          colosByResponsible: colosByResponsible,
          colors: colors,
        ),
    ];
  }

  static PassengerListPassengerData _applyColoEnrichment({
    required PassengerListPassengerData row,
    required Map<String, String> coloResolvedName,
    required Map<String, String> coloGroupKey,
    required Map<String, List<String>> colosByResponsible,
    required Map<String, int> colors,
  }) {
    if (row.isColo) {
      final rid = coloGroupKey[row.passengerId];
      if (rid == null) return row;
      return PassengerListPassengerData(
        allocationId: row.allocationId,
        passengerId: row.passengerId,
        sequenceNumber: row.sequenceNumber,
        fullName: row.fullName,
        documentType: row.documentType,
        documentNumber: row.documentNumber,
        stopId: row.stopId,
        stopName: row.stopName,
        stopSequence: row.stopSequence,
        hasUnresolvedStop: row.hasUnresolvedStop,
        isMinor: row.isMinor,
        isStudent: row.isStudent,
        needsResponsible: true,
        responsibleName: coloResolvedName[row.passengerId],
        isUnresolvedPassenger: row.isUnresolvedPassenger,
        isColo: true,
        linkedColoNames: const [],
        groupFillArgb: colors[rid],
      );
    }

    final linked = colosByResponsible[row.passengerId];
    if (linked == null || linked.isEmpty) return row;
    return PassengerListPassengerData(
      allocationId: row.allocationId,
      passengerId: row.passengerId,
      sequenceNumber: row.sequenceNumber,
      fullName: row.fullName,
      documentType: row.documentType,
      documentNumber: row.documentNumber,
      stopId: row.stopId,
      stopName: row.stopName,
      stopSequence: row.stopSequence,
      hasUnresolvedStop: row.hasUnresolvedStop,
      isMinor: row.isMinor,
      isStudent: row.isStudent,
      needsResponsible: row.needsResponsible,
      responsibleName: row.responsibleName,
      isUnresolvedPassenger: row.isUnresolvedPassenger,
      isColo: false,
      linkedColoNames: List<String>.unmodifiable(linked),
      groupFillArgb: colors[row.passengerId],
    );
  }
}
