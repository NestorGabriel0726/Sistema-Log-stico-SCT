import 'package:flutter/foundation.dart';

/// Data civil canônica `YYYY-MM-DD`, sem horário nem deslocamento de fuso.
///
/// Representa o dia do calendário escolhido pelo usuário (cadastro/pagamento/
/// snapshot de dia de evento), distinto de timestamps técnicos (`createdAt`).
@immutable
class CivilDate {
  /// Valor canônico `YYYY-MM-DD`.
  final String value;

  static final RegExp _pattern = RegExp(r'^(\d{4})-(\d{2})-(\d{2})$');

  const CivilDate._(this.value);

  /// Interpreta uma string `YYYY-MM-DD`. Lança [FormatException] se inválida.
  factory CivilDate.parse(String raw) {
    final trimmed = raw.trim();
    final match = _pattern.firstMatch(trimmed);
    if (match == null) {
      throw FormatException('Data civil inválida (esperado YYYY-MM-DD): $raw');
    }
    final year = int.parse(match.group(1)!);
    final month = int.parse(match.group(2)!);
    final day = int.parse(match.group(3)!);
    final dt = DateTime(year, month, day);
    if (dt.year != year || dt.month != month || dt.day != day) {
      throw FormatException('Data civil inexistente no calendário: $raw');
    }
    return CivilDate._(
      '${year.toString().padLeft(4, '0')}-'
      '${month.toString().padLeft(2, '0')}-'
      '${day.toString().padLeft(2, '0')}',
    );
  }

  /// Tenta interpretar; retorna null se vazia ou inválida.
  static CivilDate? tryParse(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      return CivilDate.parse(raw);
    } on FormatException {
      return null;
    }
  }

  /// Extrai o dia civil do calendário local de um [DateTime].
  factory CivilDate.fromLocalDateTime(DateTime dateTime) {
    final local = dateTime.isUtc ? dateTime.toLocal() : dateTime;
    return CivilDate.parse(
      '${local.year.toString().padLeft(4, '0')}-'
      '${local.month.toString().padLeft(2, '0')}-'
      '${local.day.toString().padLeft(2, '0')}',
    );
  }

  int get year => int.parse(value.substring(0, 4));
  int get month => int.parse(value.substring(5, 7));
  int get day => int.parse(value.substring(8, 10));

  /// Meia-noite local do dia civil (apenas para exibição/comparação de calendário).
  DateTime get asLocalDateTime => DateTime(year, month, day);

  /// Comparação lexicográfica estável de `YYYY-MM-DD` (sem fuso).
  static int compare(CivilDate a, CivilDate b) => a.value.compareTo(b.value);

  bool isBefore(CivilDate other) => compare(this, other) < 0;
  bool isAfter(CivilDate other) => compare(this, other) > 0;
  bool isOnOrBefore(CivilDate other) => compare(this, other) <= 0;
  bool isOnOrAfter(CivilDate other) => compare(this, other) >= 0;

  @override
  String toString() => value;

  @override
  bool operator ==(Object other) =>
      identical(this, other) || other is CivilDate && other.value == value;

  @override
  int get hashCode => value.hashCode;
}
