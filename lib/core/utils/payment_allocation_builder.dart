import '../../domain/models.dart';

/// Resolve [PaymentAllocationSpec] em [PaymentAllocation] com snapshots.
///
/// Retorna mensagem de erro ou a lista resolvida.
({String? error, List<PaymentAllocation> allocations}) buildPaymentAllocations({
  required List<PaymentAllocationSpec> specs,
  required Map<String, Passenger> passengersById,
  required Map<int, Passenger> passengersByDraftIndex,
  required Map<String, EventDay> daysById,
  required Set<String> allowedPassengerIds,
  Map<String, Passenger> lookupPassengersById = const {},
  TransportEvent? event,
}) {
  if (specs.isEmpty) {
    return (error: null, allocations: const <PaymentAllocation>[]);
  }

  final seen = <String>{};
  final out = <PaymentAllocation>[];

  for (final spec in specs) {
    if (spec.amountCents < 0) {
      return (
        error: 'Alocação com valor negativo não é permitida.',
        allocations: const [],
      );
    }
    // Células com zero não geram alocação artificial.
    if (spec.amountCents == 0) continue;

    Passenger? passenger;
    if (spec.passengerId != null && spec.passengerId!.isNotEmpty) {
      passenger =
          passengersById[spec.passengerId] ??
          lookupPassengersById[spec.passengerId];
    } else if (spec.passengerDraftIndex != null) {
      passenger = passengersByDraftIndex[spec.passengerDraftIndex!];
    }
    if (passenger == null) {
      return (
        error: 'Passageiro da alocação não encontrado na passagem.',
        allocations: const [],
      );
    }
    if (!allowedPassengerIds.contains(passenger.id)) {
      return (
        error: 'Passageiro ${passenger.name} não pertence a esta passagem.',
        allocations: const [],
      );
    }
    final paying = event == null
        ? passenger.isPayingPassenger
        : passenger.isPayingForEvent(event);
    if (!paying) {
      return (
        error:
            'Colo isento não pode ser beneficiário de pagamento '
            '(${passenger.name}).',
        allocations: const [],
      );
    }

    final day = daysById[spec.dayId];
    if (day == null) {
      return (
        error: 'Dia do evento informado não existe neste evento.',
        allocations: const [],
      );
    }

    final dupKey = PaymentAllocationTotals.key(passenger.id, day.id);
    if (!seen.add(dupKey)) {
      return (
        error:
            'Combinação passageiro/dia duplicada na mesma transação: '
            '${passenger.name} / ${day.label}.',
        allocations: const [],
      );
    }

    out.add(
      PaymentAllocation(
        passengerId: passenger.id,
        passengerNameSnapshot: passenger.name,
        dayId: day.id,
        eventDate: CivilDate.fromLocalDateTime(day.date),
        amountCents: spec.amountCents,
      ),
    );
  }

  return (error: null, allocations: out);
}
