import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/ui_bits.dart';
import '../../../data/providers.dart';
import '../../../data/authorization_providers.dart';
import '../../../core/config/backend_mode.dart';
import '../../../domain/repositories/repositories_provider.dart';
import '../../../domain/repositories/vehicles_repository.dart';
import '../../../domain/models.dart';

/// Callback opcional para testes (substitui [showTimePicker]).
typedef VehicleDepartureTimePicker =
    Future<TimeOfDay?> Function({
      required BuildContext context,
      required TimeOfDay initialTime,
      required String helpText,
    });

/// Seção de configuração dos horários de saída por dia do evento.
///
/// Gravação protegida por [AppUser.canManageEvent] no [LocalAppStore].
class VehicleDepartureScheduleSection extends ConsumerWidget {
  final String eventId;
  final String vehicleId;
  final String? vehicleName;

  /// Quando false, a seção permanece visível em modo somente leitura.
  final bool canEdit;

  /// Injeta o seletor de horário (produção usa [showTimePicker]).
  final VehicleDepartureTimePicker? timePicker;

  const VehicleDepartureScheduleSection({
    super.key,
    required this.eventId,
    required this.vehicleId,
    this.vehicleName,
    required this.canEdit,
    this.timePicker,
  });

  static const unsetLabel = 'Não informado';
  static const configuredStatus = 'Configurado';
  static const pendingStatus = 'Pendente';

  static Key dayRowKey(String dayId) =>
      ValueKey('vehicle-departure-day-$dayId');

  static Key timeButtonKey(String dayId) =>
      ValueKey('vehicle-departure-time-$dayId');

  static Key clearButtonKey(String dayId) =>
      ValueKey('vehicle-departure-clear-$dayId');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final remote = ref.watch(backendModeProvider) == BackendMode.supabase;
    final store = remote ? null : ref.watch(localStoreProvider);
    final remoteDays = remote ? ref.watch(eventDaysProvider(eventId)) : null;
    final remoteVehicles = remote ? ref.watch(eventVehiclesProvider(eventId)) : null;
    if (remote && (remoteDays!.hasError || remoteVehicles!.hasError)) {
      return const Text('Não foi possível carregar os horários remotos.');
    }
    if (remote && (remoteDays!.isLoading || remoteVehicles!.isLoading ||
        !remoteDays.hasValue || !remoteVehicles.hasValue)) {
      return const LinearProgressIndicator();
    }
    final days = remote ? remoteDays!.requireValue : store!.daysForEvent(eventId);
    final vehicle = remote ? remoteVehicles!.requireValue.where((v) => v.id == vehicleId).firstOrNull : null;
    if (remote && vehicle == null) return const Text('Veículo não encontrado.');
    final editable = canEdit && (!remote || ref.watch(eventEffectiveAccessProvider(eventId)).canManageEvent);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final title = vehicleName == null || vehicleName!.trim().isEmpty
        ? 'Horários de saída'
        : '${vehicleName!.trim()} — Horários de saída';

