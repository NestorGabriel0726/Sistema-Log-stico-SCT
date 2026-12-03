import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../core/config/backend_mode.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/ui_bits.dart';
import '../../../data/authorization_providers.dart';
import '../../../data/providers.dart';
import '../../../domain/models.dart';
import '../../../domain/repositories/repositories_provider.dart';
import '../widgets/vehicle_departure_schedule_section.dart';

final _uuidPattern = RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
);

StoreResult _successFeedbackResult(StoreResult result, {required bool isEdit}) {
  final msg = result.message.trim();
  if (msg.isEmpty || msg == 'OK' || _uuidPattern.hasMatch(msg)) {
    return StoreResult.ok(
      isEdit
          ? 'Veículo atualizado com sucesso.'
          : 'Veículo cadastrado com sucesso.',
    );
  }
  return result;
}

Future<void> showVehicleSheet(
  BuildContext context,
  WidgetRef ref,
  String eventId, {
  Vehicle? existing,
}) async {
  const uuid = Uuid();
  final name = TextEditingController(text: existing?.name ?? '');
  final physical = TextEditingController(
    text: '${existing?.physicalCapacity ?? 46}',
  );
  final local = TextEditingController(text: '${existing?.localCapacity ?? 30}');
  var type = existing?.type ?? VehicleType.bus;
  final stops = <VehicleStop>[...(existing?.stops ?? const [])];
  final existingStopIds = {
    for (final stop in existing?.stops ?? const <VehicleStop>[]) stop.id,
  };
  final reassignStops = <String, String>{};
  var isSaving = false;
  String? submitError;

  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) {
      return Padding(
        padding: EdgeInsets.only(
          left: AppSpacing.lg,
          right: AppSpacing.lg,
          top: AppSpacing.md,
          bottom: MediaQuery.of(ctx).viewInsets.bottom + AppSpacing.lg,
        ),
        child: Consumer(
          builder: (ctx, sheetRef, _) {
            final access = sheetRef.watch(
              eventEffectiveAccessProvider(eventId),
            );
            final isSupabase =
                sheetRef.watch(backendModeProvider) == BackendMode.supabase;
            if (existing != null && isSupabase) {
              // Mantém a leitura remota de alocações aquecida para validar paradas.
              sheetRef.watch(eventAllocationsProvider(eventId));
            }
            final theme = Theme.of(ctx);
            final cs = theme.colorScheme;
            final isDark = theme.brightness == Brightness.dark;

            if (access.isLoading) {
              return const Padding(
                padding: EdgeInsets.symmetric(vertical: AppSpacing.xl),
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
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  EmptyState(
                    icon: Icons.lock_outline,
                    title: 'Autorização indisponível',
                    subtitle:
                        access.errorMessage ??
                        'Não foi possível confirmar suas permissões para este evento.',
                  ),
                  const SizedBox(height: AppSpacing.md),
                  OutlinedButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('Fechar'),
                  ),
                ],
              );
            }

            final canOperateVehicle = existing == null
                ? access.canCreateVehicles
                : (access.canManageVehicles &&
                      access.canAccessVehicle(existing.id));

            if (!access.hasEventAccess || !canOperateVehicle) {
              final subtitle = !access.hasEventAccess
                  ? 'Você não possui acesso autorizado a este evento.'
                  : existing != null && !access.canAccessVehicle(existing.id)
                  ? 'Você não possui acesso autorizado a este veículo.'
                  : 'Você não possui permissão para gerenciar veículos neste evento.';
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  EmptyState(
                    icon: Icons.lock_outline,
                    title: 'Acesso não autorizado',
                    subtitle: subtitle,
                  ),
                  const SizedBox(height: AppSpacing.md),
                  OutlinedButton(
                    onPressed: () => Navigator.pop(ctx),
                    child: const Text('Fechar'),
                  ),
                ],
              );
            }

            Future<List<Allocation>?> loadAllocationsForStopCheck() async {
              if (!isSupabase) {
                final store = sheetRef.read(localStoreProvider);
                return store.allocationsForEvent(eventId, activeOnly: false);
              }
              final cached = sheetRef
                  .read(eventAllocationsProvider(eventId))
                  .valueOrNull;
              if (cached != null) return cached;
              try {
                return await sheetRef
                    .read(allocationsRepositoryProvider)
                    .listForEvent(eventId, activeOnly: false);
              } catch (_) {
                return null;
              }
            }

            return StatefulBuilder(
              builder: (ctx, setLocal) {
                return PopScope(
                  canPop: !isSaving,
                  child: SingleChildScrollView(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Icon(
                              existing == null
                                  ? Icons.add_circle_outline
                                  : Icons.edit_outlined,
                              color: AppColors.brand,
                            ),
                            const SizedBox(width: AppSpacing.sm),
                            Text(
                              existing == null
                                  ? 'Novo veículo'
                                  : 'Editar veículo',
                              style: Theme.of(ctx).textTheme.titleMedium,
                            ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.lg),
                        TextField(
                          controller: name,
                          enabled: !isSaving,
                          decoration: const InputDecoration(
                            labelText: 'Nome do veículo',
                            hintText: 'Ex.: Ônibus 1',
                            prefixIcon: Icon(
                              Icons.directions_bus_outlined,
                              size: 20,
                            ),
                          ),
                          textInputAction: TextInputAction.next,
                        ),
                        const SizedBox(height: AppSpacing.md),
                        DropdownButtonFormField<VehicleType>(
                          initialValue: type,
                          decoration: const InputDecoration(
                            labelText: 'Tipo',
                            prefixIcon: Icon(Icons.category_outlined, size: 20),
                          ),
                          items: VehicleType.values
                              .map(
                                (t) => DropdownMenuItem(
                                  value: t,
                                  child: Text(t.label),
                                ),
                              )
                              .toList(),
                          onChanged: isSaving
                              ? null
                              : (v) => setLocal(() => type = v ?? type),
                        ),
                        const SizedBox(height: AppSpacing.md),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: physical,
                                enabled: !isSaving,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(
                                  labelText: 'Capacidade física',
                                ),
                                textInputAction: TextInputAction.next,
                              ),
                            ),
                            const SizedBox(width: AppSpacing.md),
                            Expanded(
                              child: TextField(
                                controller: local,
                                enabled: !isSaving,
                                keyboardType: TextInputType.number,
                                decoration: const InputDecoration(
                                  labelText: 'Limite local',
                                ),
                                textInputAction: TextInputAction.done,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.lg),

                        // Seção de Pontos de Parada
                        Row(
                          children: [
                            const Icon(
                              Icons.pin_drop_outlined,
                              size: 18,
                              color: AppColors.brand,
                            ),
                            const SizedBox(width: AppSpacing.xs),
                            Expanded(
                              child: Text(
                                'Pontos de Parada (${stops.length})',
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                            FilledButton.tonalIcon(
                              style: FilledButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 4,
                                ),
                              ),
                              onPressed: isSaving
                                  ? null
                                  : () async {
                                      final stopNameCtrl =
                                          TextEditingController();
                                      final stopRefCtrl =
                                          TextEditingController();
                                      final added = await showDialog<bool>(
                                        context: ctx,
                                        builder: (dialogCtx) => AlertDialog(
                                          title: const Text('Nova Parada'),
                                          content: Column(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              TextField(
                                                controller: stopNameCtrl,
                                                autofocus: true,
                                                decoration:
                                                    const InputDecoration(
                                                      labelText:
                                                          'Nome do ponto *',
                                                      hintText:
                                                          'Ex.: Praça Central',
                                                    ),
                                              ),
                                              const SizedBox(
                                                height: AppSpacing.sm,
                                              ),
                                              TextField(
                                                controller: stopRefCtrl,
                                                decoration: const InputDecoration(
                                                  labelText:
                                                      'Referência / Endereço (opcional)',
                                                  hintText:
                                                      'Ex.: Ao lado da igreja',
                                                ),
                                              ),
                                            ],
                                          ),
                                          actions: [
                                            TextButton(
                                              onPressed: () => Navigator.pop(
                                                dialogCtx,
                                                false,
                                              ),
                                              child: const Text('Cancelar'),
                                            ),
                                            FilledButton(
                                              onPressed: () => Navigator.pop(
                                                dialogCtx,
                                                true,
                                              ),
                                              child: const Text('Adicionar'),
                                            ),
                                          ],
                                        ),
                                      );
                                      if (added == true &&
                                          stopNameCtrl.text.trim().isNotEmpty) {
                                        setLocal(() {
                                          final newSeq = stops.isEmpty
                                              ? 1
                                              : stops.length + 1;
                                          stops.add(
                                            VehicleStop(
                                              id: uuid.v4(),
                                              name: stopNameCtrl.text.trim(),
                                              reference:
                                                  stopRefCtrl.text
                                                      .trim()
                                                      .isEmpty
                                                  ? null
                                                  : stopRefCtrl.text.trim(),
                                              sequence: newSeq,
                                            ),
                                          );
                                        });
                                      }
                                    },
                              icon: const Icon(Icons.add, size: 16),
                              label: const Text('Adicionar parada'),
                            ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          'Cadastre e ordene os pontos de embarque do trajeto deste veículo.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: AppSpacing.sm),

                        if (stops.isEmpty)
                          Container(
                            padding: const EdgeInsets.all(AppSpacing.md),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? AppColors.surfaceElevatedDark
                                  : AppColors.canvasLight,
                              borderRadius: BorderRadius.circular(
                                AppSpacing.radiusMd,
                              ),
                              border: Border.all(
                                color: isDark
                                    ? AppColors.borderDark
                                    : AppColors.borderLight,
                              ),
                            ),
                            child: Text(
                              'Nenhum ponto cadastrado. Clique em "+ Adicionar parada" para definir o itinerário.',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: cs.onSurfaceVariant,
                              ),
                              textAlign: TextAlign.center,
                            ),
                          )
                        else
                          ...List.generate(stops.length, (idx) {
                            final s = stops[idx];
                            return Container(
                              margin: const EdgeInsets.only(bottom: 6),
                              padding: const EdgeInsets.symmetric(
                                horizontal: AppSpacing.sm,
                                vertical: 6,
                              ),
                              decoration: BoxDecoration(
                                color: isDark
                                    ? AppColors.surfaceElevatedDark
                                    : AppColors.surfaceLight,
                                borderRadius: BorderRadius.circular(
                                  AppSpacing.radiusMd,
                                ),
                                border: Border.all(
                                  color: isDark
                                      ? AppColors.borderDark
                                      : AppColors.borderLight,
                                ),
                              ),
                              child: Row(
                                children: [
                                  Container(
                                    width: 24,
                                    height: 24,
                                    alignment: Alignment.center,
                                    decoration: BoxDecoration(
                                      color: AppColors.brand.withValues(
                                        alpha: 0.1,
                                      ),
                                      shape: BoxShape.circle,
                                    ),
                                    child: Text(
                                      '${idx + 1}',
                                      style: const TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.bold,
                                        color: AppColors.brand,
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: AppSpacing.sm),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          s.name,
                                          style: theme.textTheme.bodyMedium
                                              ?.copyWith(
                                                fontWeight: FontWeight.w600,
                                              ),
                                        ),
                                        if (s.reference != null &&
                                            s.reference!.isNotEmpty)
                                          Text(
                                            s.reference!,
                                            style: theme.textTheme.bodySmall
                                                ?.copyWith(
                                                  color: cs.onSurfaceVariant,
                                                ),
                                          ),
                                      ],
                                    ),
                                  ),
                                  IconButton(
                                    icon: const Icon(
                                      Icons.arrow_upward_rounded,
                                      size: 16,
                                    ),
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(
                                      minWidth: 28,
                                      minHeight: 28,
                                    ),
                                    tooltip: 'Mover para cima',
                                    onPressed: !isSaving && idx > 0
                                        ? () {
                                            setLocal(() {
                                              final item = stops.removeAt(idx);
                                              stops.insert(idx - 1, item);
                                              for (
                                                var k = 0;
                                                k < stops.length;
                                                k++
                                              ) {
                                                stops[k] = stops[k].copyWith(
                                                  sequence: k + 1,
                                                );
                                              }
                                            });
                                          }
                                        : null,
                                  ),
                                  IconButton(
                                    icon: const Icon(
                                      Icons.arrow_downward_rounded,
                                      size: 16,
                                    ),
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(
                                      minWidth: 28,
                                      minHeight: 28,
                                    ),
                                    tooltip: 'Mover para baixo',
                                    onPressed:
                                        !isSaving && idx < stops.length - 1
                                        ? () {
                                            setLocal(() {
                                              final item = stops.removeAt(idx);
                                              stops.insert(idx + 1, item);
                                              for (
                                                var k = 0;
                                                k < stops.length;
                                                k++
                                              ) {
                                                stops[k] = stops[k].copyWith(
                                                  sequence: k + 1,
                                                );
                                              }
                                            });
                                          }
                                        : null,
                                  ),
                                  IconButton(
                                    icon: const Icon(
                                      Icons.edit_outlined,
                                      size: 16,
                                    ),
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(
                                      minWidth: 28,
                                      minHeight: 28,
                                    ),
                                    tooltip: 'Editar parada',
                                    onPressed: isSaving
                                        ? null
                                        : () async {
                                            final editName =
                                                TextEditingController(
                                                  text: s.name,
                                                );
                                            final editRef =
                                                TextEditingController(
                                                  text: s.reference ?? '',
                                                );
                                            final updated = await showDialog<bool>(
                                              context: ctx,
                                              builder: (dialogCtx) => AlertDialog(
                                                title: const Text(
                                                  'Editar Parada',
                                                ),
                                                content: Column(
                                                  mainAxisSize:
                                                      MainAxisSize.min,
                                                  children: [
                                                    TextField(
                                                      controller: editName,
                                                      decoration:
                                                          const InputDecoration(
                                                            labelText:
                                                                'Nome do ponto *',
                                                          ),
                                                    ),
                                                    const SizedBox(
                                                      height: AppSpacing.sm,
                                                    ),
                                                    TextField(
                                                      controller: editRef,
                                                      decoration:
                                                          const InputDecoration(
                                                            labelText:
                                                                'Referência (opcional)',
                                                          ),
                                                    ),
                                                  ],
                                                ),
                                                actions: [
                                                  TextButton(
                                                    onPressed: () =>
                                                        Navigator.pop(
                                                          dialogCtx,
                                                          false,
                                                        ),
                                                    child: const Text(
                                                      'Cancelar',
                                                    ),
                                                  ),
                                                  FilledButton(
                                                    onPressed: () =>
                                                        Navigator.pop(
                                                          dialogCtx,
                                                          true,
                                                        ),
                                                    child: const Text('Salvar'),
                                                  ),
                                                ],
                                              ),
                                            );
                                            if (updated == true &&
                                                editName.text
                                                    .trim()
                                                    .isNotEmpty) {
                                              setLocal(() {
                                                stops[idx] = s.copyWith(
                                                  name: editName.text.trim(),
                                                  reference:
                                                      editRef.text
                                                          .trim()
                                                          .isEmpty
                                                      ? null
                                                      : editRef.text.trim(),
                                                );
                                              });
                                            }
                                          },
                                  ),
                                  IconButton(
                                    icon: const Icon(
                                      Icons.delete_outline,
                                      size: 16,
                                      color: AppColors.error,
                                    ),
                                    padding: EdgeInsets.zero,
                                    constraints: const BoxConstraints(
                                      minWidth: 28,
                                      minHeight: 28,
                                    ),
                                    tooltip: 'Remover parada',
                                    onPressed: isSaving
                                        ? null
                                        : () async {
                                            if (existing != null &&
                                                existingStopIds.contains(
                                                  s.id,
                                                )) {
                                              final eventAllocations =
                                                  await loadAllocationsForStopCheck();
                                              if (!ctx.mounted) return;
                                              if (eventAllocations == null) {
                                                await showDialog<void>(
                                                  context: ctx,
                                                  builder: (dCtx) => AlertDialog(
                                                    title: const Text(
                                                      'Não foi possível validar a parada',
                                                    ),
                                                    content: const Text(
                                                      'Não foi possível consultar as alocações desta parada no servidor. '
                                                      'Tente novamente antes de removê-la.',
                                                    ),
                                                    actions: [
                                                      FilledButton(
                                                        onPressed: () =>
                                                            Navigator.pop(dCtx),
                                                        child: const Text(
                                                          'Entendido',
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                );
                                                return;
                                              }

                                              final stopAllocations =
                                                  eventAllocations
                                                      .where(
                                                        (a) =>
                                                            a.vehicleId ==
                                                                existing.id &&
                                                            a.stopId == s.id,
                                                      )
                                                      .toList();
                                              final activeWithStop =
                                                  stopAllocations
                                                      .where((a) => a.isActive)
                                                      .toList();
                                              final historicalWithStop =
                                                  stopAllocations
                                                      .where((a) => !a.isActive)
                                                      .toList();

                                              if (historicalWithStop
                                                  .isNotEmpty) {
                                                await showDialog<void>(
                                                  context: ctx,
                                                  builder: (dCtx) => AlertDialog(
                                                    title: const Text(
                                                      'Parada com histórico protegido',
                                                    ),
                                                    content: Text(
                                                      'A parada "${s.name}" possui ${historicalWithStop.length} registro(s) histórico(s) '
                                                      'de alocação vinculado(s) e não pode ser removida.',
                                                    ),
                                                    actions: [
                                                      FilledButton(
                                                        onPressed: () =>
                                                            Navigator.pop(dCtx),
                                                        child: const Text(
                                                          'Entendido',
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                );
                                                return;
                                              }

                                              if (activeWithStop.isNotEmpty) {
                                                final otherStops = stops
                                                    .where(
                                                      (other) =>
                                                          other.id != s.id &&
                                                          (!isSupabase ||
                                                              existingStopIds
                                                                  .contains(
                                                                    other.id,
                                                                  )),
                                                    )
                                                    .toList();
                                                if (otherStops.isEmpty) {
                                                  await showDialog<void>(
                                                    context: ctx,
                                                    builder: (dCtx) => AlertDialog(
                                                      title: const Text(
                                                        'Parada com passageiros',
                                                      ),
                                                      content: Text(
                                                        isSupabase
                                                            ? 'A parada "${s.name}" possui ${activeWithStop.length} passageiro(s) ativo(s) associado(s). '
                                                                  'Cadastre e salve outra parada antes de removê-la para reatribuir os passageiros.'
                                                            : 'A parada "${s.name}" possui ${activeWithStop.length} passageiro(s) ativo(s) associado(s). '
                                                                  'Cadastre outra parada antes de removê-la para reatribuir os passageiros.',
                                                      ),
                                                      actions: [
                                                        FilledButton(
                                                          onPressed: () =>
                                                              Navigator.pop(
                                                                dCtx,
                                                              ),
                                                          child: const Text(
                                                            'Entendido',
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                  );
                                                  return;
                                                }

                                                VehicleStop? targetStop =
                                                    otherStops.first;
                                                final confirmed = await showDialog<bool>(
                                                  context: ctx,
                                                  builder: (dCtx) => StatefulBuilder(
                                                    builder: (dCtx, setDCtx) => AlertDialog(
                                                      title: const Text(
                                                        'Reatribuir passageiros da parada',
                                                      ),
                                                      content: Column(
                                                        mainAxisSize:
                                                            MainAxisSize.min,
                                                        crossAxisAlignment:
                                                            CrossAxisAlignment
                                                                .start,
                                                        children: [
                                                          Text(
                                                            'A parada "${s.name}" possui ${activeWithStop.length} passageiro(s) ativo(s) associado(s). '
                                                            'Selecione para qual parada esses passageiros serão transferidos:',
                                                          ),
                                                          const SizedBox(
                                                            height:
                                                                AppSpacing.md,
                                                          ),
                                                          DropdownButtonFormField<
                                                            VehicleStop
                                                          >(
                                                            initialValue:
                                                                targetStop,
                                                            isExpanded: true,
                                                            items: otherStops
                                                                .map(
                                                                  (
                                                                    os,
                                                                  ) => DropdownMenuItem(
                                                                    value: os,
                                                                    child: Text(
                                                                      os.name,
                                                                    ),
                                                                  ),
                                                                )
                                                                .toList(),
                                                            onChanged: (val) =>
                                                                setDCtx(
                                                                  () =>
                                                                      targetStop =
                                                                          val,
                                                                ),
                                                            decoration:
                                                                const InputDecoration(
                                                                  labelText:
                                                                      'Nova parada',
                                                                ),
                                                          ),
                                                        ],
                                                      ),
                                                      actions: [
                                                        TextButton(
                                                          onPressed: () =>
                                                              Navigator.pop(
                                                                dCtx,
                                                                false,
                                                              ),
                                                          child: const Text(
                                                            'Cancelar',
                                                          ),
                                                        ),
                                                        FilledButton(
                                                          onPressed: () =>
                                                              Navigator.pop(
                                                                dCtx,
                                                                true,
                                                              ),
                                                          child: const Text(
                                                            'Confirmar e remover',
                                                          ),
                                                        ),
                                                      ],
                                                    ),
                                                  ),
                                                );
                                                if (confirmed != true ||
                                                    targetStop == null) {
                                                  return;
                                                }
                                                reassignStops[s.id] =
                                                    targetStop!.id;
                                              }
                                            }
                                            setLocal(() {
                                              stops.removeAt(idx);
                                              for (
                                                var k = 0;
                                                k < stops.length;
                                                k++
                                              ) {
                                                stops[k] = stops[k].copyWith(
                                                  sequence: k + 1,
                                                );
                                              }
                                            });
                                          },
                                  ),
                                ],
                              ),
                            );
                          }),

                        const SizedBox(height: AppSpacing.lg),
                        if (existing != null) ...[
                          if (access.isRemote)
                            Container(
                              padding: const EdgeInsets.all(AppSpacing.md),
                              decoration: BoxDecoration(
                                color: isDark
                                    ? AppColors.surfaceDark
                                    : AppColors.surfaceLight,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: isDark
                                      ? AppColors.borderDark
                                      : AppColors.borderLight,
                                ),
                              ),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Icon(
                                    Icons.schedule_outlined,
                                    size: 18,
                                    color: cs.onSurfaceVariant,
                                  ),
                                  const SizedBox(width: AppSpacing.sm),
                                  Expanded(
                                    child: Text(
                                      'Horários de saída por dia do evento ainda não '
                                      'estão disponíveis no modo remoto.',
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(
                                            color: cs.onSurfaceVariant,
                                          ),
                                    ),
                                  ),
                                ],
                              ),
                            )
                          else
                            VehicleDepartureScheduleSection(
                              eventId: eventId,
                              vehicleId: existing.id,
                              vehicleName: name.text.trim().isEmpty
                                  ? existing.name
                                  : name.text.trim(),
                              canEdit: access.canManageEvent,
                            ),
                          const SizedBox(height: AppSpacing.lg),
                        ] else if (!access.isRemote) ...[
                          Text(
                            'Após salvar o veículo, edite-o novamente para configurar '
                            'os horários de saída por dia do evento.',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: AppSpacing.lg),
                        ],
                        if (submitError != null) ...[
                          Container(
                            key: const ValueKey('vehicle_sheet_error_banner'),
                            padding: const EdgeInsets.all(AppSpacing.md),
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
                                  size: 18,
                                  color: cs.onErrorContainer,
                                ),
                                const SizedBox(width: AppSpacing.sm),
                                Expanded(
                                  child: Text(
                                    submitError!,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: cs.onErrorContainer,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: AppSpacing.md),
                        ],
                        FilledButton.icon(
                          onPressed: isSaving
                              ? null
                              : () async {
                                  if (isSaving) return;
                                  final currentAccess = sheetRef.read(
                                    eventEffectiveAccessProvider(eventId),
                                  );
                                  final allowed =
                                      currentAccess.isReady &&
                                      currentAccess.hasEventAccess &&
                                      (existing == null
                                          ? currentAccess.canCreateVehicles
                                          : (currentAccess.canManageVehicles &&
                                                currentAccess.canAccessVehicle(
                                                  existing.id,
                                                )));
                                  if (!allowed) {
                                    setLocal(() {
                                      submitError =
                                          'Sem permissão para salvar alterações neste veículo.';
                                    });
                                    return;
                                  }

                                  setLocal(() {
                                    isSaving = true;
                                    submitError = null;
                                  });

                                  StoreResult result;
                                  try {
                                    final vehiclesRepo = sheetRef.read(
                                      vehiclesRepositoryProvider,
                                    );
                                    result = existing == null
                                        ? await vehiclesRepo.addVehicle(
                                            eventId: eventId,
                                            name: name.text.trim(),
                                            type: type,
                                            physicalCapacity:
                                                int.tryParse(physical.text) ??
                                                0,
                                            localCapacity:
                                                int.tryParse(local.text) ?? 0,
                                            stops: stops,
                                          )
                                        : await vehiclesRepo.updateVehicle(
                                            existing.copyWith(
                                              name: name.text.trim(),
                                              type: type,
                                              physicalCapacity:
                                                  int.tryParse(physical.text) ??
                                                  0,
                                              localCapacity:
                                                  int.tryParse(local.text) ?? 0,
                                              stops: stops,
                                            ),
                                            reassignStops: reassignStops,
                                          );
                                  } catch (_) {
                                    result = const StoreResult.error(
                                      'Falha inesperada ao salvar o veículo.',
                                    );
                                  }

                                  if (!result.ok) {
                                    if (ctx.mounted) {
                                      setLocal(() {
                                        isSaving = false;
                                        submitError = result.message;
                                      });
                                    }
                                    return;
                                  }

                                  sheetRef.invalidate(
                                    eventVehiclesProvider(eventId),
                                  );
                                  sheetRef.invalidate(
                                    eventAllocationsProvider(eventId),
                                  );

                                  if (ctx.mounted) {
                                    Navigator.pop(ctx);
                                  }
                                  if (context.mounted) {
                                    await showStoreMessage(
                                      context,
                                      _successFeedbackResult(
                                        result,
                                        isEdit: existing != null,
                                      ),
                                    );
                                  }
                                },
                          icon: isSaving
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                )
                              : const Icon(Icons.save_rounded, size: 18),
                          label: Text(
                            isSaving ? 'Salvando...' : 'Salvar veículo',
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            );
          },
        ),
      );
    },
  );
}
