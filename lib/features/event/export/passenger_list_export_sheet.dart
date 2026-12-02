import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/auth_mode.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../data/authorization_providers.dart';
import '../../../data/providers.dart';
import 'passenger_list_export_delivery.dart';
import 'passenger_list_export_models.dart';
import 'passenger_list_export_options.dart';
import 'passenger_list_export_service.dart';

/// Abre o bottom sheet de exportação da lista do veículo/dia atuais.
Future<void> showPassengerListExportSheet({
  required BuildContext context,
  required WidgetRef ref,
  required String eventId,
  required String vehicleId,
  required String dayId,
  required String dayLabel,
  required String vehicleName,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) {
      return PassengerListExportSheet(
        eventId: eventId,
        vehicleId: vehicleId,
        dayId: dayId,
        dayLabel: dayLabel,
        vehicleName: vehicleName,
      );
    },
  );
}

class PassengerListExportSheet extends ConsumerStatefulWidget {
  final String eventId;
  final String vehicleId;
  final String dayId;
  final String dayLabel;
  final String vehicleName;

  const PassengerListExportSheet({
    super.key,
    required this.eventId,
    required this.vehicleId,
    required this.dayId,
    required this.dayLabel,
    required this.vehicleName,
  });

  @override
  ConsumerState<PassengerListExportSheet> createState() =>
      _PassengerListExportSheetState();
}