    return Column(
      key: const ValueKey('vehicle-departure-schedule-section'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Icon(
              Icons.schedule_outlined,
              size: 18,
              color: AppColors.brand,
            ),
            const SizedBox(width: AppSpacing.xs),
            Expanded(
              child: Text(
                title,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          'Defina o horário de saída deste veículo para cada dia do evento. '
          'Dias sem horário permanecem como “$unsetLabel”.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: cs.onSurfaceVariant,
          ),
        ),
        if (!editable) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(
            'Somente o coordenador pode alterar os horários de saída.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: isDark ? AppColors.warningLight : AppColors.warning,
            ),
          ),
        ],
        const SizedBox(height: AppSpacing.sm),
        if (days.isEmpty)
          Container(
            padding: const EdgeInsets.all(AppSpacing.md),
            decoration: BoxDecoration(
              color: isDark
                  ? AppColors.surfaceElevatedDark
                  : AppColors.canvasLight,
              borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
              border: Border.all(
                color: isDark ? AppColors.borderDark : AppColors.borderLight,
              ),
            ),
            child: Text(
              'Este evento ainda não possui dias cadastrados.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: cs.onSurfaceVariant,
              ),
              textAlign: TextAlign.center,
            ),
          )
        else
          ...days.map((day) {
            final label = remote ? vehicle?.remoteDepartureFor(day.id)?.departureLabel : store!.departureLabelFor(vehicleId, day.id);
            final configured = label != null;
            return Container(
              key: dayRowKey(day.id),
              margin: const EdgeInsets.only(bottom: 6),
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm,
                vertical: 6,
              ),
              decoration: BoxDecoration(
                color: isDark
                    ? AppColors.surfaceElevatedDark
                    : AppColors.surfaceLight,
                borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                border: Border.all(
                  color: configured
                      ? AppColors.brand.withValues(alpha: 0.35)
                      : (isDark ? AppColors.borderDark : AppColors.borderLight),
                ),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          day.label,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          configured ? configuredStatus : pendingStatus,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: configured
                                ? AppColors.brand
                                : cs.onSurfaceVariant,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Flexible(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: Wrap(
                        spacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        alignment: WrapAlignment.end,
                        children: [
                          TextButton(
                            key: timeButtonKey(day.id),
                            onPressed: editable
                                ? () => _pickTime(context, ref, day: day)
                                : null,
                            child: Text(
                              label ?? unsetLabel,
                              style: TextStyle(
                                fontWeight: FontWeight.w600,
                                color: configured
                                    ? AppColors.brand
                                    : cs.onSurfaceVariant,
                              ),
                            ),
                          ),
                          if (editable && configured)
                            IconButton(
                              key: clearButtonKey(day.id),
                              tooltip: 'Limpar horário',
                              icon: const Icon(Icons.clear, size: 18),
                              visualDensity: VisualDensity.compact,
                              onPressed: () => _clear(context, ref, day),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            );
          }),
      ],
    );
  }

  Future<void> _pickTime(
    BuildContext context,
    WidgetRef ref, {
    required EventDay day,
  }) async {
    final remote = ref.read(backendModeProvider) == BackendMode.supabase;
    final currentMinutes = remote
        ? ref.read(eventVehiclesProvider(eventId)).valueOrNull?.where((v) => v.id == vehicleId).firstOrNull?.remoteDepartureFor(day.id)?.departureMinutes
        : ref.read(localStoreProvider).departureMinutesFor(vehicleId, day.id);
    final initial = currentMinutes == null
        ? const TimeOfDay(hour: 6, minute: 0)
        : TimeOfDay(hour: currentMinutes ~/ 60, minute: currentMinutes % 60);

    final helpText = 'Horário de saída — ${day.label}';
    final picked = timePicker != null
        ? await timePicker!(
            context: context,
            initialTime: initial,
            helpText: helpText,
          )
        : await showTimePicker(
            context: context,
            initialTime: initial,
            initialEntryMode: TimePickerEntryMode.input,
            helpText: helpText,
            cancelText: 'Cancelar',
            confirmText: 'Salvar',
            hourLabelText: 'Hora',
            minuteLabelText: 'Minuto',
          );
    if (picked == null || !context.mounted) return;

    final minutes = VehicleDaySchedule.timeOfDayToMinutes(
      picked.hour,
      picked.minute,
    );
    final result = remote
        ? await _writeRemote(ref, day.id, minutes)
        : ref.read(localStoreProvider).setVehicleDayDeparture(
            vehicleId: vehicleId, dayId: day.id, departureMinutes: minutes);
    if (context.mounted) {
      await showStoreMessage(context, result);
    }
  }

  Future<void> _clear(BuildContext context, WidgetRef ref, EventDay day) async {
    final result = ref.read(backendModeProvider) == BackendMode.supabase
        ? await _writeRemote(ref, day.id, null)
        : ref.read(localStoreProvider).clearVehicleDayDeparture(vehicleId: vehicleId, dayId: day.id);
    if (context.mounted) {
      await showStoreMessage(context, result);
    }
  }

  Future<StoreResult> _writeRemote(WidgetRef ref, String dayId, int? minutes) async {
    final access = ref.read(eventEffectiveAccessProvider(eventId));
    if (!canEdit || !access.isReady || !access.canManageEvent) {
      return const StoreResult.error('Sem permissão.');
    }
    final repo = ref.read(vehiclesRepositoryProvider);
    if (repo is! RemoteVehicleDepartureRepository) {
      return const StoreResult.error('Horários remotos indisponíveis.');
    }
    final result = await (repo as RemoteVehicleDepartureRepository).setDeparture(
      vehicleId: vehicleId, dayId: dayId, departureMinutes: minutes);
    if (ref.context.mounted) ref.invalidate(eventVehiclesProvider(eventId));
    return result;
  }
}
