/// Paleta determinística de preenchimento suave para grupos COLO/responsável.
///
/// Chave do grupo: [responsiblePassengerId].
/// A atribuição ordena as chaves alfabeticamente para permanecer estável entre
/// ordenações alfabética e por ponto.
abstract class PassengerListColoGroupColors {
  /// Fundos claros (ARGB opaco) com contraste adequado para texto preto.
  static const List<int> palette = <int>[
    0xFFE8F5E9, // verde
    0xFFE3F2FD, // azul
    0xFFFFF3E0, // laranja
    0xFFF3E5F5, // lilás
    0xFFE0F7FA, // ciano
    0xFFFCE4EC, // rosa
    0xFFF1F8E9, // lima
    0xFFFFF8E1, // âmbar
    0xFFE8EAF6, // índigo
    0xFFEFEBE9, // marrom claro
    0xFFE0F2F1, // teal
    0xFFF9FBE7, // amarelo suave
  ];

  /// Mapa `responsiblePassengerId` → ARGB. Sem colisões silenciosas na lista.
  static Map<String, int> assign(Iterable<String> responsibleIds) {
    final keys =
        responsibleIds
            .map((id) => id.trim())
            .where((id) => id.isNotEmpty)
            .toSet()
            .toList()
          ..sort();
    final used = <int>{};
    final out = <String, int>{};
    for (var i = 0; i < keys.length; i++) {
      final color = i < palette.length
          ? palette[i]
          : _deriveDistinct(keys[i], used);
      used.add(color);
      out[keys[i]] = color;
    }
    return out;
  }

  /// Hex RRGGBB (sem `#`) para sombreamento OOXML.
  static String toDocxHex(int argb) =>
      (argb & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase();

  static int _deriveDistinct(String key, Set<int> used) {
    var hash = 0;
    for (final cu in key.codeUnits) {
      hash = (hash * 31 + cu) & 0x7fffffff;
    }
    for (var attempt = 0; attempt < 360; attempt++) {
      final hue = (hash + attempt * 47) % 360;
      final color = _pastelArgb(hue);
      if (!used.contains(color)) return color;
    }
    // Último recurso: varia canal G a partir do hash.
    for (var g = 0; g < 256; g++) {
      final color = 0xFFEE0000 | (g << 8) | ((hash + g) & 0xFF);
      if (!used.contains(color)) return color;
    }
    return 0xFFF5F5F5;
  }

  /// Pastel HSL aproximado (S≈0.35, L≈0.92) → ARGB.
  static int _pastelArgb(int hueDegrees) {
    final h = (hueDegrees % 360) / 60.0;
    const s = 0.35;
    const l = 0.92;
    final c = (1 - (2 * l - 1).abs()) * s;
    final x = c * (1 - ((h % 2) - 1).abs());
    final m = l - c / 2;
    late final double r1, g1, b1;
    if (h < 1) {
      r1 = c;
      g1 = x;
      b1 = 0;
    } else if (h < 2) {
      r1 = x;
      g1 = c;
      b1 = 0;
    } else if (h < 3) {
      r1 = 0;
      g1 = c;
      b1 = x;
    } else if (h < 4) {
      r1 = 0;
      g1 = x;
      b1 = c;
    } else if (h < 5) {
      r1 = x;
      g1 = 0;
      b1 = c;
    } else {
      r1 = c;
      g1 = 0;
      b1 = x;
    }
    final r = ((r1 + m) * 255).round().clamp(0, 255);
    final g = ((g1 + m) * 255).round().clamp(0, 255);
    final b = ((b1 + m) * 255).round().clamp(0, 255);
    return 0xFF000000 | (r << 16) | (g << 8) | b;
  }
}
