import '../../../app/operational_ui_boundary.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/config/backend_mode.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/ui_bits.dart';
import '../../../data/authorization_providers.dart';
import '../../../data/providers.dart';
import '../../../domain/models.dart';
import '../../../domain/repositories/repositories_provider.dart';
import '../colo_responsible_display.dart';
import '../vehicle_operational_query.dart';
import '../export/passenger_list_export_sheet.dart';
import 'vehicle_sheet.dart';
import 'remote_allocation_flows.dart';

class VehiclesTab extends ConsumerStatefulWidget {
  final String eventId;
  const VehiclesTab({super.key, required this.eventId});

  @override
  ConsumerState<VehiclesTab> createState() => _VehiclesTabState();
}

class _VehiclesTabState extends ConsumerState<VehiclesTab> {
  String? _dayId;

  void _showStopsDialog(
    BuildContext context,
    Vehicle vehicle,
    String? dayId, {
    required List<Allocation> allAllocations,
    required Map<String, Passenger> passengersById,
  }) {
    showDialog<void>(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          title: Text('${vehicle.name} — Pontos de Parada'),
          content: SizedBox(
            width: 500,
            child: vehicle.stops.isEmpty
                ? const Text('Nenhum ponto de parada cadastrado.')
                : ListView.separated(
                    shrinkWrap: true,
                    itemCount: vehicle.stops.length,
                    separatorBuilder: (_, __) => const Divider(),
                    itemBuilder: (itemCtx, idx) {
                      final s = vehicle.stops[idx];
                      final stopCs = Theme.of(itemCtx).colorScheme;
                      final paxs = allAllocations
                          .where(
                            (a) =>
                                a.vehicleId == vehicle.id &&
                                a.stopId == s.id &&
                                a.isActive &&
                                (dayId == null || a.dayId == dayId),
                          )
                          .map((a) => passengersById[a.passengerId]?.name ?? '')
                          .where((name) => name.isNotEmpty)
                          .toList();
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              CircleAvatar(
                                radius: 12,
                                child: Text(
                                  '${s.sequence}',
                                  style: const TextStyle(fontSize: 11),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  s.name,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                              Text(
                                '${paxs.length} passageiro(s)',
                                style: const TextStyle(fontSize: 12),
                              ),
                            ],
                          ),
                          if (s.reference != null)
                            Padding(
                              padding: const EdgeInsets.only(left: 32, top: 2),
                              child: Text(
                                s.reference!,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: stopCs.onSurfaceVariant,
                                ),
                              ),
                            ),
                          if (paxs.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(left: 32, top: 4),
                              child: Wrap(
                                spacing: 4,
                                runSpacing: 4,
                                children: paxs
                                    .map(
                                      (name) => Chip(
                                        label: Text(
                                          name,
                                          style: const TextStyle(fontSize: 11),
                                        ),
                                        visualDensity: VisualDensity.compact,
                                      ),
                                    )
                                    .toList(),
                              ),
                            ),
                        ],
                      );
                    },
                  ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Fechar'),
            ),
          ],
        );
      },
    );
  }

  void _manageVehicleStaff(
    BuildContext context,
    WidgetRef ref,
    String eventId,
    Vehicle vehicle,
  ) {
    final isSupabase = ref.read(backendModeProvider) == BackendMode.supabase;

    String? selectedCaptainId = isSupabase
        ? vehicle.captainPersonId
        : vehicle.captainPassengerId;
    String? selectedHelperId = isSupabase
        ? vehicle.helperPersonId
        : vehicle.helperPassengerId;
    var isSaving = false;
    String? submitError;

    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) {
        return Consumer(
          builder: (dialogCtx, dialogRef, _) {
            final access = dialogRef.watch(
              eventEffectiveAccessProvider(eventId),
            );
            final theme = Theme.of(dialogCtx);
            final cs = theme.colorScheme;

            if (access.isLoading) {
              return const AlertDialog(
                content: Padding(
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
                        child: Text('Verificando permissões do evento...'),
                      ),
                    ],
                  ),
                ),
              );
            }

            final allowed =
                access.isReady &&
                access.hasEventAccess &&
                access.canDesignateStaff &&
                access.canAccessVehicle(vehicle.id);

            if (!allowed) {
              return AlertDialog(
                title: Text('Equipe: ${vehicle.name}'),
                content: const Text(
                  'Você não possui autorização para designar a equipe deste veículo.',
                ),
                actions: [
                  OutlinedButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('Fechar'),
                  ),
                ],
              );
            }

            List<({String candidateId, String name})> candidates;
            if (isSupabase) {
              final allocationsAsync = dialogRef.watchOperational(
                eventAllocationsProvider(eventId),
              );
              final passengersAsync = dialogRef.watchOperational(
                eventPassengersProvider(eventId),
              );

              if (allocationsAsync.isLoading || passengersAsync.isLoading) {
                return AlertDialog(
                  title: Text('Equipe: ${vehicle.name}'),
                  content: const Padding(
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
                          child: Text(
                            'Carregando passageiros alocados no veículo...',
                          ),
                        ),
                      ],
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('Cancelar'),
                    ),
                  ],
                );
              }

              if (allocationsAsync.hasError || passengersAsync.hasError) {
                return AlertDialog(
                  title: Text('Equipe: ${vehicle.name}'),
                  content: const Text(
                    'Não foi possível carregar os passageiros deste veículo no servidor.',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: const Text('Fechar'),
                    ),
                    FilledButton(
                      onPressed: () {
                        dialogRef.invalidate(eventAllocationsProvider(eventId));
                        dialogRef.invalidate(eventPassengersProvider(eventId));
                      },
                      child: const Text('Tentar novamente'),
                    ),
                  ],
                );
              }

              final remoteAllocations =
                  allocationsAsync.valueOrNull ?? const <Allocation>[];
              final remotePassengers =
                  passengersAsync.valueOrNull ?? const <Passenger>[];
              final passengersById = {
                for (final p in remotePassengers) p.id: p,
              };
              final activePassengerIds = remoteAllocations
                  .where((a) => a.vehicleId == vehicle.id && a.isActive)
                  .map((a) => a.passengerId)
                  .toSet();

              final seenPersonIds = <String>{};
              candidates = <({String candidateId, String name})>[];
              for (final pid in activePassengerIds) {
                final p = passengersById[pid];
                final personId = p?.personId?.trim();
                if (p == null || personId == null || personId.isEmpty) continue;
                if (seenPersonIds.add(personId)) {
                  candidates.add((candidateId: personId, name: p.name));
                }
              }
              candidates.sort((a, b) => a.name.compareTo(b.name));
            } else {
              final store = dialogRef.read(localStoreProvider);
              final vehicleAllocations = store
                  .allocationsForEvent(eventId)
                  .where((a) => a.vehicleId == vehicle.id && a.isActive)
                  .toList();
              final passengerIds = vehicleAllocations
                  .map((a) => a.passengerId)
                  .toSet();
              final vehiclePassengers =
                  passengerIds
                      .map((pid) => store.passengerById(pid))
                      .whereType<Passenger>()
                      .toList()
                    ..sort((a, b) => a.name.compareTo(b.name));
              candidates = vehiclePassengers
                  .map((p) => (candidateId: p.id, name: p.name))
                  .toList();
            }

            final candidateIds = {for (final c in candidates) c.candidateId};
            final captainOptions = List<({String candidateId, String name})>.of(
              candidates,
            );
            if (selectedCaptainId != null &&
                !candidateIds.contains(selectedCaptainId)) {
              captainOptions.insert(0, (
                candidateId: selectedCaptainId!,
                name: '${vehicle.captainName ?? 'Capitão atual'} (atual)',
              ));
            }
            final helperOptions = List<({String candidateId, String name})>.of(
              candidates,
            );
            if (selectedHelperId != null &&
                !candidateIds.contains(selectedHelperId)) {
              helperOptions.insert(0, (
                candidateId: selectedHelperId!,
                name: '${vehicle.helperName ?? 'Ajudante atual'} (atual)',
              ));
            }

            return StatefulBuilder(
              builder: (dCtx, setDialogState) {
                final hasConflict =
                    selectedCaptainId != null &&
                    selectedHelperId != null &&
                    selectedCaptainId == selectedHelperId;
                final canEditCaptain = access.canDesignateCaptain;
                final canEditHelper = access.canDesignateHelper;

                return PopScope(
                  canPop: !isSaving,
                  child: AlertDialog(
                    title: Text('Equipe: ${vehicle.name}'),
                    content: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 450),
                      child: SingleChildScrollView(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const Text(
                              'Selecione o Capitão e o Ajudante a partir dos passageiros alocados neste veículo.',
                              style: TextStyle(fontSize: 13),
                            ),
                            if (candidates.isEmpty) ...[
                              const SizedBox(height: AppSpacing.md),
                              Container(
                                padding: const EdgeInsets.all(AppSpacing.sm),
                                decoration: BoxDecoration(
                                  color: cs.surfaceContainerHighest.withValues(
                                    alpha: 0.5,
                                  ),
                                  borderRadius: BorderRadius.circular(
                                    AppSpacing.radiusMd,
                                  ),
                                ),
                                child: Text(
                                  'Nenhum passageiro ativo alocado neste veículo para designação.',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                            const SizedBox(height: AppSpacing.md),
                            DropdownButtonFormField<String?>(
                              initialValue: selectedCaptainId,
                              isExpanded: true,
                              decoration: InputDecoration(
                                labelText: 'Capitão de ônibus',
                                prefixIcon: Icon(
                                  Icons.shield_rounded,
                                  color: StaffBadge.colorsFor(
                                    UserRole.captain,
                                    isDark: theme.brightness == Brightness.dark,
                                  ).foreground,
                                ),
                              ),
                              items: [
                                const DropdownMenuItem<String?>(
                                  value: null,
                                  child: Text('Nenhum capitão definido'),
                                ),
                                ...captainOptions.map(
                                  (c) => DropdownMenuItem<String?>(
                                    value: c.candidateId,
                                    child: Text(
                                      c.name,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ),
                              ],
                              onChanged: isSaving || !canEditCaptain
                                  ? null
                                  : (val) {
                                      setDialogState(() {
                                        selectedCaptainId = val;
                                        submitError = null;
                                      });
                                    },
                            ),
                            const SizedBox(height: AppSpacing.md),
                            DropdownButtonFormField<String?>(
                              initialValue: selectedHelperId,
                              isExpanded: true,
                              decoration: InputDecoration(
                                labelText: 'Ajudante do capitão',
                                prefixIcon: Icon(
                                  Icons.support_agent_rounded,
                                  color: StaffBadge.colorsFor(
                                    UserRole.captainHelper,
                                    isDark: theme.brightness == Brightness.dark,
                                  ).foreground,
                                ),
                              ),
                              items: [
                                const DropdownMenuItem<String?>(
                                  value: null,
                                  child: Text('Nenhum ajudante definido'),
                                ),
                                ...helperOptions.map(
                                  (c) => DropdownMenuItem<String?>(
                                    value: c.candidateId,
                                    child: Text(
                                      c.name,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                ),
                              ],
                              onChanged: isSaving || !canEditHelper
                                  ? null
                                  : (val) {
                                      setDialogState(() {
                                        selectedHelperId = val;
                                        submitError = null;
                                      });
                                    },
                            ),
                            if (hasConflict)
                              Padding(
                                padding: const EdgeInsets.only(
                                  top: AppSpacing.sm,
                                ),
                                child: Text(
                                  'O capitão e o ajudante não podem ser o mesmo passageiro.',
                                  style: TextStyle(
                                    color: theme.colorScheme.error,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                            if (submitError != null) ...[
                              const SizedBox(height: AppSpacing.md),
                              Container(
                                key: const ValueKey(
                                  'vehicle_staff_error_banner',
                                ),
                                padding: const EdgeInsets.all(AppSpacing.sm),
                                decoration: BoxDecoration(
                                  color: cs.errorContainer,
                                  borderRadius: BorderRadius.circular(
                                    AppSpacing.radiusMd,
                                  ),
                                ),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Icon(
                                      Icons.error_outline,
                                      size: 16,
                                      color: cs.onErrorContainer,
                                    ),
                                    const SizedBox(width: AppSpacing.xs),
                                    Expanded(
                                      child: Text(
                                        submitError!,
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(
                                              color: cs.onErrorContainer,
                                            ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                    actions: [
                      TextButton(
                        onPressed: isSaving ? null : () => Navigator.pop(ctx),
                        child: const Text('Cancelar'),
                      ),
                      FilledButton(
                        onPressed: hasConflict || isSaving
                            ? null
                            : () async {
                                if (isSaving || !OperationalUiBoundary.isCurrent(dCtx)) return;
                                setDialogState(() {
                                  isSaving = true;
                                  submitError = null;
                                });

                                StoreResult result;
                                try {
                                  final repo = dialogRef.read(
                                    vehiclesRepositoryProvider,
                                  );
                                  result = await repo.assignVehicleStaff(
                                    eventId: eventId,
                                    vehicleId: vehicle.id,
                                    captainPassengerId: isSupabase
                                        ? null
                                        : selectedCaptainId,
                                    captainPersonId: isSupabase
                                        ? selectedCaptainId
                                        : null,
                                    helperPassengerId: isSupabase
                                        ? null
                                        : selectedHelperId,
                                    helperPersonId: isSupabase
                                        ? selectedHelperId
                                        : null,
                                  );
                                } catch (_) {
                                  result = const StoreResult.error(
                                    'Falha inesperada ao atualizar a equipe do veículo.',
                                  );
                                }

                                if (!dCtx.mounted || !OperationalUiBoundary.isCurrent(dCtx)) return;
                                if (!result.ok) {
                                  if ((dCtx.mounted && OperationalUiBoundary.isCurrent(dCtx))) {
                                    setDialogState(() {
                                      isSaving = false;
                                      submitError = result.message;
                                    });
                                  }
                                  return;
                                }

                                dialogRef.invalidate(
                                  eventVehiclesProvider(eventId),
                                );
                                if ((ctx.mounted && OperationalUiBoundary.isCurrent(ctx))) Navigator.pop(ctx);
                                if ((context.mounted && OperationalUiBoundary.isCurrent(context))) {
                                  await showStoreMessage(context, result);
                                }
                              },
                        child: isSaving
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Text('Salvar equipe'),
                      ),
                    ],
                  ),
                );
              },
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final access = ref.watch(eventEffectiveAccessProvider(widget.eventId));
    if (access.isLoading) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: AppSpacing.md),
            Text('Verificando permissões do evento...'),
          ],
        ),
      );
    }
    if (access.hasError) {
      return EmptyState(
        icon: Icons.lock_outline,
        title: 'Autorização indisponível',
        subtitle:
            access.errorMessage ??
            'Não foi possível confirmar suas permissões para este evento.',
      );
    }
    if (!access.hasEventAccess || !access.canViewVehicles) {
      return const EmptyState(
        icon: Icons.lock_outline,
        title: 'Acesso não autorizado',
        subtitle:
            'Você não possui permissão para visualizar os veículos deste evento.',
      );
    }

    final eventAsync = ref.watchOperational(eventDetailProvider(widget.eventId));
    final daysAsync = ref.watchOperational(eventDaysProvider(widget.eventId));
    final vehiclesAsync = ref.watchOperational(eventVehiclesProvider(widget.eventId));
    final allocationsAsync = ref.watchOperational(
      eventAllocationsProvider(widget.eventId),
    );
    final passengersAsync = ref.watchOperational(eventPassengersProvider(widget.eventId));

    final firstError =
        eventAsync.asError?.error ??
        vehiclesAsync.asError?.error ??
        daysAsync.asError?.error ??
        allocationsAsync.asError?.error ??
        passengersAsync.asError?.error;
    if (firstError != null) {
      return EmptyState(
        icon: Icons.error_outline,
        title: 'Não foi possível carregar os veículos',
        subtitle: firstError.toString(),
        action: OutlinedButton.icon(
          onPressed: () {
            ref.invalidateOperationalEventDetail(widget.eventId);
            ref.invalidate(eventVehiclesProvider(widget.eventId));
            ref.invalidateOperationalEventDays(widget.eventId);
            ref.invalidate(eventAllocationsProvider(widget.eventId));
            ref.invalidate(eventPassengersProvider(widget.eventId));
          },
          icon: const Icon(Icons.refresh_rounded, size: 18),
          label: const Text('Tentar novamente'),
        ),
      );
    }

    final isLoading =
        eventAsync.isLoading || !eventAsync.hasValue ||
        !vehiclesAsync.hasValue ||
        !daysAsync.hasValue ||
        !allocationsAsync.hasValue ||
        !passengersAsync.hasValue;
    if (isLoading) {
      return const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(),
            SizedBox(height: AppSpacing.md),
            Text('Carregando veículos...'),
          ],
        ),
      );
    }

    final event = eventAsync.requireValue;
    if (event == null || event.id != widget.eventId) {
      return const EmptyState(icon: Icons.lock_outline, title: 'Dados do evento indisponíveis');
    }
    final days = daysAsync.requireValue;
    final allVehicles = vehiclesAsync.requireValue;
    final allAllocations = allocationsAsync.requireValue;
    final operationalQuery = VehicleOperationalQuery(allAllocations);
    final allPassengers = passengersAsync.requireValue;

    final selectedDayId = (_dayId != null && days.any((d) => d.id == _dayId))
        ? _dayId
        : (days.isEmpty ? null : days.first.id);

    final vehiclesById = <String, Vehicle>{
      for (final v in allVehicles) v.id: v,
    };
    final passengersById = <String, Passenger>{
      for (final p in allPassengers) p.id: p,
    };

    var vehicles = allVehicles;
    if (access.isRemote || access.hasVehicleScopeRestriction) {
      vehicles = vehicles.where((v) => access.canViewVehicleList(v.id)).toList();
    }
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final cs = theme.colorScheme;

    if (vehicles.isEmpty) {
      final isVehicleScoped = !access.isRemote && access.hasVehicleScopeRestriction;
      return EmptyState(
        icon: Icons.directions_bus_outlined,
        title: isVehicleScoped
            ? 'Nenhum veículo atribuído'
            : 'Nenhum veículo cadastrado',
        subtitle: isVehicleScoped
            ? 'Você ainda não possui veículo autorizado para este evento. Contate o coordenador.'
            : 'Adicione ônibus ou carros conforme a demanda das passagens.',
        action: access.canCreateVehicles
            ? FilledButton.icon(
                onPressed: () => showVehicleSheet(context, ref, widget.eventId),
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Adicionar veículo'),
              )
            : null,
      );
    }

    return Column(
      children: [
        // Seletor de dia
        if (days.isNotEmpty)
          Container(
            color: isDark ? AppColors.surfaceDark : AppColors.surfaceLight,
            child: Column(
              children: [
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md,
                    vertical: AppSpacing.sm,
                  ),
                  child: Row(
                    children: days.map((d) {
                      final selected = selectedDayId == d.id;
                      return Padding(
                        padding: const EdgeInsets.only(right: AppSpacing.sm),
                        child: ChoiceChip(
                          label: Text(d.label),
                          selected: selected,
                          onSelected: (_) => setState(() => _dayId = d.id),
                        ),
                      );
                    }).toList(),
                  ),
                ),
                Divider(
                  height: 1,
                  color: isDark ? AppColors.borderDark : AppColors.borderLight,
                ),
              ],
            ),
          ),

        // Lista de veículos
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.all(AppSpacing.lg),
            itemCount: vehicles.length,
            separatorBuilder: (_, __) => const SizedBox(height: AppSpacing.md),
            itemBuilder: (context, i) {
              final v = vehicles[i];
              final dayId = selectedDayId;
              final rows = dayId == null
                  ? <Allocation>[]
                  : operationalQuery.rows(v.id, dayId);
              final occupancy = operationalQuery.contextualOccupancy(v.id, dayId ?? '',
                  (id) => passengersById[id], event: event);
              final occupiedSeats = occupancy.occupiedSeats;
              final peopleTransported = occupancy.peopleTransported;
              final coloCount = occupancy.coloCount;
              final availableSeats = v.localCapacity <= occupiedSeats
                  ? 0
                  : v.localCapacity - occupiedSeats;
              final ratio = v.localCapacity == 0
                  ? 0.0
                  : occupiedSeats / v.localCapacity;
              final isFull = ratio >= 1.0;

              return Container(
                decoration: BoxDecoration(
                  color: isDark
                      ? AppColors.surfaceDark
                      : AppColors.surfaceLight,
                  borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
                  border: Border.all(
                    color: isFull
                        ? AppColors.danger.withValues(alpha: 0.3)
                        : (isDark
                              ? AppColors.borderDark
                              : AppColors.borderLight),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Cabeçalho do veículo
                    Padding(
                      padding: const EdgeInsets.fromLTRB(
                        AppSpacing.md,
                        AppSpacing.md,
                        AppSpacing.sm,
                        AppSpacing.sm,
                      ),
                      child: Row(
                        children: [
                          Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color:
                                  (isFull ? AppColors.danger : AppColors.brand)
                                      .withValues(alpha: 0.08),
                              borderRadius: BorderRadius.circular(
                                AppSpacing.radiusSm,
                              ),
                            ),
                            child: Icon(
                              v.type == VehicleType.bus
                                  ? Icons.directions_bus_rounded
                                  : Icons.directions_car_rounded,
                              size: 18,
                              color: isFull
                                  ? AppColors.danger
                                  : AppColors.brand,
                            ),
                          ),
                          const SizedBox(width: AppSpacing.sm),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(v.name, style: theme.textTheme.titleSmall),
                                Text(
                                  '${v.type.label} · Fís. ${v.physicalCapacity} · Local ${v.localCapacity}',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (isFull)
                            const Padding(
                              padding: EdgeInsets.only(right: AppSpacing.xs),
                              child: StatusChip(
                                label: 'LOTADO',
                                background: AppColors.dangerBg,
                                foreground: AppColors.danger,
                              ),
                            ),
                          if (v.stops.isNotEmpty)
                            IconButton(
                              icon: const Icon(
                                Icons.pin_drop_outlined,
                                size: 18,
                              ),
                              tooltip: 'Ver passageiros por parada',
                              color: AppColors.brand,
                              onPressed: () => _showStopsDialog(
                                context,
                                v,
                                dayId,
                                allAllocations: allAllocations,
                                passengersById: passengersById,
                              ),
                            ),
                          if (access.canExportVehicleList(v.id) && dayId != null)
                            IconButton(
                              icon: const Icon(
                                Icons.file_download_outlined,
                                size: 18,
                              ),
                              tooltip: 'Exportar lista',
                              color: AppColors.brand,
                              onPressed: () {
                                final day = days.firstWhere(
                                  (d) => d.id == dayId,
                                );
                                showPassengerListExportSheet(
                                  context: context,
                                  ref: ref,
                                  eventId: widget.eventId,
                                  vehicleId: v.id,
                                  dayId: dayId,
                                  dayLabel: day.label,
                                  vehicleName: v.name,
                                );
                              },
                            ),
                          if (access.canDesignateStaff)
                            IconButton(
                              icon: const Icon(Icons.people_outline, size: 18),
                              tooltip: 'Gerenciar equipe do veículo',
                              color: AppColors.primary,
                              onPressed: () => _manageVehicleStaff(
                                context,
                                ref,
                                widget.eventId,
                                v,
                              ),
                            ),
                          if (access.canManageVehicles)
                            IconButton(
                              icon: const Icon(Icons.edit_outlined, size: 18),
                              tooltip: 'Editar veículo',
                              color: cs.onSurfaceVariant,
                              onPressed: () => showVehicleSheet(
                                context,
                                ref,
                                widget.eventId,
                                existing: v,
                              ),
                            ),
                        ],
                      ),
                    ),

                    // Lotação por vagas (occupiesSeat); pessoas/COLO explícitos.
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.md,
                      ),
                      child: CapacityBar(
                        ratio: ratio,
                        label:
                            'Pessoas $peopleTransported · Colo $coloCount · '
                            'livres $availableSeats',
                        trailing: '$occupiedSeats/${v.localCapacity} vagas',
                      ),
                    ),
                    if (v.stops.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(
                          AppSpacing.md,
                          0,
                          AppSpacing.md,
                          AppSpacing.xs,
                        ),
                        child: Text(
                          'Itinerário: ${v.stops.map((s) => s.name).join(' → ')}',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: cs.onSurfaceVariant,
                            fontSize: 11,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),

                    // Lista de passageiros
                    if (rows.isNotEmpty) ...[
                      Divider(
                        height: 1,
                        color: isDark
                            ? AppColors.borderDark
                            : AppColors.borderLight,
                      ),
                      ...rows.map(
                        (a) => _AllocationTile(
                          allocation: a,
                          eventId: widget.eventId,
                          vehiclesById: vehiclesById,
                          passengersById: passengersById,
                        ),
                      ),
                    ] else if (dayId != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(
                          AppSpacing.md,
                          AppSpacing.sm,
                          AppSpacing.md,
                          AppSpacing.sm,
                        ),
                        child: Text(
                          'Nenhum passageiro neste dia.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ),

                    // Ação de alocar
                    if (access.canAllocatePassengers && dayId != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(
                          AppSpacing.xs,
                          AppSpacing.xs,
                          AppSpacing.xs,
                          AppSpacing.sm,
                        ),
                        child: TextButton.icon(
                          onPressed: () =>
                              _allocateSheet(context, ref, v, dayId),
                          icon: const Icon(
                            Icons.person_add_alt_rounded,
                            size: 16,
                          ),
                          label: const Text('Alocar passageiro'),
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Future<void> _allocateSheet(
    BuildContext context,
    WidgetRef ref,
    Vehicle vehicle,
    String dayId,
  ) async {
    if (ref.read(backendModeProvider) == BackendMode.supabase) {
      await remoteAllocate(context, ref, widget.eventId, vehicle, dayId);
      return;
    }
    final store = ref.read(localStoreProvider);
    final options = store.unallocatedOnDay(widget.eventId, dayId);
    if (options.isEmpty) {
      if ((context.mounted && OperationalUiBoundary.isCurrent(context))) {
        await showStoreMessage(
          context,
          const StoreResult.error('Não há passageiros livres neste dia.'),
        );
      }
      return;
    }
    if ((!context.mounted || !OperationalUiBoundary.isCurrent(context))) return;
    final chosen = await showModalBottomSheet<Passenger>(
      context: context,
      builder: (ctx) => ListView(
        children: [
          const ListTile(
            leading: Icon(Icons.person_add_alt_rounded),
            title: Text('Alocar passageiro'),
          ),
          ...options.map(
            (p) => ListTile(
              leading: CircleAvatar(
                radius: 14,
                backgroundColor: AppColors.brand.withValues(alpha: 0.1),
                child: Text(
                  p.name.isNotEmpty ? p.name[0].toUpperCase() : '?',
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppColors.brand,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              title: Text(p.name),
              subtitle: Text(p.category.label),
              onTap: () => Navigator.pop(ctx, p),
            ),
          ),
          const SizedBox(height: 8),
        ],
      ),
    );
    if (chosen == null || (!context.mounted || !OperationalUiBoundary.isCurrent(context))) return;

    VehicleStop? chosenStop;
    if (vehicle.stops.isNotEmpty) {
      chosenStop = await showModalBottomSheet<VehicleStop>(
        context: context,
        builder: (ctx) => ListView(
          children: [
            const ListTile(
              leading: Icon(Icons.pin_drop_outlined),
              title: Text('Selecione o ponto de embarque'),
              subtitle: Text('Onde o passageiro irá embarcar neste ônibus'),
            ),
            ...vehicle.stops.map(
              (s) => ListTile(
                leading: CircleAvatar(
                  radius: 14,
                  backgroundColor: AppColors.brand.withValues(alpha: 0.1),
                  child: Text(
                    '${s.sequence}',
                    style: const TextStyle(
                      fontSize: 11,
                      color: AppColors.brand,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                title: Text(s.name),
                subtitle: s.reference != null ? Text(s.reference!) : null,
                onTap: () => Navigator.pop(ctx, s),
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      );
      if (chosenStop == null || (!context.mounted || !OperationalUiBoundary.isCurrent(context))) return;
    }

    final repo = ref.read(allocationsRepositoryProvider);
    final result = await repo.allocate(
      passengerId: chosen.id,
      vehicleId: vehicle.id,
      dayId: dayId,
      stopId: chosenStop?.id,
    );
    if ((context.mounted && OperationalUiBoundary.isCurrent(context))) await showStoreMessage(context, result);
  }
}

class _AllocationTile extends ConsumerWidget {
  final Allocation allocation;
  final String eventId;
  final Map<String, Vehicle> vehiclesById;
  final Map<String, Passenger> passengersById;
  const _AllocationTile({
    required this.allocation,
    required this.eventId,
    required this.vehiclesById,
    required this.passengersById,
  });

  static VehicleStop? _findStop(Vehicle? vehicle, String? stopId) {
    if (vehicle == null || stopId == null) return null;
    for (final s in vehicle.stops) {
      if (s.id == stopId) return s;
    }
    return null;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final access = ref.watch(eventEffectiveAccessProvider(eventId));
    final p = passengersById[allocation.passengerId];
    final vehicle = vehiclesById[allocation.vehicleId];
    final isCaptain = p != null && (vehicle?.isCaptainPassenger(p) ?? false);
    final isHelper = p != null && (vehicle?.isHelperPassenger(p) ?? false);
    final stop = _findStop(vehicle, allocation.stopId);
    final dest = allocation.relocatedToVehicleId == null
        ? null
        : vehiclesById[allocation.relocatedToVehicleId!];
    final sub = allocation.substitutePassengerId == null
        ? null
        : passengersById[allocation.substitutePassengerId!];
    final replaced = allocation.replacedPassengerId == null
        ? null
        : passengersById[allocation.replacedPassengerId!];
    final name = p?.name ?? '—';
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    final isDesisted = allocation.status == AllocationStatus.desisted;
    final isRelocated = allocation.status == AllocationStatus.relocated;
    final coloResponsible = p?.category == PassengerCategory.colo
        ? ColoResponsibleDisplay.resolve(
            colo: p!,
            passengerById: (id) => passengersById[id],
            prefix: 'Resp',
          )
        : null;

    Widget nameWidget;
    Color? dotColor;
    String? statusLabel;

    if (isDesisted && sub != null) {
      dotColor = AppColors.warning;
      statusLabel = 'Substituído por ${sub.name}';
      nameWidget = Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: name,
              style: TextStyle(
                decoration: TextDecoration.lineThrough,
                color: cs.onSurfaceVariant,
              ),
            ),
            TextSpan(
              text: '  →  ${sub.name}',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ],
        ),
        style: theme.textTheme.bodyMedium,
      );
    } else if (isDesisted) {
      dotColor = AppColors.danger;
      statusLabel = 'Desistente';
      nameWidget = Text(
        name,
        style: theme.textTheme.bodyMedium?.copyWith(
          decoration: TextDecoration.lineThrough,
          color: cs.onSurfaceVariant,
        ),
      );
    } else if (isRelocated) {
      dotColor = AppColors.warning;
      statusLabel = 'Realocado → ${dest?.name ?? 'outro veículo'}';
      nameWidget = Text(
        name,
        style: theme.textTheme.bodyMedium?.copyWith(
          decoration: TextDecoration.lineThrough,
          color: cs.onSurfaceVariant,
        ),
      );
    } else if (replaced != null) {
      dotColor = AppColors.info;
      statusLabel = 'Substituto de ${replaced.name}';
      nameWidget = Text(name, style: theme.textTheme.bodyMedium);
    } else {
      nameWidget = Text(name, style: theme.textTheme.bodyMedium);
    }

    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(
            color: isDark ? AppColors.borderDark : AppColors.borderLight,
          ),
        ),
      ),
      child: Row(
        children: [
          // Número de posição
          SizedBox(
            width: 28,
            child: Text(
              '#${allocation.position}',
              style: theme.textTheme.labelSmall?.copyWith(
                color: cs.onSurfaceVariant,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          // Indicador de status
          if (dotColor != null) ...[
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                color: dotColor,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
          ] else
            const SizedBox(width: AppSpacing.md),
          // Nome e categoria
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(child: nameWidget),
                    if (isCaptain) ...[
                      const SizedBox(width: AppSpacing.xs),
                      const StaffBadge(role: UserRole.captain, compact: true),
                    ],
                    if (isHelper) ...[
                      const SizedBox(width: AppSpacing.xs),
                      const StaffBadge(
                        role: UserRole.captainHelper,
                        compact: true,
                      ),
                    ],
                  ],
                ),
                if (statusLabel != null || p?.category != null || stop != null)
                  Text(
                    [
                      if (p?.category != null)
                        p!.category == PassengerCategory.colo
                            ? 'Colo'
                            : p.category.label,
                      if (coloResponsible != null) coloResponsible.label,
                      if (stop != null) 'Parada: ${stop.name}',
                      if (statusLabel != null) statusLabel,
                    ].join(' · '),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
          ),
          // Ações
          if (allocation.isActive &&
              (access.canMarkPassengerDesisted(allocation.vehicleId) ||
                  access.canAllocatePassengers))
            PopupMenuButton<String>(
              onSelected: (value) async {
                if (ref.read(backendModeProvider) == BackendMode.supabase) {
                  if (value == 'desist') {
                    await remoteDesist(context, ref, eventId, allocation);
                  } else if (value == 'move') {
                    await remoteRelocate(context, ref, eventId, allocation);
                  } else if (value == 'edit_stop') {
                    await remoteEditStop(context, ref, eventId, allocation);
                  }
                  return;
                }
                if (value == 'desist' &&
                    access.canMarkPassengerDesisted(allocation.vehicleId)) {
                  await _desistFlow(
                    context,
                    ref,
                    allocation,
                    vehicle,
                    canSubstitute: access.canAllocatePassengers,
                  );
                } else if (value == 'move' && access.canAllocatePassengers) {
                  await _relocateFlow(context, ref, allocation);
                } else if (value == 'edit_stop' &&
                    access.canAllocatePassengers &&
                    vehicle != null) {
                  await _editStopFlow(context, ref, allocation, vehicle);
                }
              },
              tooltip: 'Ações',
              itemBuilder: (_) => [
                if (access.canMarkPassengerDesisted(allocation.vehicleId))
                  const PopupMenuItem(
                    value: 'desist',
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.exit_to_app_outlined, size: 16),
                        SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            'Registrar desistência',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                if (access.canAllocatePassengers)
                  const PopupMenuItem(
                    value: 'move',
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.swap_horiz_rounded, size: 16),
                        SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            'Realocar para outro veículo',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
                if (access.canAllocatePassengers)
                  const PopupMenuItem(
                    value: 'edit_stop',
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(Icons.edit_location_alt_outlined, size: 16),
                        SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            'Editar ponto de parada',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
              child: const Icon(Icons.more_vert, size: 18),
            ),
        ],
      ),
    );
  }
}

Future<void> _relocateFlow(
  BuildContext context,
  WidgetRef ref,
  Allocation allocation,
) async {
  final store = ref.read(localStoreProvider);
  final passenger = store.passengerById(allocation.passengerId);
  final vehicles = store
      .vehiclesForEvent(passenger!.eventId)
      .where((v) => v.id != allocation.vehicleId);
  final dest = await showModalBottomSheet<Vehicle>(
    context: context,
    builder: (ctx) => ListView(
      children: [
        const ListTile(
          leading: Icon(Icons.swap_horiz_rounded),
          title: Text('Mover para'),
        ),
        ...vehicles.map(
          (v) => ListTile(
            leading: const Icon(Icons.directions_bus_outlined, size: 18),
            title: Text(v.name),
            onTap: () => Navigator.pop(ctx, v),
          ),
        ),
        const SizedBox(height: 8),
      ],
    ),
  );
  if (dest == null || (!context.mounted || !OperationalUiBoundary.isCurrent(context))) return;

  VehicleStop? chosenStop;
  if (dest.stops.isNotEmpty) {
    chosenStop = await showModalBottomSheet<VehicleStop>(
      context: context,
      builder: (ctx) => ListView(
        children: [
          const ListTile(
            leading: Icon(Icons.pin_drop_outlined),
            title: Text('Selecione o ponto de embarque no novo veículo'),
          ),
          ...dest.stops.map(
            (s) => ListTile(
              leading: CircleAvatar(
                radius: 14,
                backgroundColor: AppColors.brand.withValues(alpha: 0.1),
                child: Text(
                  '${s.sequence}',
                  style: const TextStyle(
                    fontSize: 11,
                    color: AppColors.brand,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              title: Text(s.name),
              subtitle: s.reference != null ? Text(s.reference!) : null,
              onTap: () => Navigator.pop(ctx, s),
            ),
          ),
          const SizedBox(height: 8),
        ],
      ),
    );
    if (chosenStop == null || (!context.mounted || !OperationalUiBoundary.isCurrent(context))) return;
  }

  final repo = ref.read(allocationsRepositoryProvider);
  var result = await repo.relocate(
    allocationId: allocation.id,
    targetVehicleId: dest.id,
    targetStopId: chosenStop?.id,
  );
  if (result.needsConfirm) {
    if ((!context.mounted || !OperationalUiBoundary.isCurrent(context))) return;
    final ok = await confirmDialog(context, result.message);
    if (ok) {
      result = await repo.relocate(
        allocationId: allocation.id,
        targetVehicleId: dest.id,
        targetStopId: chosenStop?.id,
        confirmed: true,
      );
    } else {
      return;
    }
  }
  if ((context.mounted && OperationalUiBoundary.isCurrent(context))) await showStoreMessage(context, result);
}

Future<void> _desistFlow(
  BuildContext context,
  WidgetRef ref,
  Allocation allocation,
  Vehicle? vehicle, {
  required bool canSubstitute,
}) async {
  final choice = await showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('Registrar desistência'),
      content: Text(
        canSubstitute
            ? 'Esta posição terá um substituto ou ficará vaga?'
            : 'Deseja registrar a desistência operacional deste passageiro neste veículo?',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Cancelar'),
        ),
        OutlinedButton(
          onPressed: () => Navigator.pop(ctx, 'none'),
          child: Text(canSubstitute ? 'Vaga seca' : 'Confirmar desistência'),
        ),
        if (canSubstitute)
          FilledButton(
            onPressed: () => Navigator.pop(ctx, 'sub'),
            child: const Text('Com substituto'),
          ),
      ],
    ),
  );
  if (choice == null || (!context.mounted || !OperationalUiBoundary.isCurrent(context))) return;
  final repo = ref.read(allocationsRepositoryProvider);
  final store = ref.read(localStoreProvider);
  if (choice == 'none' || !canSubstitute) {
    var result = await repo.markDesisted(allocationId: allocation.id);
    if (!result.ok &&
        !result.needsConfirm &&
        result.message.contains('desistência coletiva')) {
      final group = store.travelGroupForAllocation(allocation.id);
      if (group != null && group.allocationIds.length > 1) {
        if ((!context.mounted || !OperationalUiBoundary.isCurrent(context))) return;
        final okGroup = await confirmDialog(
          context,
          'Desistência coletiva do grupo (${group.passengerNames.join(', ')})?\n'
          'O histórico individual de cada passageiro será preservado.',
        );
        if (okGroup) {
          result = await repo.markDesistedGroup(
            allocationIds: group.allocationIds,
            confirmed: true,
          );
        } else {
          return;
        }
      }
    }
    if ((context.mounted && OperationalUiBoundary.isCurrent(context))) await showStoreMessage(context, result);
    return;
  }
  final name = TextEditingController();
  String? chosenStopId = allocation.stopId;

  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: const Text('Dados do substituto'),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: name,
                decoration: const InputDecoration(
                  labelText: 'Nome completo',
                  prefixIcon: Icon(Icons.person_outline_rounded, size: 20),
                ),
                textInputAction: TextInputAction.done,
              ),
              if (vehicle != null && vehicle.stops.isNotEmpty) ...[
                const SizedBox(height: AppSpacing.md),
                DropdownButtonFormField<String?>(
                  initialValue: chosenStopId,
                  decoration: const InputDecoration(
                    labelText: 'Ponto de embarque',
                    prefixIcon: Icon(Icons.pin_drop_outlined, size: 20),
                  ),
                  items: [
                    const DropdownMenuItem(
                      value: null,
                      child: Text('Nenhum ponto específico'),
                    ),
                    for (final s in vehicle.stops)
                      DropdownMenuItem(
                        value: s.id,
                        child: Text(
                          '${s.name}${s.reference != null && s.reference!.isNotEmpty ? ' (${s.reference})' : ''}',
                        ),
                      ),
                  ],
                  onChanged: (val) => setState(() => chosenStopId = val),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Confirmar'),
          ),
        ],
      ),
    ),
  );
  if (ok != true || name.text.trim().isEmpty || (!context.mounted || !OperationalUiBoundary.isCurrent(context))) return;
  var result = await repo.markDesisted(
    allocationId: allocation.id,
    substitute: PassengerDraft(name: name.text, dayIds: [allocation.dayId]),
    substituteStopId: chosenStopId,
  );
  if (result.needsConfirm) {
    if ((!context.mounted || !OperationalUiBoundary.isCurrent(context))) return;
    final yes = await confirmDialog(context, result.message);
    if (yes) {
      result = await repo.markDesisted(
        allocationId: allocation.id,
        substitute: PassengerDraft(name: name.text, dayIds: [allocation.dayId]),
        substituteStopId: chosenStopId,
        confirmRelocate: true,
      );
    } else {
      return;
    }
  }
  if ((context.mounted && OperationalUiBoundary.isCurrent(context))) await showStoreMessage(context, result);
}

Future<void> _editStopFlow(
  BuildContext context,
  WidgetRef ref,
  Allocation allocation,
  Vehicle vehicle,
) async {
  if (vehicle.stops.isEmpty) {
    if ((context.mounted && OperationalUiBoundary.isCurrent(context))) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Este veículo não possui pontos de parada cadastrados. Cadastre paradas no botão de itinerário do ônibus.',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
    return;
  }

  VehicleStop? selectedStop = allocation.stopId != null
      ? vehicle.stops.cast<VehicleStop?>().firstWhere(
          (s) => s?.id == allocation.stopId,
          orElse: () => null,
        )
      : null;

  final confirmed = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (context, setState) {
        return AlertDialog(
          title: const Text('Editar ponto de parada'),
          content: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Selecione o ponto de embarque do passageiro em "${vehicle.name}":',
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
                const SizedBox(height: AppSpacing.md),
                RadioGroup<String?>(
                  groupValue: selectedStop?.id,
                  onChanged: (val) {
                    setState(() {
                      selectedStop = val == null
                          ? null
                          : vehicle.stops.firstWhere((s) => s.id == val);
                    });
                  },
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      RadioListTile<String?>(
                        title: const Text('Nenhum ponto específico'),
                        value: null,
                      ),
                      for (final st in vehicle.stops)
                        RadioListTile<String?>(
                          title: Text(st.name),
                          subtitle:
                              (st.reference != null && st.reference!.isNotEmpty)
                              ? Text(st.reference!)
                              : null,
                          value: st.id,
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Salvar'),
            ),
          ],
        );
      },
    ),
  );

  if (confirmed != true || (!context.mounted || !OperationalUiBoundary.isCurrent(context))) return;
  final repo = ref.read(allocationsRepositoryProvider);
  final result = await repo.updateAllocationStop(
    allocationId: allocation.id,
    stopId: selectedStop?.id,
  );
  if ((context.mounted && OperationalUiBoundary.isCurrent(context))) await showStoreMessage(context, result);
}

// ─────────────────────────────────────────────────────────────────────────────
// Passageiros
// ─────────────────────────────────────────────────────────────────────────────
