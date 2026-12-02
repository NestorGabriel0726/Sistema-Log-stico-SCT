import 'dart:typed_data';

import 'package:pdf/pdf.dart';

import '../../../data/local_app_store.dart';
import '../../../domain/authorization/authorization_models.dart';
import '../../../domain/authorization/permission_resolver.dart';
import '../../../domain/authorization/sct_permission.dart';
import '../../../domain/models.dart';
import 'passenger_list_docx_generator.dart';
import 'passenger_list_export_builder.dart';
import 'passenger_list_export_delivery.dart';
import 'passenger_list_export_filename.dart';
import 'passenger_list_export_models.dart';
import 'passenger_list_export_options.dart';
import 'passenger_list_export_projector.dart';
import 'passenger_list_pdf_generator.dart';
import 'passenger_list_projection_models.dart';

/// Documento gerado em memória (antes da entrega).
class PassengerListGeneratedDocument {
  final Uint8List bytes;
  final String fileName;
  final PassengerListExportOptions options;
  final int passengerCount;

  const PassengerListGeneratedDocument({
    required this.bytes,
    required this.fileName,
    required this.options,
    required this.passengerCount,
  });
}

/// Orquestra M3 → M4 → geradores M5/M6 com proteção administrativa.
///
/// Não escreve no store. Designação operacional de passageiro não autoriza.
abstract class PassengerListExportService {
  /// Autorização local/demo: coordenação, ajudante, capitão e ajudante do capitão.
  /// Com [AuthorizationContext], usa [PermissionResolver] (fail-closed).
  static bool canExport(
    AppUser? user, {
    AuthorizationContext? authorizationContext,
    String? eventId,
  }) {
    if (authorizationContext != null && eventId != null) {
      return const PermissionResolver().can(
        authorizationContext,
        SctPermission.exportLists,
        eventId: eventId,
      );
    }
    if (user == null) return false;
    return user.canManageEvent ||
        user.role == UserRole.coordinatorHelper ||
        user.role == UserRole.captain ||
        user.role == UserRole.captainHelper;
  }

  /// Gera bytes sem entregar (útil para testes e prévia).
  static Future<
    ({
      PassengerListExportResultUi result,
      PassengerListGeneratedDocument? document,
    })
  >
  generate({
    required LocalAppStore store,
    required String vehicleId,
    required String dayId,
    required String dayLabel,
    required PassengerListExportOptions options,
    AuthorizationContext? authorizationContext,
  }) async {
    final vehiclePreview = store.vehicleById(vehicleId);
    final eventId = vehiclePreview?.eventId;
    if (!canExport(
      store.user,
      authorizationContext: authorizationContext,
      eventId: eventId,
    )) {
      return (
        result: const PassengerListExportResultUi(
          status: PassengerListExportStatus.unauthorized,
          message: 'Você não tem permissão para exportar listas neste evento.',
        ),
        document: null,
      );
    }

    final vehicle = store.vehicleById(vehicleId);
    if (vehicle == null) {
      return (
        result: const PassengerListExportResultUi(
          status: PassengerListExportStatus.notFound,
          message: 'Veículo não encontrado. Atualize a tela e tente novamente.',
        ),
        document: null,
      );
    }
    final days = store.daysForEvent(vehicle.eventId);
    if (!days.any((d) => d.id == dayId)) {
      return (
        result: const PassengerListExportResultUi(
          status: PassengerListExportStatus.notFound,
          message:
              'O dia selecionado não está mais disponível. Selecione outro dia.',
        ),
        document: null,
      );
    }

    final prepared = PassengerListExportBuilder.prepare(
      store: store,
      vehicleId: vehicleId,
      dayId: dayId,
      sortMode: options.sortMode,
    );

    try {
      final bytes = switch (options.kind) {
        PassengerListExportKind.full => await _generateFull(
          prepared,
          options.format,
        ),
        PassengerListExportKind.simple => await _generateSimple(
          prepared,
          options.format,
        ),
      };

      if (bytes == null) {
        return (
          result: const PassengerListExportResultUi(
            status: PassengerListExportStatus.blocked,
            message:
                'Não foi possível gerar a lista: há inconsistências nas '
                'alocações deste veículo neste dia. Verifique passageiros '
                'ausentes ou alocações duplicadas e tente novamente.',
          ),
          document: null,
        );
      }

      final fileName = PassengerListExportFilename.build(
        kind: options.kind,
        format: options.format,
        vehicleName: vehicle.name,
        dayLabel: dayLabel,
      );

      return (
        result: PassengerListExportResultUi(
          status: PassengerListExportStatus.success,
          message: _successMessage(options),
          fileName: fileName,
        ),
        document: PassengerListGeneratedDocument(
          bytes: bytes,
          fileName: fileName,
          options: options,
          passengerCount: prepared.data.header.passengerCount,
        ),
      );
    } on PdfException {
      return (
        result: const PassengerListExportResultUi(
          status: PassengerListExportStatus.generationFailed,
          message:
              'Um registro da lista é grande demais para caber em uma página. '
              'Ajuste o texto longo (nome, documento ou observações) e tente novamente.',
        ),
        document: null,
      );
    } catch (_) {
      return (
        result: const PassengerListExportResultUi(
          status: PassengerListExportStatus.generationFailed,
          message: 'Falha ao gerar o documento. Tente novamente em instantes.',
        ),
        document: null,
      );
    }
  }

