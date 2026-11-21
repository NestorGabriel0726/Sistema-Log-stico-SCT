import 'passenger_list_export_models.dart';
import 'passenger_list_name_sort.dart';

/// Ordenação e numeração sequencial da lista preparada (sem efeitos colaterais).
abstract class PassengerListSorter {
  /// Ordena [passengers] conforme [mode] e atribui [sequenceNumber] a partir de 1.
  ///
  /// Não altera a lista de entrada; retorna uma nova lista.
  static List<PassengerListPassengerData> sortAndNumber({
    required List<PassengerListPassengerData> passengers,
    required PassengerListSortMode mode,
  }) {
    final sorted = List<PassengerListPassengerData>.from(passengers);
    switch (mode) {
      case PassengerListSortMode.alphabetical:
        sorted.sort(_compareAlphabetical);
      case PassengerListSortMode.byStop:
        sorted.sort(_compareByStop);
    }
    return [
      for (var i = 0; i < sorted.length; i++) sorted[i].copyWithSequence(i + 1),
    ];
  }

  static int _compareAlphabetical(
    PassengerListPassengerData a,
    PassengerListPassengerData b,
  ) {
    return PassengerListNameSort.compareNames(
      nameA: a.fullName,
      passengerIdA: a.passengerId,
      nameB: b.fullName,
      passengerIdB: b.passengerId,
    );
  }

  /// Pontos conhecidos por [stopSequence]; sem ponto / não resolvido no final.
  static int _compareByStop(
    PassengerListPassengerData a,
    PassengerListPassengerData b,
  ) {
    final aHas = !a.hasUnresolvedStop && a.stopSequence != null;
    final bHas = !b.hasUnresolvedStop && b.stopSequence != null;
    if (aHas && bHas) {
      final byStop = a.stopSequence!.compareTo(b.stopSequence!);
      if (byStop != 0) return byStop;
      return _compareAlphabetical(a, b);
    }
    if (aHas && !bHas) return -1;
    if (!aHas && bHas) return 1;
    return _compareAlphabetical(a, b);
  }
}
