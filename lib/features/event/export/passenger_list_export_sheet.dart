import '../../../app/operational_ui_boundary.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/auth_mode.dart';
import '../../../core/config/backend_mode.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../data/authorization_providers.dart';
import '../../../data/providers.dart';
import '../../../domain/models.dart';
import '../../../domain/repositories/repositories_provider.dart';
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
    final isSupabase = ref.watch(backendModeProvider) == BackendMode.supabase;

    Widget body;
    if (isSupabase) {
      body = _buildRemoteBody(context, theme);
    } else {
      body = _buildLocalBody(context, theme);
    }

    return PopScope(
      canPop: !_busy,
      child: Padding(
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
                    color: isDark
                        ? AppColors.borderDark
                        : AppColors.borderLight,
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
              body,
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLocalBody(BuildContext context, ThemeData theme) {
    final store = ref.watch(localStoreProvider);
    final authCtx = ref.watch(authModeProvider) == AuthMode.supabase
        ? ref.watch(authorizationContextProvider)
        : null;
    final authorized = PassengerListExportService.canExport(
      store.user,
      authorizationContext: authCtx,
      eventId: widget.eventId,
      vehicleId: widget.vehicleId,
    );

    if (!authorized) {
      return _buildUnauthorized(
        context,
        theme,
        'A exportação é restrita à coordenação do evento.',
      );
    }

    return _buildOptionsForm(theme, onGenerate: _onGenerateLocal);
  }

  Widget _buildRemoteBody(BuildContext context, ThemeData theme) {
    final access = ref.watch(eventEffectiveAccessProvider(widget.eventId));
    final eventAsync = ref.watchOperational(eventDetailProvider(widget.eventId));
    final vehiclesAsync = ref.watchOperational(eventVehiclesProvider(widget.eventId));
    final daysAsync = ref.watchOperational(eventDaysProvider(widget.eventId));
    final allocationsAsync = ref.watchOperational(
      eventAllocationsProvider(widget.eventId),
    );
    final passengersAsync = ref.watchOperational(eventPassengersProvider(widget.eventId));

    final hasError =
        access.hasError || eventAsync.hasError ||
        vehiclesAsync.hasError ||
        daysAsync.hasError ||
        allocationsAsync.hasError ||
        passengersAsync.hasError;

    if (hasError) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Não foi possível carregar os dados remotos para exportação.',
            style: theme.textTheme.bodyMedium?.copyWith(
              color: AppColors.danger,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: _busy ? null : () => Navigator.of(context).pop(),
                  child: const Text('Fechar'),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: FilledButton(
                  onPressed: _busy ? null : _retryRemoteLoad,
                  child: const Text('Tentar novamente'),
                ),
              ),
            ],
          ),
        ],
      );
    }

    final isLoading =
        access.isLoading ||
        !access.isReady || eventAsync.isLoading || !eventAsync.hasValue ||
        vehiclesAsync.isLoading ||
        daysAsync.isLoading ||
        allocationsAsync.isLoading ||
        passengersAsync.isLoading;

    if (isLoading) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Padding(
            padding: EdgeInsets.symmetric(vertical: AppSpacing.md),
            child: Row(
              children: [
                SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
                SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Text('Carregando dados remotos para exportação...'),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          OutlinedButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Fechar'),
          ),
        ],
      );
    }

    final authorized =
        access.canExportVehicleList(widget.vehicleId);
    if (!authorized) {
      return _buildUnauthorized(
        context,
        theme,
        'Você não tem permissão para exportar listas deste veículo.',
      );
    }

    final event = eventAsync.valueOrNull;
    if (event == null || event.id != widget.eventId) {
      return _buildUnauthorized(context, theme, 'Contexto do evento indisponível.');
    }
    final vehicles = vehiclesAsync.valueOrNull ?? const <Vehicle>[];
    final days = daysAsync.valueOrNull ?? const <EventDay>[];
    final allocations = allocationsAsync.valueOrNull ?? const <Allocation>[];
    final passengers = passengersAsync.valueOrNull ?? const <Passenger>[];

    Vehicle? vehicle;
    for (final v in vehicles) {
      if (v.id == widget.vehicleId && v.eventId == widget.eventId) {
        vehicle = v;
        break;
      }
    }

    if (vehicle == null) {
      return _buildUnauthorized(
        context,
        theme,
        'Veículo não encontrado neste evento. Atualize a tela e tente novamente.',
      );
    }

    if (!days.any((d) => d.id == widget.dayId)) {
      return _buildUnauthorized(
        context,
        theme,
        'O dia selecionado não está mais disponível neste evento.',
      );
    }

    return _buildOptionsForm(
      theme,
      onGenerate: () => _onGenerateRemote(
        access: access,
        vehicle: vehicle!,
        days: days,
        allocations: allocations,
        passengers: passengers,
      ),
    );
  }

  void _retryRemoteLoad() {
    ref.invalidateOperationalEventDetail(widget.eventId);
    ref.invalidate(eventVehiclesProvider(widget.eventId));
    ref.invalidateOperationalEventDays(widget.eventId);
    ref.invalidate(eventAllocationsProvider(widget.eventId));
    ref.invalidate(eventPassengersProvider(widget.eventId));
    final access = ref.read(eventEffectiveAccessProvider(widget.eventId));
    if (access.hasError) {
      ref.invalidate(authorizationHydrationProvider);
      ref.invalidate(eventEffectiveAccessProvider(widget.eventId));
    }
  }

  Widget _buildUnauthorized(
    BuildContext context,
    ThemeData theme,
    String message,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          message,
          style: theme.textTheme.bodyMedium?.copyWith(color: AppColors.danger),
        ),
        const SizedBox(height: AppSpacing.md),
        OutlinedButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Fechar'),
        ),
      ],
    );
  }

  Widget _buildOptionsForm(
    ThemeData theme, {
    required Future<void> Function() onGenerate,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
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
            (PassengerListExportFormat.docx, 'DOCX', 'Arquivo Word editável.'),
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
          onPressed: _canGenerate ? onGenerate : null,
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

  Future<void> _onGenerateLocal() async {
    if (!OperationalUiBoundary.isCurrent(context) || !_canGenerate || _busy) return;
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

    await _finishGeneration(generated: generated, options: options);
  }

  Future<void> _onGenerateRemote({
    required EventEffectiveAccess access,
    required Vehicle vehicle,
    required List<EventDay> days,
    required List<Allocation> allocations,
    required List<Passenger> passengers,
  }) async {
    if (!OperationalUiBoundary.isCurrent(context) || !_canGenerate || _busy) return;
    setState(() => _busy = true);

    final options = PassengerListExportOptions(
      kind: _kind!,
      format: _format!,
      sortMode: _sortMode!,
    );

    final currentAccess = ref.read(
      eventEffectiveAccessProvider(widget.eventId),
    );
    final canExportVehicle =
        access.isReady &&
        access.canExportVehicleList(widget.vehicleId) &&
        currentAccess.isReady &&
        currentAccess.canExportVehicleList(widget.vehicleId);
    final eventAsync = ref.readOperational(eventDetailProvider(widget.eventId));
    final event = eventAsync.valueOrNull;
    final vehicleMatchesEvent = vehicle.eventId == widget.eventId &&
        !eventAsync.isLoading && !eventAsync.hasError && event?.id == widget.eventId;

    final activeAllocations = allocations
        .where(
          (a) =>
              a.vehicleId == widget.vehicleId &&
              a.dayId == widget.dayId &&
              a.isActive,
        )
        .toList(growable: false);
    final passengersById = <String, Passenger>{
      for (final p in passengers) p.id: p,
    };

    final generated = await PassengerListExportService.generateFromData(
      eventId: widget.eventId,
      event: event,
      vehicle: vehicleMatchesEvent ? vehicle : null,
      vehicleId: widget.vehicleId,
      days: days,
      dayId: widget.dayId,
      dayLabel: widget.dayLabel,
      allocations: activeAllocations,
      passengersById: passengersById,
      options: options,
      departureMinutes: vehicle.remoteDepartureFor(widget.dayId)?.departureMinutes,
      departureLabel: vehicle.remoteDepartureFor(widget.dayId)?.departureLabel,
      authorizationContext: currentAccess.context,
      authorizedOverride: canExportVehicle,
    );

    await _finishGeneration(generated: generated, options: options);
  }

  // Re-read live authority immediately before handing generated bytes to a
  // delivery API. The PDF action dialog can outlive the original authorization.
  bool _canDeliverCurrentDocument() {
    if (!mounted || !OperationalUiBoundary.isCurrent(context)) return false;
    if (ref.read(backendModeProvider) != BackendMode.supabase) return true;
    final access = ref.read(eventEffectiveAccessProvider(widget.eventId));
    return access.isReady && access.canExportVehicleList(widget.vehicleId);
  }

  bool _checkDeliveryAuthority() {
    if (!mounted || !OperationalUiBoundary.isCurrent(context)) return false;
    if (_canDeliverCurrentDocument()) return true;
    setState(() => _busy = false);
    _showMessage(const PassengerListExportResultUi(
      status: PassengerListExportStatus.unauthorized,
      message: 'Você não tem mais permissão para entregar este documento.',
    ));
    return false;
  }

  Future<void> _finishGeneration({
    required ({
      PassengerListExportResultUi result,
      PassengerListGeneratedDocument? document,
    })
    generated,
    required PassengerListExportOptions options,
  }) async {
    if ((!mounted || !OperationalUiBoundary.isCurrent(context))) return;

    if (generated.document == null) {
      setState(() => _busy = false);
      _showMessage(generated.result);
      return;
    }

    if (!_checkDeliveryAuthority()) return;
    final doc = generated.document!;
    PassengerListExportResultUi deliveryResult;

    try {
      if (options.format == PassengerListExportFormat.pdf) {
        final action = await _askPdfAction();
        if ((!mounted || !OperationalUiBoundary.isCurrent(context))) return;
        if (action != null && !_checkDeliveryAuthority()) return;
        if (action == null) {
          deliveryResult = const PassengerListExportResultUi(
            status: PassengerListExportStatus.cancelled,
            message: 'Prévia ou salvamento cancelado.',
          );
        } else if (action == _PdfDeliveryAction.preview) {
          final ok = await PassengerListExportDelivery.previewPdf(
            bytes: doc.bytes,
            fileName: doc.fileName,
            isCurrent: _canDeliverCurrentDocument,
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

    if ((!mounted || !OperationalUiBoundary.isCurrent(context))) return;
    setState(() => _busy = false);
    _showMessage(deliveryResult);
    if (deliveryResult.isSuccess && (mounted && OperationalUiBoundary.isCurrent(context))) {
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
