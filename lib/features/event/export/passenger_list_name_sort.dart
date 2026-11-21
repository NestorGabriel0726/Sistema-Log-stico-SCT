/// Comparação determinística de nomes para ordenação alfabética (pt-BR).
///
/// Comportamento documentado:
/// - Comparação sem distinção entre maiúsculas e minúsculas;
/// - Diacríticos portugueses são normalizados para a letra base na chave de
///   ordenação (Á/À/Ã/Â → A, Ç → C, etc.), mantendo o nome original intacto;
/// - Sem collation nativa pt-BR no runtime; a normalização cobre o alfabeto
///   acentuado comum do português;
/// - Desempate estável por [passengerId] quando as chaves de nome coincidem.
abstract class PassengerListNameSort {
  /// Chave de ordenação derivada do nome exibido (não altera o nome original).
  static String sortKey(String? name) {
    final raw = (name ?? '').trim();
    if (raw.isEmpty) return '';
    return _foldDiacritics(raw.toLowerCase());
  }

  /// Compara dois nomes; empate → [passengerIdA] vs [passengerIdB].
  static int compareNames({
    required String? nameA,
    required String passengerIdA,
    required String? nameB,
    required String passengerIdB,
  }) {
    final byName = sortKey(nameA).compareTo(sortKey(nameB));
    if (byName != 0) return byName;
    return passengerIdA.compareTo(passengerIdB);
  }

  static String _foldDiacritics(String input) {
    final buffer = StringBuffer();
    for (final unit in input.runes) {
      buffer.writeCharCode(_foldCodeUnit(unit));
    }
    return buffer.toString();
  }

  static int _foldCodeUnit(int code) {
    switch (code) {
      case 0x00E0: // à
      case 0x00E1: // á
      case 0x00E2: // â
      case 0x00E3: // ã
      case 0x00E4: // ä
      case 0x00E5: // å
        return 0x61; // a
      case 0x00E7: // ç
        return 0x63; // c
      case 0x00E8: // è
      case 0x00E9: // é
      case 0x00EA: // ê
      case 0x00EB: // ë
        return 0x65; // e
      case 0x00EC: // ì
      case 0x00ED: // í
      case 0x00EE: // î
      case 0x00EF: // ï
        return 0x69; // i
      case 0x00F1: // ñ
        return 0x6E; // n
      case 0x00F2: // ò
      case 0x00F3: // ó
      case 0x00F4: // ô
      case 0x00F5: // õ
      case 0x00F6: // ö
        return 0x6F; // o
      case 0x00F9: // ù
      case 0x00FA: // ú
      case 0x00FB: // û
      case 0x00FC: // ü
        return 0x75; // u
      case 0x00FD: // ý
      case 0x00FF: // ÿ
        return 0x79; // y
      default:
        return code;
    }
  }
}
