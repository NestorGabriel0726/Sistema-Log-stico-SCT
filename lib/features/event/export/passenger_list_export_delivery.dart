import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:printing/printing.dart';

import 'passenger_list_export_options.dart';

/// Entrega de bytes gerados (sem persistir no LocalAppStore).
///
/// - PDF: prévia/impressão via [Printing] e/ou salvamento via [FilePicker.saveFile].
/// - DOCX: salvamento/download via [FilePicker.saveFile].
abstract class PassengerListExportDelivery {
  /// Salva ou baixa o arquivo. Retorna `null` se o usuário cancelar.
  static Future<Uri?> saveBytes({
    required Uint8List bytes,
    required String fileName,
    required PassengerListExportFormat format,
  }) {
    return FilePicker.saveFile(
      fileName: fileName,
      bytes: bytes,
      mimeType: mimeTypeFor(format),
      dialogTitle: 'Salvar lista de passageiros',
    );
  }

  /// Prévia / impressão / compartilhamento nativo do PDF (quando suportado).
  static Future<bool> previewPdf({
    required Uint8List bytes,
    required String fileName,
    bool Function()? isCurrent,
  }) {
    return Printing.layoutPdf(name: fileName, onLayout: (_) async {
      if (isCurrent != null && !isCurrent()) {
        throw StateError('Contexto operacional alterado.');
      }
      return bytes;
    });
  }

  /// Compartilhamento direto do PDF (mobile/desktop quando disponível).
  static Future<void> sharePdf({
    required Uint8List bytes,
    required String fileName,
  }) {
    return Printing.sharePdf(bytes: bytes, filename: fileName);
  }

  static String mimeTypeFor(PassengerListExportFormat format) {
    return switch (format) {
      PassengerListExportFormat.pdf => 'application/pdf',
      PassengerListExportFormat.docx =>
        'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    };
  }

  /// Indica se a prévia PDF via printing deve ser oferecida.
  static bool get supportsPdfPreview {
    // printing cobre Android, iOS, Web, Windows e macOS no pacote atual.
    if (kIsWeb) return true;
    return defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.macOS ||
        defaultTargetPlatform == TargetPlatform.linux;
  }
}