class _PassengerListExportSheetState
    extends ConsumerState<PassengerListExportSheet> {
  PassengerListExportKind? _kind;
  PassengerListExportFormat? _format;
  PassengerListSortMode? _sortMode;
  bool _busy = false;

  bool get _canGenerate =>
      !_busy && _kind != null && _format != null && _sortMode != null;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final store = ref.watch(localStoreProvider);
    final authCtx = ref.watch(authModeProvider) == AuthMode.supabase
        ? ref.watch(authorizationContextProvider)
        : null;
    final authorized = PassengerListExportService.canExport(
      store.user,
      authorizationContext: authCtx,
      eventId: widget.eventId,
    );

    return Padding(
      padding: EdgeInsets.only(
        left: AppSpacing.lg,
        right: AppSpacing.lg,
        top: AppSpacing.md,
        bottom: MediaQuery.of(context).viewInsets.bottom + AppSpacing.lg,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: Container(
                width: 40,
                height: 4,
                margin: const EdgeInsets.only(bottom: AppSpacing.md),
                decoration: BoxDecoration(
                  color: isDark ? AppColors.borderDark : AppColors.borderLight,
                  borderRadius: BorderRadius.circular(AppSpacing.radiusFull),
                ),
              ),
            ),
            Text('Exportar lista', style: theme.textTheme.titleMedium),
            const SizedBox(height: AppSpacing.xs),
            Text(
              '${widget.vehicleName} · ${widget.dayLabel}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: cs.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: AppSpacing.lg),
            if (!authorized) ...[
              Text(
                'A exportação é restrita à coordenação do evento.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: AppColors.danger,
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              OutlinedButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Fechar'),
              ),
            ] else ...[
              _sectionTitle(theme, 'Tipo da lista'),
              _choice<PassengerListExportKind>(
                value: _kind,
                options: const [
                  (
                    PassengerListExportKind.full,
                    'Completa — Capitão',
                    'Documentos e campos manuais IDA/VOLTA.',
                  ),
                  (
                    PassengerListExportKind.simple,
                    'Simplificada — Passageiros',
                    'Sem documentos pessoais nem check-in.',
                  ),
                ],
                onChanged: (v) => setState(() => _kind = v),
              ),
              const SizedBox(height: AppSpacing.md),
              _sectionTitle(theme, 'Formato'),
              _choice<PassengerListExportFormat>(
                value: _format,
                options: const [
                  (PassengerListExportFormat.pdf, 'PDF', 'Prévia e impressão.'),
                  (
                    PassengerListExportFormat.docx,
                    'DOCX',
                    'Arquivo Word editável.',
                  ),
                ],
                onChanged: (v) => setState(() => _format = v),
              ),
              const SizedBox(height: AppSpacing.md),
              _sectionTitle(theme, 'Ordenação'),
              _choice<PassengerListSortMode>(
                value: _sortMode,
                options: const [
                  (
                    PassengerListSortMode.alphabetical,
                    'Ordem alfabética',
                    'Por nome completo.',
                  ),
                  (
                    PassengerListSortMode.byStop,
                    'Ordem por pontos de parada',
                    'Sequência do veículo; sem ponto ao final.',
                  ),
                ],
                onChanged: (v) => setState(() => _sortMode = v),
              ),
              const SizedBox(height: AppSpacing.lg),
              FilledButton.icon(
                onPressed: _canGenerate ? _onGenerate : null,
                icon: _busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.description_outlined, size: 18),
                label: Text(_busy ? 'Gerando…' : 'Gerar documento'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _sectionTitle(ThemeData theme, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Text(text, style: theme.textTheme.titleSmall),
    );
  }

  Widget _choice<T>({
    required T? value,
    required List<(T, String, String)> options,
    required ValueChanged<T> onChanged,
  }) {
    return RadioGroup<T>(
      groupValue: value,
      onChanged: (v) {
        if (_busy || v == null) return;
        onChanged(v);
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final opt in options)
            RadioListTile<T>(
              value: opt.$1,
              enabled: !_busy,
              title: Text(opt.$2),
              subtitle: Text(opt.$3),
              contentPadding: EdgeInsets.zero,
              dense: true,
            ),
        ],
      ),
    );
  }

  Future<void> _onGenerate() async {
    if (!_canGenerate || _busy) return;
    setState(() => _busy = true);

    final store = ref.read(localStoreProvider);
    final options = PassengerListExportOptions(
      kind: _kind!,
      format: _format!,
      sortMode: _sortMode!,
    );

    final authCtx = ref.read(authModeProvider) == AuthMode.supabase
        ? ref.read(authorizationContextProvider)
        : null;
    final generated = await PassengerListExportService.generate(
      store: store,
      vehicleId: widget.vehicleId,
      dayId: widget.dayId,
      dayLabel: widget.dayLabel,
      options: options,
      authorizationContext: authCtx,
    );

    if (!mounted) return;

    if (generated.document == null) {
      setState(() => _busy = false);
      _showMessage(generated.result);
      return;
    }

    final doc = generated.document!;
    PassengerListExportResultUi deliveryResult;

    try {
      if (options.format == PassengerListExportFormat.pdf) {
        final action = await _askPdfAction();
        if (!mounted) return;
        if (action == null) {
          deliveryResult = const PassengerListExportResultUi(
            status: PassengerListExportStatus.cancelled,
            message: 'Prévia ou salvamento cancelado.',
          );
        } else if (action == _PdfDeliveryAction.preview) {
          final ok = await PassengerListExportDelivery.previewPdf(
            bytes: doc.bytes,
            fileName: doc.fileName,
          );
          deliveryResult = ok
              ? PassengerListExportResultUi(
                  status: PassengerListExportStatus.success,
                  message: generated.result.message,
                  fileName: doc.fileName,
                )
              : const PassengerListExportResultUi(
                  status: PassengerListExportStatus.cancelled,
                  message: 'Prévia ou impressão cancelada.',
                );
        } else {
          final uri = await PassengerListExportDelivery.saveBytes(
            bytes: doc.bytes,
            fileName: doc.fileName,
            format: options.format,
          );
          deliveryResult = uri == null
              ? const PassengerListExportResultUi(
                  status: PassengerListExportStatus.cancelled,
                  message: 'Salvamento cancelado.',
                )
              : PassengerListExportResultUi(
                  status: PassengerListExportStatus.success,
                  message: generated.result.message,
                  fileName: doc.fileName,
                );
        }
      } else {
        final uri = await PassengerListExportDelivery.saveBytes(
          bytes: doc.bytes,
          fileName: doc.fileName,
          format: options.format,
        );
        deliveryResult = uri == null
            ? const PassengerListExportResultUi(
                status: PassengerListExportStatus.cancelled,
                message: 'Salvamento cancelado.',
              )
            : PassengerListExportResultUi(
                status: PassengerListExportStatus.success,
                message: generated.result.message,
                fileName: doc.fileName,
              );
      }
    } catch (_) {
      deliveryResult = const PassengerListExportResultUi(
        status: PassengerListExportStatus.deliveryFailed,
        message:
            'O documento foi gerado, mas não foi possível salvar ou compartilhar.',
      );
    }

    if (!mounted) return;
    setState(() => _busy = false);
    _showMessage(deliveryResult);
    if (deliveryResult.isSuccess && mounted) {
      Navigator.of(context).pop();
    }
  }

  Future<_PdfDeliveryAction?> _askPdfAction() {
    return showDialog<_PdfDeliveryAction>(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          title: const Text('Documento PDF gerado'),
          content: const Text(
            'Escolha como deseja continuar com a lista em PDF.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancelar'),
            ),
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(_PdfDeliveryAction.save),
              child: const Text('Salvar arquivo'),
            ),
            FilledButton(
              onPressed: () =>
                  Navigator.of(ctx).pop(_PdfDeliveryAction.preview),
              child: const Text('Pré-visualizar'),
            ),
          ],
        );
      },
    );
  }

  void _showMessage(PassengerListExportResultUi result) {
    final isError =
        result.status != PassengerListExportStatus.success &&
        result.status != PassengerListExportStatus.cancelled;
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(
      SnackBar(
        content: Text(result.message),
        backgroundColor: isError ? AppColors.danger : null,
      ),
    );
  }
}

enum _PdfDeliveryAction { preview, save }
