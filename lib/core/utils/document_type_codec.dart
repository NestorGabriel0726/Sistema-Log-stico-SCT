/// Normalizador canônico de tipo de documento alinhado à constraint SQL
/// `public.people.document_type CHECK (document_type IN ('RG', 'CPF', 'CERTIDAO', 'OTHER'))`.
///
/// Mantém compatibilidade com valores legados (ex.: `'Certidão'`, `'Outro'`)
/// e variações de caixa/acentuação sem exigir migração de dados existentes.
abstract final class DocumentTypeCodec {
  static const String cpf = 'CPF';
  static const String rg = 'RG';
  static const String certidao = 'CERTIDAO';
  static const String other = 'OTHER';

  /// Códigos canônicos aceitos pelo PostgreSQL e utilizados internamente na UI.
  static const List<String> canonicalCodes = [cpf, rg, certidao, other];

  /// Normaliza [raw] para um dos códigos canônicos ou `null` quando vazio.
  ///
  /// Valores desconhecidos e não vazios são convertidos para [other] para
  /// evitar falhas de dropdown e violações da constraint SQL.
  static String? normalize(String? raw) {
    if (raw == null) return null;
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;

    final folded = _foldAsciiUpper(trimmed);
    switch (folded) {
      case 'CPF':
        return cpf;
      case 'RG':
        return rg;
      case 'CERTIDAO':
        return certidao;
      case 'OTHER':
      case 'OUTRO':
        return other;
      default:
        return other;
    }
  }

  /// Normaliza [raw], aplicando [fallback] quando vazio ou `null`.
  static String normalizeOrDefault(String? raw, {String fallback = cpf}) {
    return normalize(raw) ?? fallback;
  }

  /// Rótulo amigável de apresentação para o código ou valor legado informado.
  static String labelFor(String? value) {
    final code = normalize(value);
    switch (code) {
      case cpf:
        return 'CPF';
      case rg:
        return 'RG';
      case certidao:
        return 'Certidão';
      case other:
        return 'Outro';
      default:
        return '';
    }
  }

  static String _foldAsciiUpper(String input) {
    final upper = input.toUpperCase();
    final buffer = StringBuffer();
    for (var i = 0; i < upper.length; i++) {
      final ch = upper[i];
      switch (ch) {
        case 'Á':
        case 'À':
        case 'Â':
        case 'Ã':
        case 'Ä':
          buffer.write('A');
        case 'É':
        case 'È':
        case 'Ê':
        case 'Ë':
          buffer.write('E');
        case 'Í':
        case 'Ì':
        case 'Î':
        case 'Ï':
          buffer.write('I');
        case 'Ó':
        case 'Ò':
        case 'Ô':
        case 'Õ':
        case 'Ö':
          buffer.write('O');
        case 'Ú':
        case 'Ù':
        case 'Û':
        case 'Ü':
          buffer.write('U');
        case 'Ç':
          buffer.write('C');
        default:
          buffer.write(ch);
      }
    }
    return buffer.toString();
  }
}
