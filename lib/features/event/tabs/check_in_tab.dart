import '../../../app/operational_ui_boundary.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/formatters.dart';
import '../../../core/config/backend_mode.dart';
import '../../../data/authorization_providers.dart';
import '../../../domain/authorization/sct_permission.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/ui_bits.dart';
import '../../../data/local_app_store.dart';
import '../../../data/providers.dart';
import '../../../domain/models.dart';
import '../../../domain/repositories/repositories_provider.dart';
import '../check_in_list_query.dart';
import '../check_in_metrics.dart';
import '../check_in_vehicle_team.dart';
import '../colo_responsible_display.dart';
import '../operational_typography.dart';

/// Check-in em três níveis (Etapa 2.12): dia → veículo → workspace.
class CheckInTab extends ConsumerStatefulWidget {
  final String eventId;

  /// Opcionais para deep-link / testes; validados por permissão no build.
  final String? initialDayId;
  final String? initialVehicleId;

  const CheckInTab({
    super.key,
    required this.eventId,
    this.initialDayId,
    this.initialVehicleId,
  });

  @override
  ConsumerState<CheckInTab> createState() => _CheckInTabState();
}

class _CheckInTabState extends ConsumerState<CheckInTab> {
  String? _dayId;
  String? _vehicleId;
  final _search = TextEditingController();
  bool _sortAlpha = true;
  bool _filterMinor = false;
  bool _filterStudent = false;
  bool _filterColo = false;
  String? _filterStopId;
  CheckInListFilter _listFilter = CheckInListFilter.all;
  bool _seededInitialNav = false;

  /// UX-C1: filtros recolhidos por padrão (busca permanece visível).
  bool _filtersExpanded = false;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _clearFilters() {
    setState(() {
      _search.clear();
      _sortAlpha = true;
      _filterMinor = false;
      _filterStudent = false;
      _filterColo = false;
      _filterStopId = null;
      _listFilter = CheckInListFilter.all;
    });
  }

  void _resetWorkspaceChrome() {
    _search.clear();
    _sortAlpha = true;
    _filterMinor = false;
    _filterStudent = false;
    _filterColo = false;
    _filterStopId = null;
    _listFilter = CheckInListFilter.all;
    _filtersExpanded = false;
  }

  void _selectDay(String dayId) {
    setState(() {
      _dayId = dayId;
      _vehicleId = null;
      _resetWorkspaceChrome();
    });
  }

  void _selectVehicle(String vehicleId) {
    setState(() {
      _vehicleId = vehicleId;
      _resetWorkspaceChrome();
    });
  }

  void _backToVehicles() {
    setState(() {
      _vehicleId = null;
      _resetWorkspaceChrome();
    });
  }

  void _backToDays() {
    setState(() {
      _dayId = null;
      _vehicleId = null;
      _resetWorkspaceChrome();
    });
  }

  List<Vehicle> _visibleVehicles(LocalAppStore store, AppUser user) {
    var vehicles = store.vehiclesForEvent(widget.eventId);
    if (user.role == UserRole.captain || user.role == UserRole.captainHelper) {
      vehicles = vehicles.where((v) => v.id == user.assignedVehicleId).toList();
    }
    return vehicles;
  }

  bool _isVehicleAuthorized(AppUser user, String vehicleId) {
    if (user.role == UserRole.captain || user.role == UserRole.captainHelper) {
      return user.assignedVehicleId != null &&
          user.assignedVehicleId == vehicleId;
    }
    return true;
  }

  String _legLabel(String direction) =>
      direction == 'OUTBOUND' ? 'Ida' : 'Volta';

  String _attendedVerb(String direction) =>
      direction == 'OUTBOUND' ? 'Compareceu' : 'Retornou';

  String _absentVerb(String direction) =>
      direction == 'OUTBOUND' ? 'Não embarcou' : 'Não retornou';