  /// Gera e entrega o arquivo. [preferPdfPreview] usa prévia para PDF.
  static Future<PassengerListExportResultUi> generateAndDeliver({
    required LocalAppStore store,
    required String vehicleId,
    required String dayId,
    required String dayLabel,
    required PassengerListExportOptions options,
    bool preferPdfPreview = true,
    Future<Uri?> Function({
      required Uint8List bytes,
      required String fileName,
      required PassengerListExportFormat format,
    })?
    saveOverride,
    Future<bool> Function({required Uint8List bytes, required String fileName})?
    previewPdfOverride,
  }) async {
    final generated = await generate(
      store: store,
      vehicleId: vehicleId,
      dayId: dayId,
      dayLabel: dayLabel,
      options: options,
    );
    if (generated.document == null) return generated.result;

    final doc = generated.document!;
    try {
      if (options.format == PassengerListExportFormat.pdf &&
          preferPdfPreview &&
          PassengerListExportDelivery.supportsPdfPreview) {
        final preview =
            previewPdfOverride ?? PassengerListExportDelivery.previewPdf;
        final ok = await preview(bytes: doc.bytes, fileName: doc.fileName);
        if (!ok) {
          return const PassengerListExportResultUi(
            status: PassengerListExportStatus.cancelled,
            message: 'Prévia ou impressão cancelada.',
          );
        }
        return PassengerListExportResultUi(
          status: PassengerListExportStatus.success,
          message: generated.result.message,
          fileName: doc.fileName,
        );
      }

      final save = saveOverride ?? PassengerListExportDelivery.saveBytes;
      final uri = await save(
        bytes: doc.bytes,
        fileName: doc.fileName,
        format: options.format,
      );
      if (uri == null) {
        return const PassengerListExportResultUi(
          status: PassengerListExportStatus.cancelled,
          message: 'Salvamento cancelado.',
        );
      }
      return PassengerListExportResultUi(
        status: PassengerListExportStatus.success,
        message: generated.result.message,
        fileName: doc.fileName,
      );
    } catch (_) {
      return const PassengerListExportResultUi(
        status: PassengerListExportStatus.deliveryFailed,
        message:
            'O documento foi gerado, mas não foi possível salvar ou compartilhar. '
            'Verifique as permissões do dispositivo e tente novamente.',
      );
    }
  }

  static Future<Uint8List?> _generateFull(
    PassengerListExportResult prepared,
    PassengerListExportFormat format,
  ) async {
    final projected = PassengerListExportProjector.projectFull(prepared);
    switch (projected) {
      case FullPassengerListProjectionBlocked():
        return null;
      case FullPassengerListProjectionSuccess(:final data):
        return switch (format) {
          PassengerListExportFormat.pdf =>
            PassengerListPdfGenerator.generateFull(data),
          PassengerListExportFormat.docx =>
            PassengerListDocxGenerator.generateFull(data),
        };
    }
  }

  static Future<Uint8List?> _generateSimple(
    PassengerListExportResult prepared,
    PassengerListExportFormat format,
  ) async {
    final projected = PassengerListExportProjector.projectSimple(prepared);
    switch (projected) {
      case SimplePassengerListProjectionBlocked():
        return null;
      case SimplePassengerListProjectionSuccess(:final data):
        return switch (format) {
          PassengerListExportFormat.pdf =>
            PassengerListPdfGenerator.generateSimple(data),
          PassengerListExportFormat.docx =>
            PassengerListDocxGenerator.generateSimple(data),
        };
    }
  }

  static String _successMessage(PassengerListExportOptions options) {
    final tipo = options.kind == PassengerListExportKind.full
        ? 'completa'
        : 'simplificada';
    final formato = options.format == PassengerListExportFormat.pdf
        ? 'PDF'
        : 'DOCX';
    final ordem = options.sortMode == PassengerListSortMode.alphabetical
        ? 'ordem alfabética'
        : 'ordem por pontos de parada';
    return 'Lista $tipo ($formato) gerada com $ordem.';
  }
}
