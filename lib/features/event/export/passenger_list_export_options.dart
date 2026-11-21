import 'passenger_list_export_models.dart';

/// Tipo da lista exportável (M7).
enum PassengerListExportKind {
  /// Lista completa — capitão (documentos + IDA/VOLTA).
  full,

  /// Lista simplificada — passageiros (sem documentos/check-in).
  simple,
}

/// Formato do arquivo gerado.
enum PassengerListExportFormat { pdf, docx }

/// Opções escolhidas na interface de exportação.
class PassengerListExportOptions {
  final PassengerListExportKind kind;
  final PassengerListExportFormat format;
  final PassengerListSortMode sortMode;

  const PassengerListExportOptions({
    required this.kind,
    required this.format,
    required this.sortMode,
  });
}

/// Resultado da operação de exportação (sem dados documentais nas mensagens).
enum PassengerListExportStatus {
  success,
  cancelled,
  blocked,
  unauthorized,
  notFound,
  generationFailed,
  deliveryFailed,
}

class PassengerListExportResultUi {
  final PassengerListExportStatus status;
  final String message;
  final String? fileName;

  const PassengerListExportResultUi({
    required this.status,
    required this.message,
    this.fileName,
  });

  bool get isSuccess => status == PassengerListExportStatus.success;
}