  Future<void> _applyOutcome(
    BuildContext context, {
    required String allocationId,
    required String direction,
    required CheckInOutcome outcome,
    required String? passengerName,
  }) async {
    if (!OperationalUiBoundary.isCurrent(context)) return;
    if (!_canRemoteOperation(allocationId,SctPermission.performCheckIn)) return;
    final repo = ref.read(checkInRepositoryProvider);
    var r = await repo.setCheckInOutcome(allocationId, direction, outcome);
    if ((!context.mounted || !OperationalUiBoundary.isCurrent(context))) return;
    if (outcome == CheckInOutcome.attended &&
        (r.needsConfirm ||
            r.errorCode == 'EARLY_CHECKIN_BLOCKED' ||
            r.message.contains('CHECKIN_EARLY_REQUIRES_CONFIRMATION') ||
            r.message.contains('ainda não começou'))) {
      final confirmed = await confirmDialog(
        context,
        'O evento ainda não começou hoje. Deseja registrar o comparecimento antecipado?',
        title: 'Check-in Antecipado',
      );
      if (confirmed && (context.mounted && OperationalUiBoundary.isCurrent(context)) && _canRemoteOperation(allocationId,SctPermission.performCheckIn)) {
        r = await repo.setCheckInOutcome(
          allocationId,
          direction,
          outcome,
          confirmEarly: true,
        );
      } else {
        return;
      }
    }
    if ((!context.mounted || !OperationalUiBoundary.isCurrent(context))) return;
    if (ref.read(backendModeProvider)==BackendMode.supabase) ref.invalidate(eventCheckInsProvider(widget.eventId));
    if (r.ok) {
      final name = passengerName ?? 'passageiro';
      final msg = outcome == CheckInOutcome.attended
          ? '${_attendedVerb(direction)}: $name (${_legLabel(direction)}).'
          : '${_absentVerb(direction)}: $name (${_legLabel(direction)}).';
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(msg),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
        ),
      );
    } else {
      await showStoreMessage(context, r);
    }
  }

  Future<void> _clearSegment(
    BuildContext context, {
    required String allocationId,
    required String direction,
    required String? passengerName,
  }) async {
    if (!OperationalUiBoundary.isCurrent(context)) return;
    final ok = await confirmDialog(
      context,
      'Deseja voltar ${_legLabel(direction).toLowerCase()} de ${passengerName ?? 'passageiro'} para Pendente?',
      title: 'Voltar a Pendente',
    );
    if (!ok || (!context.mounted || !OperationalUiBoundary.isCurrent(context)) || !_canRemoteOperation(allocationId,SctPermission.performCheckOut)) return;
    final r = await ref
        .read(checkInRepositoryProvider)
        .revertCheckIn(allocationId, direction);
    if ((!context.mounted || !OperationalUiBoundary.isCurrent(context))) return;
    if (ref.read(backendModeProvider)==BackendMode.supabase) ref.invalidate(eventCheckInsProvider(widget.eventId));
    if (r.ok) {
      ScaffoldMessenger.of(context).hideCurrentSnackBar();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${_legLabel(direction)} de ${passengerName ?? 'passageiro'} voltou a Pendente.',
          ),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
        ),
      );
    } else {
      await showStoreMessage(context, r);
    }
  }

  bool _canRemoteOperation(String allocationId, SctPermission permission) {
    if (ref.read(backendModeProvider) != BackendMode.supabase) return true;
    final access=ref.read(eventEffectiveAccessProvider(widget.eventId));
    final data=ref.readOperational(eventAllocationsProvider(widget.eventId));
    if (!access.isReady || data.isLoading || data.hasError) return false;
    final allocation=data.valueOrNull?.where((a)=>a.id==allocationId && a.isActive).firstOrNull;
    final event=ref.readOperational(eventDetailProvider(widget.eventId)).valueOrNull;
    if (allocation==null || event==null) return false;
    return _enabledOperation(access,event,allocation.vehicleId,permission);
  }

  bool _enabledOperation(EventEffectiveAccess access, TransportEvent event,
      String vehicleId, SctPermission permission) {
    return access.isReady && access.resolver.canOperateEnabledCheck(
      access.context, permission, eventId: access.eventId, vehicleId: vehicleId,
      captainEnabled: event.captainCheckinEnabled,
      helperEnabled: event.helperCheckinEnabled,
    );
  }

  Future<void> _openSegmentActions(
    BuildContext context, {
    required String allocationId,
    required String direction,
    required CheckInSegmentStatus status,
    required String? passengerName,
  }) async {
    if (!OperationalUiBoundary.isCurrent(context)) return;
    final leg = _legLabel(direction);
    final attended = _attendedVerb(direction);
    final absent = _absentVerb(direction);
    final name = passengerName ?? 'passageiro';

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheetCtx) {
        final bottomInset = MediaQuery.viewInsetsOf(sheetCtx).bottom;
        final maxHeight = MediaQuery.sizeOf(sheetCtx).height * 0.72;
        return SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(16, 0, 16, 16 + bottomInset),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: maxHeight),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      '$leg — $name',
                      style: Theme.of(sheetCtx).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      status == CheckInSegmentStatus.pending
                          ? 'Situação atual: Pendente'
                          : (status == CheckInSegmentStatus.attended
                                ? 'Situação atual: $attended'
                                : 'Situação atual: $absent'),
                      style: Theme.of(sheetCtx).textTheme.bodySmall,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      status == CheckInSegmentStatus.pending
                          ? 'Escolha uma ação para registrar este trecho.'
                          : 'Toque em uma opção para corrigir ou desfazer este registro.',
                      style: Theme.of(sheetCtx).textTheme.bodySmall?.copyWith(
                        color: Theme.of(sheetCtx).colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 12),
                    if (status != CheckInSegmentStatus.attended && _canRemoteOperation(allocationId,SctPermission.performCheckIn))
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.check_circle_outline),
                        title: Text(attended),
                        subtitle: status == CheckInSegmentStatus.absent
                            ? const Text('Corrigir registro atual')
                            : null,
                        onTap: () async {
                          Navigator.pop(sheetCtx);
                          if (status == CheckInSegmentStatus.absent) {
                            final ok = await confirmDialog(
                              context,
                              'Corrigir $leg de $name para "$attended"?',
                              title: 'Corrigir registro',
                            );
                            if (!ok || (!context.mounted || !OperationalUiBoundary.isCurrent(context))) return;
                          }
                          await _applyOutcome(
                            context,
                            allocationId: allocationId,
                            direction: direction,
                            outcome: CheckInOutcome.attended,
                            passengerName: passengerName,
                          );
                        },
                      ),
                    if (status != CheckInSegmentStatus.absent && _canRemoteOperation(allocationId,SctPermission.performCheckIn))
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.person_off_outlined),
                        title: Text(absent),
                        subtitle: status == CheckInSegmentStatus.attended
                            ? const Text('Corrigir registro atual')
                            : const Text('Requer confirmação'),
                        onTap: () async {
                          Navigator.pop(sheetCtx);
                          final ok = await confirmDialog(
                            context,
                            status == CheckInSegmentStatus.attended
                                ? 'Corrigir $leg de $name para "$absent"?'
                                : 'Confirmar que $name $absent na $leg?\n\nIsso não é desistência e não altera pagamentos.',
                            title: absent,
                          );
                          if (!ok || (!context.mounted || !OperationalUiBoundary.isCurrent(context))) return;
                          await _applyOutcome(
                            context,
                            allocationId: allocationId,
                            direction: direction,
                            outcome: CheckInOutcome.absent,
                            passengerName: passengerName,
                          );
                        },
                      ),
                    if (status != CheckInSegmentStatus.pending && _canRemoteOperation(allocationId,SctPermission.performCheckOut))
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.restart_alt_rounded),
                        title: const Text('Voltar a Pendente'),
                        subtitle: const Text('Desfazer registro deste trecho'),
                        onTap: () async {
                          Navigator.pop(sheetCtx);
                          await _clearSegment(
                            context,
                            allocationId: allocationId,
                            direction: direction,
                            passengerName: passengerName,
                          );
                        },
                      ),
                    TextButton(
                      onPressed: () => Navigator.pop(sheetCtx),
                      child: const Text('Cancelar'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  bool get _hasActiveFilters =>
      _search.text.isNotEmpty ||
      _filterMinor ||
      _filterStudent ||
      _filterColo ||
      _filterStopId != null ||
      _listFilter != CheckInListFilter.all ||
      !_sortAlpha;

  /// Filtros/busca que alteram o conteúdo da lista (não a ordenação A–Z).
  bool get _hasContentFilters =>
      _search.text.isNotEmpty ||
      _filterMinor ||
      _filterStudent ||
      _filterColo ||
      _filterStopId != null ||
      _listFilter != CheckInListFilter.all;

  @override
  Widget build(BuildContext context) {
    final remote=ref.watch(backendModeProvider)==BackendMode.supabase;
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final cs = theme.colorScheme;
    late final TransportEvent event;
    late final List<EventDay> days;
    late final List<Vehicle> vehicles;
    late final bool Function(String) vehicleAuthorized;
    late final Passenger? Function(String) passengerById;
    late final Vehicle? Function(String) vehicleById;
    late final List<Allocation> Function(String,String) allocationsForVehicleDay;
    late final List<Allocation> allAllocations;
    late final CheckInSegmentStatus Function(String,String) segmentStatus;
    late final bool scoped;
    if (remote) {
      final access=ref.watch(eventEffectiveAccessProvider(widget.eventId));
      final eventAsync=ref.watchOperational(eventDetailProvider(widget.eventId));
      final dayAsync=ref.watchOperational(eventDaysProvider(widget.eventId));
      final vehicleAsync=ref.watchOperational(eventVehiclesProvider(widget.eventId));
      final passengerAsync=ref.watchOperational(eventPassengersProvider(widget.eventId));
      final allocationAsync=ref.watchOperational(eventAllocationsProvider(widget.eventId));
      final checkAsync=ref.watchOperational(eventCheckInsProvider(widget.eventId));
      final sources=<AsyncValue<dynamic>>[eventAsync,dayAsync,vehicleAsync,passengerAsync,allocationAsync,checkAsync];
      if (access.hasError || sources.any((s)=>s.hasError)) {
        return EmptyState(icon:Icons.cloud_off_outlined,title:'Check-in indisponível',
          subtitle:'Não foi possível confirmar os dados remotos.',
          action:OutlinedButton(onPressed:(){
            ref.invalidateOperationalEventDetail(widget.eventId);
            ref.invalidateOperationalEventDays(widget.eventId);
            ref.invalidate(eventVehiclesProvider(widget.eventId));
            ref.invalidate(eventPassengersProvider(widget.eventId));
            ref.invalidate(eventAllocationsProvider(widget.eventId));
            ref.invalidate(eventCheckInsProvider(widget.eventId));
          },child:const Text('Tentar novamente')));
      }
      if (!access.isReady || sources.any((s)=>s.isLoading || !s.hasValue)) {
        return const Center(child:CircularProgressIndicator());
      }
      final loadedEvent=eventAsync.requireValue;
      if (loadedEvent==null) {
        return const EmptyState(icon:Icons.lock_outline,title:'Check-in bloqueado',
          subtitle:'O coordenador ainda não liberou o check-in para o seu perfil.');
      }
      event=loadedEvent;
      days=dayAsync.requireValue;
      final allVehicles=vehicleAsync.requireValue;
      final allPassengers=passengerAsync.requireValue;
      allAllocations=allocationAsync.requireValue;
      final records=checkAsync.requireValue;
      vehicleAuthorized=(id)=>_enabledOperation(access,event,id,SctPermission.performCheckIn) ||
          _enabledOperation(access,event,id,SctPermission.performCheckOut);
      vehicles=allVehicles.where((v)=>v.eventId==widget.eventId && vehicleAuthorized(v.id)).toList();
      final hadGrant = allVehicles.any((v) => v.eventId == widget.eventId &&
          (access.can(SctPermission.performCheckIn, vehicleId: v.id) ||
           access.can(SctPermission.performCheckOut, vehicleId: v.id)));
      if (vehicles.isEmpty && hadGrant) {
        return const EmptyState(icon:Icons.lock_outline,title:'Check-in bloqueado',
          subtitle:'O coordenador ainda não liberou o check-in para o seu perfil.');
      }
      scoped=access.hasVehicleScopeRestriction;
      passengerById=(id)=>allPassengers.where((p)=>p.id==id && p.eventId==widget.eventId).firstOrNull;
      vehicleById=(id)=>allVehicles.where((v)=>v.id==id && v.eventId==widget.eventId).firstOrNull;
      allocationsForVehicleDay=(vehicleId,dayId)=>allAllocations.where((a)=>a.vehicleId==vehicleId && a.dayId==dayId).toList();
      segmentStatus=(id,dir)=>records.where((r)=>r.allocationId==id && r.direction==dir).firstOrNull?.segmentStatus??CheckInSegmentStatus.pending;
      if (allAllocations.any((a)=>a.isActive && vehicles.any((v)=>v.id==a.vehicleId) && passengerById(a.passengerId)==null)) {
        return const EmptyState(icon:Icons.error_outline,title:'Dados operacionais incompletos',
          subtitle:'Atualize a lista antes de registrar embarques.');
      }
    } else {
      final store=ref.watch(localStoreProvider);
      event=store.eventById(widget.eventId)!;
      final user=store.user!;
      if (!user.canCheckIn(event)) {
        return const EmptyState(icon: Icons.lock_outline,title:'Check-in bloqueado',
          subtitle:'O coordenador ainda não liberou o check-in para o seu perfil.');
      }
      days=store.daysForEvent(widget.eventId);
      vehicles=_visibleVehicles(store,user);
      scoped=user.role==UserRole.captain || user.role==UserRole.captainHelper;
      vehicleAuthorized=(id)=>_isVehicleAuthorized(user,id);
      passengerById=store.passengerById;
      vehicleById=store.vehicleById;
      allocationsForVehicleDay=store.allocationsForVehicleDay;
      allAllocations=store.allocationsForEvent(widget.eventId,activeOnly:false);
      segmentStatus=store.checkInSegmentStatus;
    }
    VehicleStop? stopById(String vehicleId,String stopId) =>
        vehicleById(vehicleId)?.stops.where((s)=>s.id==stopId).firstOrNull;

    if (days.isEmpty) {
      return const EmptyState(
        icon: Icons.calendar_today_outlined,
        title: 'Nenhum dia cadastrado',
        subtitle:
            'Cadastre os dias do evento nas Configurações para realizar o check-in.',
      );
    }

    if (vehicles.isEmpty) {
      final isCaptain = scoped;
      return EmptyState(
        icon: Icons.directions_bus_outlined,
        title: isCaptain
            ? 'Nenhum veículo atribuído'
            : 'Nenhum veículo cadastrado',
        subtitle: isCaptain
            ? 'Você ainda não possui veículo designado para realizar o check-in neste evento.'
            : 'Adicione ônibus na aba Ônibus para organizar os embarques.',
      );
    }

    // Deep-link / testes: aplica seleção inicial uma vez, com validação.
    if (!_seededInitialNav) {
      _seededInitialNav = true;
      final initialDay = widget.initialDayId;
      final initialVehicle = widget.initialVehicleId;
      if (initialDay != null && days.any((d) => d.id == initialDay)) {
        _dayId = initialDay;
        if (initialVehicle != null &&
            vehicles.any((v) => v.id == initialVehicle) &&
            vehicleAuthorized(initialVehicle)) {
          _vehicleId = initialVehicle;
        }
      }
    }

    if (_dayId != null && !days.any((d) => d.id == _dayId)) {
      _dayId = null;
      _vehicleId = null;
    }
    if (_vehicleId != null &&
        (!vehicles.any((v) => v.id == _vehicleId) ||
            !vehicleAuthorized(_vehicleId!))) {
      _vehicleId = null;
    }

    if (_dayId == null) {
      return _DaySelectionView(event: event, days: days, onSelect: _selectDay);
    }

    final currentDay = days.firstWhere((d) => d.id == _dayId);

    if (_vehicleId == null) {
      return _VehicleSelectionView(
        event: event,
        day: currentDay,
        vehicles: vehicles,
        occupancyFor: (vehicleId) {
          final active = allocationsForVehicleDay(vehicleId, _dayId!)
              .where((a) => a.isActive);
          var people = 0;
          var seats = 0;
          for (final a in active) {
            people++;
            final p = passengerById(a.passengerId);
            if (p != null && p.occupiesSeat) seats++;
          }
          return (people: people, seats: seats);
        },
        onBack: _backToDays,
        onSelect: _selectVehicle,
      );
    }

    if (!vehicleAuthorized(_vehicleId!)) {
      return EmptyState(
        icon: Icons.lock_outline,
        title: 'Veículo não autorizado',
        subtitle:
            'Você só pode acessar o check-in do veículo designado ao seu perfil.',
        action: OutlinedButton.icon(
          key: const ValueKey('checkin-unauthorized-back'),
          onPressed: _backToVehicles,
          icon: const Icon(Icons.arrow_back, size: 16),
          label: const Text('Voltar aos veículos'),
        ),
      );
    }

    final currentVehicle = vehicles.firstWhere((v) => v.id == _vehicleId);

    // Alocações do veículo e dia selecionados
    final vehicleDayAllocs = allocationsForVehicleDay(
      currentVehicle.id,
      _dayId!,
    );

    final baseList = CheckInListQuery.baseForFilter(
      vehicleDayAllocs: vehicleDayAllocs,
      filter: _listFilter,
    );
    final filteredList = CheckInListQuery.applyContentFilters(
      base: baseList,
      filterMinor: _filterMinor,
      filterStudent: _filterStudent,
      filterColo: _filterColo,
      filterStopId: _filterStopId,
      searchQuery: _search.text,
      passengerById: passengerById,
    );
    final displayList = CheckInListQuery.applySort(
      list: filteredList,
      sortAlpha: _sortAlpha,
      passengerById: passengerById,
    );

    // Indicadores alinhados à lista filtrada (somente ativos operacionais)
    final metrics = CheckInListMetrics.fromData(
      displayList: displayList,passengerById:passengerById,segmentStatus:segmentStatus,
    );
    final scopeLabel = _hasContentFilters
        ? 'Lista filtrada · ${currentVehicle.name} · ${currentDay.label}'
        : '${currentVehicle.name} · ${currentDay.label}';

    final activeOnDay = vehicleDayAllocs.where((a) => a.isActive).length;

    // UX-C1: bloco superior com altura intrínseca (sem teto ~48%).
    // A lista recebe o espaço restante via Expanded.
    return Column(
      key: ValueKey('checkin-workspace-${currentDay.id}-${currentVehicle.id}'),
      children: [
        Container(
          key: const ValueKey('checkin-workspace-top'),
          color: isDark ? AppColors.surfaceDark : AppColors.surfaceLight,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // ── 1. Cabeçalho compacto ──
              Padding(
                key: const ValueKey('checkin-workspace-header'),
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.xs,
                  AppSpacing.xs,
                  AppSpacing.md,
                  0,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    IconButton(
                      key: const ValueKey('checkin-back-vehicles'),
                      tooltip: 'Voltar aos veículos',
                      onPressed: _backToVehicles,
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.arrow_back_rounded),
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            currentVehicle.name,
                            key: const ValueKey('checkin-workspace-vehicle'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          Text(
                            '${currentDay.label} · ${AppFormatters.date(currentDay.date)}'
                            ' · ${currentVehicle.type.label}'
                            ' · $activeOnDay/${currentVehicle.localCapacity}',
                            key: const ValueKey('checkin-workspace-day'),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: OperationalTypography.secondary(
                              theme.textTheme,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),

              // ── 2. Equipe do veículo (sempre visível) ──
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
                child: _CheckInVehicleTeamPanel(
                  key: ValueKey('checkin-team-${currentVehicle.id}'),
                  vehicle: currentVehicle,
                  passengerById: passengerById,
                ),
              ),

              // ── 3. Indicadores compactos (C1) ──
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.sm,
                  0,
                  AppSpacing.sm,
                  AppSpacing.xs,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _CheckInTotalBanner(
                      total: metrics.totalActive,
                      coloCount: metrics.coloCount,
                      occupiedSeats: metrics.occupiedSeats,
                      capacity: currentVehicle.localCapacity,
                      scopeLabel: scopeLabel,
                      inactiveDisplayed: metrics.inactiveDisplayed,
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: _CheckInLegPanel(
                            title: 'Ida',
                            icon: Icons.flight_takeoff_rounded,
                            counts: metrics.outbound,
                            attendedLabel: 'Compareceram',
                            absentLabel: 'Não embarcaram',
                          ),
                        ),
                        const SizedBox(width: AppSpacing.xs),
                        Expanded(
                          child: _CheckInLegPanel(
                            title: 'Volta',
                            icon: Icons.flight_land_rounded,
                            counts: metrics.inbound,
                            attendedLabel: 'Retornaram',
                            absentLabel: 'Não retornaram',
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),

              // ── 4. Busca + filtros recolhíveis (C2) ──
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.sm,
                  0,
                  AppSpacing.sm,
                  AppSpacing.sm,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      key: const ValueKey('checkin-search-field'),
                      controller: _search,
                      onChanged: (_) => setState(() {}),
                      decoration: InputDecoration(
                        hintText: 'Buscar passageiro por nome...',
                        prefixIcon: const Icon(Icons.search_rounded, size: 20),
                        suffixIcon: _search.text.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.clear, size: 18),
                                onPressed: () {
                                  _search.clear();
                                  setState(() {});
                                },
                              )
                            : null,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.md,
                          vertical: AppSpacing.xs,
                        ),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Material(
                      color: Colors.transparent,
                      child: InkWell(
                        key: const ValueKey('checkin-filters-toggle'),
                        onTap: () => setState(
                          () => _filtersExpanded = !_filtersExpanded,
                        ),
                        borderRadius: BorderRadius.circular(
                          AppSpacing.radiusSm,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: AppSpacing.xs,
                            vertical: 6,
                          ),
                          child: Row(
                            children: [
                              Icon(
                                Icons.filter_list_rounded,
                                size: 18,
                                color: _hasActiveFilters
                                    ? AppColors.brand
                                    : cs.onSurfaceVariant,
                              ),
                              const SizedBox(width: 6),
                              Expanded(
                                child: Text(
                                  _filtersExpanded
                                      ? 'Ocultar filtros'
                                      : 'Filtros e ordenação',
                                  style: OperationalTypography.secondary(
                                    theme.textTheme,
                                    color: _hasActiveFilters
                                        ? AppColors.brand
                                        : cs.onSurfaceVariant,
                                    weight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              if (_hasActiveFilters)
                                Padding(
                                  key: const ValueKey(
                                    'checkin-filters-active-badge',
                                  ),
                                  padding: const EdgeInsets.only(right: 6),
                                  child: Text(
                                    'Ativos',
                                    style: OperationalTypography.meta(
                                      theme.textTheme,
                                      color: AppColors.brand,
                                      weight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              Icon(
                                _filtersExpanded
                                    ? Icons.expand_less_rounded
                                    : Icons.expand_more_rounded,
                                size: 20,
                                color: cs.onSurfaceVariant,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                    if (_filtersExpanded)
                      Padding(
                        padding: const EdgeInsets.only(top: AppSpacing.xs),
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              FilterChip(
                                key: const ValueKey('checkin-filter-all'),
                                avatar: const Icon(
                                  Icons.list_alt_rounded,
                                  size: 14,
                                ),
                                label: const Text('Todos'),
                                selected: _listFilter == CheckInListFilter.all,
                                visualDensity: VisualDensity.compact,
                                onSelected: (_) => setState(
                                  () => _listFilter = CheckInListFilter.all,
                                ),
                              ),
                              const SizedBox(width: 6),
                              FilterChip(
                                key: const ValueKey('checkin-filter-desisted'),
                                avatar: const Icon(
                                  Icons.cancel_outlined,
                                  size: 14,
                                ),
                                label: const Text('Desistências'),
                                selected:
                                    _listFilter == CheckInListFilter.desisted,
                                visualDensity: VisualDensity.compact,
                                onSelected: (val) => setState(() {
                                  _listFilter = val
                                      ? CheckInListFilter.desisted
                                      : CheckInListFilter.all;
                                }),
                              ),
                              const SizedBox(width: 6),
                              FilterChip(
                                key: const ValueKey(
                                  'checkin-filter-relocations',
                                ),
                                avatar: const Icon(
                                  Icons.swap_horiz_rounded,
                                  size: 14,
                                ),
                                label: const Text('Realocações'),
                                selected:
                                    _listFilter ==
                                    CheckInListFilter.relocations,
                                visualDensity: VisualDensity.compact,
                                onSelected: (val) => setState(() {
                                  _listFilter = val
                                      ? CheckInListFilter.relocations
                                      : CheckInListFilter.all;
                                }),
                              ),
                              const SizedBox(width: 6),
                              FilterChip(
                                avatar: const Icon(
                                  Icons.child_care_rounded,
                                  size: 14,
                                ),
                                label: const Text('Menores'),
                                selected: _filterMinor,
                                visualDensity: VisualDensity.compact,
                                onSelected: (val) =>
                                    setState(() => _filterMinor = val),
                              ),
                              const SizedBox(width: 6),
                              FilterChip(
                                avatar: const Icon(
                                  Icons.school_rounded,
                                  size: 14,
                                ),
                                label: const Text('Estudantes'),
                                selected: _filterStudent,
                                visualDensity: VisualDensity.compact,
                                onSelected: (val) =>
                                    setState(() => _filterStudent = val),
                              ),
                              const SizedBox(width: 6),
                              FilterChip(
                                avatar: const Icon(
                                  Icons.child_friendly_rounded,
                                  size: 14,
                                ),
                                label: const Text('Colo'),
                                selected: _filterColo,
                                visualDensity: VisualDensity.compact,
                                onSelected: (val) =>
                                    setState(() => _filterColo = val),
                              ),
                              const SizedBox(width: 6),
                              if (currentVehicle.stops.isNotEmpty)
                                PopupMenuButton<String?>(
                                  onSelected: (stopId) =>
                                      setState(() => _filterStopId = stopId),
                                  child: Chip(
                                    avatar: const Icon(
                                      Icons.pin_drop_outlined,
                                      size: 14,
                                    ),
                                    label: Text(
                                      _filterStopId == null
                                          ? 'Parada: Todas'
                                          : 'Parada: ${stopById(currentVehicle.id, _filterStopId!)?.name ?? '—'}',
                                    ),
                                    backgroundColor: _filterStopId != null
                                        ? AppColors.brand.withValues(
                                            alpha: 0.15,
                                          )
                                        : null,
                                    deleteIcon: _filterStopId != null
                                        ? const Icon(Icons.close, size: 14)
                                        : const Icon(
                                            Icons.arrow_drop_down,
                                            size: 16,
                                          ),
                                    onDeleted: _filterStopId != null
                                        ? () => setState(
                                            () => _filterStopId = null,
                                          )
                                        : null,
                                    visualDensity: VisualDensity.compact,
                                  ),
                                  itemBuilder: (ctx) => [
                                    const PopupMenuItem<String?>(
                                      value: null,
                                      child: Text('Todas as paradas'),
                                    ),
                                    ...currentVehicle.stops.map(
                                      (s) => PopupMenuItem<String?>(
                                        value: s.id,
                                        child: Text(
                                          '#${s.sequence} - ${s.name}',
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              const SizedBox(width: 6),
                              FilterChip(
                                key: const ValueKey('checkin-sort-alpha'),
                                avatar: const Icon(
                                  Icons.sort_by_alpha_rounded,
                                  size: 14,
                                ),
                                label: Text(
                                  _sortAlpha
                                      ? 'Ordenar A–Z'
                                      : 'Ordenação original',
                                ),
                                selected: _sortAlpha,
                                visualDensity: VisualDensity.compact,
                                onSelected: (val) =>
                                    setState(() => _sortAlpha = val),
                              ),
                              if (_hasActiveFilters) ...[
                                const SizedBox(width: 8),
                                ActionChip(
                                  avatar: const Icon(
                                    Icons.filter_alt_off_outlined,
                                    size: 14,
                                  ),
                                  label: const Text('Limpar filtros'),
                                  visualDensity: VisualDensity.compact,
                                  onPressed: _clearFilters,
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Divider(
                height: 1,
                color: isDark ? AppColors.borderDark : AppColors.borderLight,
              ),
            ],
          ),
        ),

        // ── 5. Lista de Passageiros do Veículo ──
        Expanded(
          child: displayList.isEmpty
              ? SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
                  child: EmptyState(
                    icon: _listFilter == CheckInListFilter.desisted
                        ? Icons.cancel_outlined
                        : (_listFilter == CheckInListFilter.relocations
                              ? Icons.swap_horiz_rounded
                              : Icons.how_to_reg_outlined),
                    title: _listFilter == CheckInListFilter.desisted
                        ? 'Nenhuma desistência registrada'
                        : (_listFilter == CheckInListFilter.relocations
                              ? 'Nenhuma realocação de origem neste veículo'
                              : (_hasContentFilters
                                    ? 'Nenhum passageiro encontrado com esses filtros'
                                    : 'Nenhum passageiro alocado')),
                    subtitle: _hasContentFilters
                        ? 'Tente ajustar ou limpar os filtros de busca.'
                        : 'Aloque passageiros neste ônibus na aba "Ônibus" para gerenciar o check-in.',
                    action: _hasContentFilters
                        ? OutlinedButton.icon(
                            key: const ValueKey('checkin-empty-clear-filters'),
                            onPressed: _clearFilters,
                            icon: const Icon(
                              Icons.filter_alt_off_outlined,
                              size: 16,
                            ),
                            label: const Text('Limpar filtros'),
                          )
                        : null,
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md,
                    vertical: AppSpacing.sm,
                  ),
                  itemCount: displayList.length,
                  separatorBuilder: (_, __) => Divider(
                    height: 1,
                    color: isDark
                        ? AppColors.borderDark
                        : AppColors.borderLight,
                  ),
                  itemBuilder: (context, i) {
                    final a = displayList[i];
                    final p = passengerById(a.passengerId);
                    final isCaptain =
                        p != null && currentVehicle.isCaptainPassenger(p);
                    final isHelper =
                        p != null && currentVehicle.isHelperPassenger(p);
                    final stop = a.stopId != null
                        ? stopById(a.vehicleId, a.stopId!)
                        : null;
                    final outStatus = segmentStatus(
                      a.id,
                      'OUTBOUND',
                    );
                    final returnStatus = segmentStatus(
                      a.id,
                      'RETURN',
                    );
                    final bothAttended =
                        outStatus == CheckInSegmentStatus.attended &&
                        returnStatus == CheckInSegmentStatus.attended;
                    final sub = a.substitutePassengerId != null
                        ? passengerById(a.substitutePassengerId!)
                        : null;
                    final replacedId = CheckInListQuery.replacedPassengerIdOf(
                      allocation: a,
                      sameDayAllocs: vehicleDayAllocs,
                    );
                    final replaced = replacedId != null
                        ? passengerById(replacedId)
                        : null;

                    Widget segmentControls({required bool expanded}) {
                      if (!a.isActive) {
                        return Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: cs.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            a.status == AllocationStatus.desisted
                                ? 'Desistente'
                                : 'Inativo',
                            style: OperationalTypography.secondary(
                              theme.textTheme,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        );
                      }
                      final outBtn = _SegmentStatusButton(
                        key: ValueKey('segment-out-${a.id}'),
                        legLabel: 'Ida',
                        status: outStatus,
                        passengerName: p?.name,
                        expanded: expanded,
                        onPressed: () => _openSegmentActions(
                          context,
                          allocationId: a.id,
                          direction: 'OUTBOUND',
                          status: outStatus,
                          passengerName: p?.name,
                        ),
                      );
                      final retBtn = _SegmentStatusButton(
                        key: ValueKey('segment-ret-${a.id}'),
                        legLabel: 'Volta',
                        status: returnStatus,
                        passengerName: p?.name,
                        expanded: expanded,
                        onPressed: () => _openSegmentActions(
                          context,
                          allocationId: a.id,
                          direction: 'RETURN',
                          status: returnStatus,
                          passengerName: p?.name,
                        ),
                      );
                      if (expanded) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [outBtn, const SizedBox(height: 6), retBtn],
                        );
                      }
                      return Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [outBtn, const SizedBox(width: 8), retBtn],
                      );
                    }

                    final passengerInfo = Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              p?.name ?? 'Passageiro',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style:
                                  OperationalTypography.passengerName(
                                    theme.textTheme,
                                  )?.copyWith(
                                    decoration:
                                        a.status == AllocationStatus.desisted
                                        ? TextDecoration.lineThrough
                                        : null,
                                  ),
                            ),
                            if (isCaptain)
                              const StaffBadge(
                                role: UserRole.captain,
                                compact: true,
                              ),
                            if (isHelper)
                              const StaffBadge(
                                role: UserRole.captainHelper,
                                compact: true,
                              ),
                            if (p?.category == PassengerCategory.minor)
                              const StatusChip(
                                label: 'Menor',
                                icon: Icons.child_care_rounded,
                              ),
                            if (p?.category == PassengerCategory.student)
                              const StatusChip(
                                label: 'Estudante',
                                icon: Icons.school_rounded,
                              ),
                            if (p?.category == PassengerCategory.colo)
                              const StatusChip(
                                label: 'Colo',
                                icon: Icons.child_friendly_rounded,
                              ),
                            if (p?.category == PassengerCategory.adult)
                              const StatusChip(label: 'Adulto'),
                          ],
                        ),
                        const SizedBox(height: 3),
                        Wrap(
                          spacing: 10,
                          runSpacing: 3,
                          children: [
                            if (p?.documentNumber != null &&
                                p!.documentNumber!.isNotEmpty)
                              Text(
                                '${p.documentType ?? 'DOC'}: ${p.documentNumber}',
                                style: OperationalTypography.secondary(
                                  theme.textTheme,
                                  color: cs.onSurfaceVariant,
                                  weight: FontWeight.w500,
                                ),
                              ),
                            if (p?.category == PassengerCategory.colo) ...[
                              Builder(
                                builder: (_) {
                                  final display =
                                      ColoResponsibleDisplay.resolve(
                                        colo: p!,
                                        passengerById: passengerById,
                                      );
                                  return Text(
                                    display.label,
                                    style: OperationalTypography.secondary(
                                      theme.textTheme,
                                      color: display.inconsistent
                                          ? (isDark
                                                ? AppColors.warningLight
                                                : AppColors.warning)
                                          : cs.onSurfaceVariant,
                                      weight: FontWeight.w500,
                                    ),
                                  );
                                },
                              ),
                            ] else if (p?.category == PassengerCategory.minor)
                              Text(
                                p?.responsibleName != null &&
                                        p!.responsibleName!.isNotEmpty
                                    ? 'Resp: ${p.responsibleName}'
                                    : 'Resp: não informado',
                                style: OperationalTypography.secondary(
                                  theme.textTheme,
                                  color:
                                      p?.responsibleName != null &&
                                          p!.responsibleName!.isNotEmpty
                                      ? cs.onSurfaceVariant
                                      : (isDark
                                            ? AppColors.warningLight
                                            : AppColors.warning),
                                  weight: FontWeight.w500,
                                ),
                              )
                            else if (p?.category == PassengerCategory.student &&
                                p?.responsibleName != null &&
                                p!.responsibleName!.isNotEmpty)
                              Text(
                                'Resp: ${p.responsibleName}',
                                style: OperationalTypography.secondary(
                                  theme.textTheme,
                                  color: cs.onSurfaceVariant,
                                  weight: FontWeight.w500,
                                ),
                              ),
                            Text(
                              stop != null
                                  ? 'Parada: ${stop.name}'
                                  : 'Parada não informada',
                              style: OperationalTypography.secondary(
                                theme.textTheme,
                                color: cs.onSurfaceVariant,
                                weight: FontWeight.w500,
                              ),
                            ),
                            if (a.status == AllocationStatus.desisted)
                              Text(
                                sub != null
                                    ? 'Desistiu (Substituído por ${sub.name})'
                                    : 'Desistente',
                                style: OperationalTypography.secondary(
                                  theme.textTheme,
                                  color: isDark
                                      ? AppColors.dangerLight
                                      : AppColors.danger,
                                  weight: FontWeight.w700,
                                ),
                              )
                            else if (a.status == AllocationStatus.relocated)
                              Text(
                                a.relocatedToVehicleId != null
                                    ? 'Realocado (origem) → ${vehicleById(a.relocatedToVehicleId!)?.name ?? 'outro veículo'}'
                                    : 'Realocado (origem)',
                                style: OperationalTypography.secondary(
                                  theme.textTheme,
                                  color: isDark
                                      ? AppColors.warningLight
                                      : AppColors.warning,
                                  weight: FontWeight.w700,
                                ),
                              )
                            else if (replaced != null)
                              Text(
                                'Substituto de ${replaced.name}',
                                style: OperationalTypography.secondary(
                                  theme.textTheme,
                                  color: isDark
                                      ? AppColors.infoLight
                                      : AppColors.info,
                                  weight: FontWeight.w600,
                                ),
                              )
                            else if (CheckInListQuery.isRelocationDestination(
                              allocation: a,
                              sameDayAllocs: allAllocations.where((x) => x.dayId == a.dayId),
                            ))
                              Text(
                                'Recebido por realocação',
                                style: OperationalTypography.secondary(
                                  theme.textTheme,
                                  color: isDark
                                      ? AppColors.infoLight
                                      : AppColors.info,
                                  weight: FontWeight.w600,
                                ),
                              ),
                          ],
                        ),
                      ],
                    );

                    return Container(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final narrow = constraints.maxWidth < 520;
                          final avatar = CircleAvatar(
                            radius: 18,
                            backgroundColor: bothAttended
                                ? AppColors.success.withValues(alpha: 0.12)
                                : AppColors.brand.withValues(alpha: 0.08),
                            child: Icon(
                              bothAttended
                                  ? Icons.done_all_rounded
                                  : Icons.person_outline_rounded,
                              size: 18,
                              color: bothAttended
                                  ? AppColors.success
                                  : AppColors.brand,
                            ),
                          );

                          if (narrow) {
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    avatar,
                                    const SizedBox(width: AppSpacing.sm),
                                    Expanded(child: passengerInfo),
                                  ],
                                ),
                                const SizedBox(height: 8),
                                segmentControls(expanded: true),
                              ],
                            );
                          }

                          return Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              avatar,
                              const SizedBox(width: AppSpacing.sm),
                              Expanded(child: passengerInfo),
                              const SizedBox(width: AppSpacing.sm),
                              segmentControls(expanded: false),
                            ],
                          );
                        },
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

class _DaySelectionView extends StatelessWidget {
  final TransportEvent event;
  final List<EventDay> days;
  final ValueChanged<String> onSelect;

  const _DaySelectionView({
    required this.event,
    required this.days,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final cs = theme.colorScheme;

    return ListView(
      key: const ValueKey('checkin-day-selection'),
      padding: const EdgeInsets.all(AppSpacing.md),
      children: [
        Text(
          'Selecione o dia',
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          event.theme,
          style: OperationalTypography.secondary(
            theme.textTheme,
            color: cs.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        ...days.map((day) {
          return Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: Material(
              color: isDark ? AppColors.surfaceDark : AppColors.surfaceLight,
              borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
              child: InkWell(
                key: ValueKey('checkin-day-${day.id}'),
                borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                onTap: () => onSelect(day.id),
                child: Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(AppSpacing.md),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                    border: Border.all(
                      color: isDark
                          ? AppColors.borderDark
                          : AppColors.borderLight,
                    ),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.event_available_outlined,
                        color: AppColors.brand,
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              day.label,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            Text(
                              AppFormatters.date(day.date),
                              style: OperationalTypography.secondary(
                                theme.textTheme,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      Icon(
                        Icons.chevron_right_rounded,
                        color: cs.onSurfaceVariant,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        }),
      ],
    );
  }
}

class _VehicleSelectionView extends StatelessWidget {
  final TransportEvent event;
  final EventDay day;
  final List<Vehicle> vehicles;
  final ({int people, int seats}) Function(String vehicleId) occupancyFor;
  final VoidCallback onBack;
  final ValueChanged<String> onSelect;

  const _VehicleSelectionView({
    required this.event,
    required this.day,
    required this.vehicles,
    required this.occupancyFor,
    required this.onBack,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final cs = theme.colorScheme;

    if (vehicles.isEmpty) {
      return EmptyState(
        icon: Icons.directions_bus_outlined,
        title: 'Nenhum veículo neste dia',
        subtitle:
            'Volte e escolha outro dia, ou cadastre veículos na aba Ônibus.',
        action: OutlinedButton.icon(
          key: const ValueKey('checkin-empty-vehicles-back'),
          onPressed: onBack,
          icon: const Icon(Icons.arrow_back, size: 16),
          label: const Text('Voltar aos dias'),
        ),
      );
    }

    return Column(
      key: const ValueKey('checkin-vehicle-selection'),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.xs,
            AppSpacing.sm,
            AppSpacing.md,
            AppSpacing.sm,
          ),
          child: Row(
            children: [
              IconButton(
                key: const ValueKey('checkin-back-days'),
                tooltip: 'Voltar aos dias',
                onPressed: onBack,
                icon: const Icon(Icons.arrow_back_rounded),
              ),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Selecione o veículo',
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    Text(
                      '${day.label} · ${AppFormatters.date(day.date)}',
                      style: OperationalTypography.secondary(
                        theme.textTheme,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              0,
              AppSpacing.md,
              AppSpacing.md,
            ),
            itemCount: vehicles.length,
            separatorBuilder: (_, __) => const SizedBox(height: AppSpacing.sm),
            itemBuilder: (context, index) {
              final vehicle = vehicles[index];
              final occupancy = occupancyFor(vehicle.id);
              final capacity = vehicle.localCapacity;
              final free = capacity <= occupancy.seats
                  ? 0
                  : capacity - occupancy.seats;
              return Material(
                color: isDark ? AppColors.surfaceDark : AppColors.surfaceLight,
                borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                child: InkWell(
                  key: ValueKey('checkin-vehicle-${vehicle.id}'),
                  borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                  onTap: () => onSelect(vehicle.id),
                  child: Container(
                    padding: const EdgeInsets.all(AppSpacing.md),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                      border: Border.all(
                        color: isDark
                            ? AppColors.borderDark
                            : AppColors.borderLight,
                      ),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          vehicle.type == VehicleType.bus
                              ? Icons.directions_bus_rounded
                              : Icons.directions_car_rounded,
                          color: AppColors.brand,
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                vehicle.name,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              Text(
                                '${vehicle.type.label} · Capacidade $capacity',
                                style: OperationalTypography.secondary(
                                  theme.textTheme,
                                  color: cs.onSurfaceVariant,
                                ),
                              ),
                              Text(
                                'Pessoas ${occupancy.people} · '
                                'Vagas ${occupancy.seats}/$capacity · '
                                'livres $free',
                                style: OperationalTypography.meta(
                                  theme.textTheme,
                                  color: cs.onSurfaceVariant,
                                  weight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Icon(
                          Icons.chevron_right_rounded,
                          color: cs.onSurfaceVariant,
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }
}

/// Painel informativo da equipe do veículo selecionado (Etapa C3 / UX-C1).
class _CheckInVehicleTeamPanel extends StatelessWidget {
  final Vehicle vehicle;
  final Passenger? Function(String id) passengerById;

  const _CheckInVehicleTeamPanel({
    super.key,
    required this.vehicle,
    required this.passengerById,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final cs = theme.colorScheme;
    final captainName = CheckInVehicleTeam.captainLabel(
      vehicle: vehicle,
      passengerById: passengerById,
    );
    final helperName = CheckInVehicleTeam.helperLabel(
      vehicle: vehicle,
      passengerById: passengerById,
    );
    final captainSet =
        CheckInVehicleTeam.captainDisplayName(
          vehicle: vehicle,
          passengerById: passengerById,
        ) !=
        null;
    final helperSet =
        CheckInVehicleTeam.helperDisplayName(
          vehicle: vehicle,
          passengerById: passengerById,
        ) !=
        null;

    return Container(
      key: const ValueKey('checkin-vehicle-team-panel'),
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
      decoration: BoxDecoration(
        color: isDark
            ? AppColors.canvasDark.withValues(alpha: 0.55)
            : AppColors.canvasLight.withValues(alpha: 0.9),
        borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
        border: Border.all(
          color: isDark ? AppColors.borderDark : AppColors.borderLight,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Equipe do veículo',
            style: OperationalTypography.meta(
              theme.textTheme,
              color: cs.onSurfaceVariant,
              weight: FontWeight.w700,
            )?.copyWith(height: 1.1),
          ),
          _TeamRoleLine(
            role: UserRole.captain,
            name: captainName,
            designated: captainSet,
            valueKey: 'checkin-team-captain',
          ),
          const SizedBox(height: 2),
          _TeamRoleLine(
            role: UserRole.captainHelper,
            name: helperName,
            designated: helperSet,
            valueKey: 'checkin-team-helper',
          ),
        ],
      ),
    );
  }
}

class _TeamRoleLine extends StatelessWidget {
  final UserRole role;
  final String name;
  final bool designated;
  final String valueKey;

  const _TeamRoleLine({
    required this.role,
    required this.name,
    required this.designated,
    required this.valueKey,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final cs = theme.colorScheme;
    final isCaptain = role == UserRole.captain;
    final palette = StaffBadge.colorsFor(role, isDark: isDark);
    final roleLabel = isCaptain ? 'Capitão' : 'Ajudante';
    final icon = isCaptain ? Icons.shield_rounded : Icons.support_agent_rounded;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 1),
          child: Icon(icon, size: 14, color: palette.foreground),
        ),
        const SizedBox(width: 4),
        Text(
          '$roleLabel:',
          style: OperationalTypography.meta(
            theme.textTheme,
            color: palette.foreground,
            weight: FontWeight.w700,
          )?.copyWith(height: 1.15),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            name,
            key: ValueKey(valueKey),
            softWrap: true,
            style: OperationalTypography.meta(
              theme.textTheme,
              color: designated ? cs.onSurface : cs.onSurfaceVariant,
              weight: designated ? FontWeight.w600 : FontWeight.w500,
            )?.copyWith(height: 1.15),
          ),
        ),
      ],
    );
  }
}

class _CheckInTotalBanner extends StatelessWidget {
  final int total;
  final int coloCount;
  final int occupiedSeats;
  final int capacity;
  final String scopeLabel;
  final int inactiveDisplayed;

  const _CheckInTotalBanner({
    required this.total,
    required this.coloCount,
    required this.occupiedSeats,
    required this.capacity,
    required this.scopeLabel,
    required this.inactiveDisplayed,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final free = capacity <= occupiedSeats ? 0 : capacity - occupiedSeats;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: isDark ? AppColors.canvasDark : AppColors.canvasLight,
        borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
        border: Border.all(
          color: isDark ? AppColors.borderDark : AppColors.borderLight,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.people_outline_rounded,
                size: 16,
                color: AppColors.brand,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'Pessoas na lista',
                  style: theme.textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: AppColors.brand,
                  ),
                ),
              ),
              Text(
                '$total',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
          Text(
            'Colo $coloCount · Vagas $occupiedSeats/$capacity · livres $free'
            ' · $scopeLabel',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: OperationalTypography.meta(
              theme.textTheme,
              color: isDark
                  ? AppColors.textSecondaryDark
                  : AppColors.textSecondaryLight,
              weight: FontWeight.w600,
            ),
          ),
          if (inactiveDisplayed > 0) ...[
            const SizedBox(height: 2),
            Text(
              '$inactiveDisplayed registro(s) histórico(s) na lista '
              '(desistência/realocação) — não entram nos indicadores.',
              style: OperationalTypography.meta(
                theme.textTheme,
                color: isDark ? AppColors.warningLight : AppColors.warning,
                weight: FontWeight.w600,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _CheckInLegPanel extends StatelessWidget {
  final String title;
  final IconData icon;
  final CheckInLegCounts counts;
  final String attendedLabel;
  final String absentLabel;

  const _CheckInLegPanel({
    required this.title,
    required this.icon,
    required this.counts,
    required this.attendedLabel,
    required this.absentLabel,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final successFg = isDark ? AppColors.successLight : AppColors.success;
    final warningFg = isDark ? AppColors.warningLight : AppColors.warning;
    final pendingFg = isDark ? AppColors.brandLight : AppColors.brand;

    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: AppSpacing.xs,
      ),
      decoration: BoxDecoration(
        color: isDark ? AppColors.canvasDark : AppColors.canvasLight,
        borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
        border: Border.all(
          color: isDark ? AppColors.borderDark : AppColors.borderLight,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 14, color: AppColors.brand),
              const SizedBox(width: 4),
              Text(
                title,
                style: theme.textTheme.labelLarge?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          _LegStatRow(
            icon: Icons.check_circle_outline,
            label: attendedLabel,
            value: counts.attended,
            color: successFg,
          ),
          const SizedBox(height: 2),
          _LegStatRow(
            icon: Icons.person_off_outlined,
            label: absentLabel,
            value: counts.absent,
            color: warningFg,
          ),
          const SizedBox(height: 2),
          _LegStatRow(
            icon: Icons.radio_button_unchecked,
            label: 'Pendentes',
            value: counts.pending,
            color: pendingFg,
          ),
        ],
      ),
    );
  }
}

class _LegStatRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final int value;
  final Color color;

  const _LegStatRow({
    required this.icon,
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Icon(icon, size: 14, color: color),
        const SizedBox(width: 4),
        Expanded(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: OperationalTypography.meta(
              theme.textTheme,
              color: theme.colorScheme.onSurface,
              weight: FontWeight.w600,
            ),
          ),
        ),
        Text(
          '$value',
          style: theme.textTheme.labelLarge?.copyWith(
            fontWeight: FontWeight.w800,
            color: color,
          ),
        ),
      ],
    );
  }
}

/// Controle de trecho (ida/volta) com 3 estados e dica de alteração (C4).
class _SegmentStatusButton extends StatelessWidget {
  final String legLabel;
  final CheckInSegmentStatus status;
  final String? passengerName;
  final bool expanded;
  final VoidCallback onPressed;

  const _SegmentStatusButton({
    super.key,
    required this.legLabel,
    required this.status,
    required this.onPressed,
    this.passengerName,
    this.expanded = false,
  });

  String get _statusVerb {
    switch (status) {
      case CheckInSegmentStatus.attended:
        return legLabel == 'Ida' ? 'Compareceu' : 'Retornou';
      case CheckInSegmentStatus.absent:
        return legLabel == 'Ida' ? 'Não embarcou' : 'Não retornou';
      case CheckInSegmentStatus.pending:
        return 'Pendente';
    }
  }

  String get _hint {
    return status == CheckInSegmentStatus.pending
        ? 'Toque para registrar'
        : 'Toque para alterar';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final name = passengerName ?? 'passageiro';

    late final Color fg;
    late final Color bg;
    late final Color border;
    late final IconData icon;

    switch (status) {
      case CheckInSegmentStatus.attended:
        fg = isDark ? AppColors.successLight : AppColors.success;
        bg = isDark ? AppColors.successBgDark : AppColors.successBg;
        border = fg.withValues(alpha: 0.45);
        icon = Icons.check_circle_rounded;
      case CheckInSegmentStatus.absent:
        fg = isDark ? AppColors.warningLight : AppColors.warning;
        bg = isDark ? AppColors.warningBgDark : AppColors.warningBg;
        border = fg.withValues(alpha: 0.45);
        icon = Icons.person_off_outlined;
      case CheckInSegmentStatus.pending:
        fg = isDark ? AppColors.brandLight : AppColors.brand;
        bg = isDark
            ? AppColors.surfaceDark.withValues(alpha: 0.35)
            : AppColors.surfaceLight;
        border = fg.withValues(alpha: 0.55);
        icon = Icons.radio_button_unchecked;
    }

    final texts = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          legLabel,
          style: OperationalTypography.checkAction(theme.textTheme, color: fg),
        ),
        Text(
          _statusVerb,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: OperationalTypography.meta(
            theme.textTheme,
            color: fg,
            weight: FontWeight.w600,
          ),
        ),
        Text(
          _hint,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: OperationalTypography.meta(
            theme.textTheme,
            color: isDark
                ? AppColors.textSecondaryDark
                : AppColors.textSecondaryLight,
          ),
        ),
      ],
    );

    final content = Container(
      width: expanded ? double.infinity : 148,
      constraints: const BoxConstraints(minHeight: 48),
      padding: EdgeInsets.symmetric(
        horizontal: expanded ? 12 : 10,
        vertical: 6,
      ),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
        border: Border.all(color: border, width: 1.2),
      ),
      child: Row(
        children: [
          Icon(icon, size: 18, color: fg),
          const SizedBox(width: 8),
          Expanded(child: texts),
          Icon(
            Icons.chevron_right_rounded,
            size: 18,
            color: fg.withValues(alpha: 0.85),
          ),
        ],
      ),
    );

    return Semantics(
      button: true,
      label: '$legLabel de $name: $_statusVerb. $_hint.',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
          child: content,
        ),
      ),
    );
  }
}
