import 'passenger_list_export_options.dart';

/// Nomes de arquivo sanitizados (sem dados documentais ou de passageiros).
abstract class PassengerListExportFilename {
  static String build({
    required PassengerListExportKind kind,
    required PassengerListExportFormat format,
    required String vehicleName,
    required String dayLabel,
  }) {
    final tipo = kind == PassengerListExportKind.full
        ? 'Lista_Completa'
        : 'Lista_Simplificada';
    final veiculo = sanitize(vehicleName).isEmpty
        ? 'Veiculo'
        : sanitize(vehicleName);
    final dia = sanitize(dayLabel).isEmpty ? 'Dia' : sanitize(dayLabel);
    final ext = format == PassengerListExportFormat.pdf ? 'pdf' : 'docx';
    return '${tipo}_${veiculo}_$dia.$ext';
  }

  /// Remove caracteres inválidos em Windows/macOS/Android/iOS/Web.
  static String sanitize(String raw) {
    final cleaned = raw
        .trim()
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
        .replaceAll(RegExp(r'\s+'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_|_$'), '');
    return cleaned;
  }
}
