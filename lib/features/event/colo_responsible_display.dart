import '../../domain/models.dart';

/// Resolução operacional do responsável de um COLO para exibição.
///
/// Fonte de verdade: [Passenger.responsiblePassengerId] → passageiro real
/// na **mesma passagem**. Sem snapshot de nome e sem inventar rótulos.
class ColoResponsibleDisplay {
  /// Texto pronto para UI (ex.: `Responsável: Ana`).
  final String label;

  /// True quando o vínculo não pôde ser resolvido de forma segura.
  final bool inconsistent;

  const ColoResponsibleDisplay({
    required this.label,
    required this.inconsistent,
  });

  /// Resolve o responsável do [colo] via [passengerById].
  ///
  /// [prefix] diferencia listas compactas (`Resp`) de listas gerais.
  static ColoResponsibleDisplay resolve({
    required Passenger colo,
    required Passenger? Function(String id) passengerById,
    String prefix = 'Responsável',
  }) {
    final rid = colo.responsiblePassengerId?.trim();
    if (rid == null || rid.isEmpty) {
      return ColoResponsibleDisplay(
        label: '$prefix: vínculo inconsistente',
        inconsistent: true,
      );
    }
    final resp = passengerById(rid);
    if (resp == null || resp.passageId != colo.passageId) {
      return ColoResponsibleDisplay(
        label: '$prefix: vínculo inconsistente',
        inconsistent: true,
      );
    }
    return ColoResponsibleDisplay(
      label: '$prefix: ${resp.name}',
      inconsistent: false,
    );
  }
}
