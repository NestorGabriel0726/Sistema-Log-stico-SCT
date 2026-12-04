import '../../app/operational_ui_boundary.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config/auth_mode.dart';
import '../../core/config/backend_mode.dart';
import '../../core/formatters.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/widgets/money_cents_field.dart';
import '../../core/widgets/ui_bits.dart';
import '../../data/authorization_providers.dart';
import '../../data/providers.dart';
import '../../data/repositories/supabase_error_mapper.dart';
import '../../domain/models.dart';
import '../../domain/repositories/repositories_provider.dart';

class EventFormPage extends ConsumerStatefulWidget {
  final TransportEvent? existing;
  const EventFormPage({super.key, this.existing});

  @override
  ConsumerState<EventFormPage> createState() => _EventFormPageState();
}

class _EventFormPageState extends ConsumerState<EventFormPage> {
  late final _theme = TextEditingController(text: widget.existing?.theme ?? '');
  late EventKind _kind = widget.existing?.kind ?? EventKind.regionalConvention;
  late DateTime _start = widget.existing?.startDate ?? DateTime.now();
  late DateTime _end =
      widget.existing?.endDate ?? DateTime.now().add(const Duration(days: 2));
  late int _fareCents = widget.existing?.dailyFareCents ?? 5000;
  late final _minimumPayingAge = TextEditingController(
    text: '${widget.existing?.minimumPayingAge ?? 6}',
  );
  DateTime? _passageDl;
  DateTime? _preDl;
  DateTime? _finalDl;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _passageDl = widget.existing?.passageDeadline;
    _preDl = widget.existing?.preliminaryListDeadline;
    _finalDl = widget.existing?.finalListDeadline;
  }

  @override
  void dispose() {
    _theme.dispose();
    _minimumPayingAge.dispose();
    super.dispose();
  }

  Future<DateTime?> _pickDate(DateTime initial) {
    return showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(2020),
      lastDate: DateTime(2035),
    );
  }

  Future<void> _save() async {
    if (!OperationalUiBoundary.isCurrent(context)) return;
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final isRemote = ref.read(backendModeProvider) == BackendMode.supabase;
      final existing = widget.existing;
      final minAge = int.tryParse(_minimumPayingAge.text.trim());
      if (minAge == null || minAge < 0) {
        if ((mounted && OperationalUiBoundary.isCurrent(context))) {
          await showStoreMessage(
            context,
            const StoreResult.error(
              'Informe uma idade mínima para cobrança válida (0 ou mais).',
            ),
          );
        }
        return;
      }

      if (!isRemote) {
        final store = ref.read(localStoreProvider);
        final result = existing == null
            ? store.createEvent(
                theme: _theme.text.trim(),
                kind: _kind,
                start: _start,
                end: _end,
                dailyFareCents: _fareCents,
                minimumPayingAge: minAge,
                passageDeadline: _passageDl,
                preliminaryListDeadline: _preDl,
                finalListDeadline: _finalDl,
              )
            : store.updateEvent(
                existing.copyWith(
                  theme: _theme.text.trim(),
                  kind: _kind,
                  startDate: _start,
                  endDate: _end,
                  dailyFareCents: _fareCents,
                  minimumPayingAge: minAge,
                  passageDeadline: _passageDl,
                  preliminaryListDeadline: _preDl,
                  finalListDeadline: _finalDl,
                  clearPassageDeadline: _passageDl == null,
                  clearPreliminary: _preDl == null,
                  clearFinal: _finalDl == null,
                ),
              );
        if (!result.ok) {
          if ((mounted && OperationalUiBoundary.isCurrent(context))) await showStoreMessage(context, result);
          return;
        }
        if ((mounted && OperationalUiBoundary.isCurrent(context))) Navigator.pop(context, true);
        return;
      }

      // Modo remoto: revalidação imediata de autorização antes do envio.
      if (existing == null) {
        final createAccess = ref.read(eventCreationAccessProvider);
        if (!createAccess.isReady || !createAccess.canCreateEvent) {
          if ((mounted && OperationalUiBoundary.isCurrent(context))) {
            await showStoreMessage(
              context,
              StoreResult.error(
                createAccess.errorMessage ??
                    'Apenas administradores do ambiente podem criar eventos.',
              ),
            );
          }
          return;
        }
      } else {
        final editAccess = ref.read(eventEffectiveAccessProvider(existing.id));
        if (!editAccess.isReady || !editAccess.canManageEvent) {
          if ((mounted && OperationalUiBoundary.isCurrent(context))) {
            await showStoreMessage(
              context,
              StoreResult.error(
                editAccess.errorMessage ??
                    'Sem permissão para editar este evento.',
              ),
            );
          }
          return;
        }
      }

      final trimmedTheme = _theme.text.trim();
      if (trimmedTheme.isEmpty) {
        if ((mounted && OperationalUiBoundary.isCurrent(context))) {
          await showStoreMessage(
            context,
            const StoreResult.error('Informe o tema do evento.'),
          );
        }
        return;
      }
      if (_end.isBefore(_start)) {
        if ((mounted && OperationalUiBoundary.isCurrent(context))) {
          await showStoreMessage(
            context,
            const StoreResult.error(
              'Data de término não pode ser anterior ao início.',
            ),
          );
        }
        return;
      }

      final repo = ref.read(eventsRepositoryProvider);
      StoreResult result;
      try {
        result = existing == null
            ? await repo.createEvent(
                theme: trimmedTheme,
                kind: _kind,
                start: _start,
                end: _end,
                dailyFareCents: _fareCents,
                minimumPayingAge: minAge,
                passageDeadline: _passageDl,
                preliminaryListDeadline: _preDl,
                finalListDeadline: _finalDl,
              )
            : await repo.updateEvent(
                existing.copyWith(
                  theme: trimmedTheme,
                  kind: _kind,
                  startDate: _start,
                  endDate: _end,
                  dailyFareCents: _fareCents,
                  minimumPayingAge: minAge,
                  passageDeadline: _passageDl,
                  preliminaryListDeadline: _preDl,
                  finalListDeadline: _finalDl,
                  clearPassageDeadline: _passageDl == null,
                  clearPreliminary: _preDl == null,
                  clearFinal: _finalDl == null,
                ),
              );
      } catch (e) {
        result = mapSupabaseError(e);
      }

      if ((!mounted || !OperationalUiBoundary.isCurrent(context))) return;
      if (!result.ok) {
        await showStoreMessage(context, result);
        return;
      }

      // Atualiza providers remotos somente após confirmação da operação.
      ref.invalidate(eventsCatalogProvider);
      if (existing != null) {
        ref.invalidateOperationalEventDetail(existing.id);
        ref.invalidateOperationalEventDays(existing.id);
      } else {
        final createdId = result.message.trim();
        if (createdId.isNotEmpty) {
          ref.invalidateOperationalEventDetail(createdId);
          ref.invalidateOperationalEventDays(createdId);
        }
        if (ref.read(authModeProvider) == AuthMode.supabase) {
          try {
            await ref.read(authorizationHydrationProvider.notifier).refresh();
          } catch (_) {
            // Falha transitória de re-hidratação já coloca o notifier em erro
            // fail-closed sem reverter a criação confirmada no servidor.
          }
        }
      }

      if ((mounted && OperationalUiBoundary.isCurrent(context))) Navigator.pop(context, true);
    } finally {
      if ((mounted && OperationalUiBoundary.isCurrent(context))) setState(() => _saving = false);
    }
  }

  Widget _buildStatusScaffold({
    required bool isDark,
    required String title,
    required Widget body,
  }) {
    return Scaffold(
      backgroundColor: isDark ? AppColors.canvasDark : AppColors.canvasLight,
      appBar: AppBar(
        title: Text(title),
        backgroundColor: isDark
            ? AppColors.surfaceDark
            : AppColors.surfaceLight,
        surfaceTintColor: Colors.transparent,
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(1),
          child: Divider(
            height: 1,
            color: isDark ? AppColors.borderDark : AppColors.borderLight,
          ),
        ),
      ),
      body: Center(child: body),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final isEdit = widget.existing != null;
    final pageTitle = isEdit ? 'Editar evento' : 'Novo evento';
    final isRemote = ref.watch(backendModeProvider) == BackendMode.supabase;

    if (isRemote) {
      if (!isEdit) {
        final createAccess = ref.watch(eventCreationAccessProvider);
        if (createAccess.isLoading) {
          return _buildStatusScaffold(
            isDark: isDark,
            title: pageTitle,
            body: const CircularProgressIndicator(),
          );
        }
        if (createAccess.hasError || !createAccess.isReady) {
          return _buildStatusScaffold(
            isDark: isDark,
            title: pageTitle,
            body: EmptyState(
              icon: Icons.lock_outline,
              title: 'Permissões indisponíveis',
              subtitle:
                  createAccess.errorMessage ??
                  'Não foi possível validar suas permissões para criar eventos.',
            ),
          );
        }
        if (!createAccess.canCreateEvent) {
          return _buildStatusScaffold(
            isDark: isDark,
            title: pageTitle,
            body: const EmptyState(
              icon: Icons.lock_outline,
              title: 'Sem permissão para criar eventos',
              subtitle:
                  'Apenas administradores do ambiente podem criar novos eventos.',
            ),
          );
        }
      } else {
        final editAccess = ref.watch(
          eventEffectiveAccessProvider(widget.existing!.id),
        );
        if (editAccess.isLoading) {
          return _buildStatusScaffold(
            isDark: isDark,
            title: pageTitle,
            body: const CircularProgressIndicator(),
          );
        }
        if (editAccess.hasError || !editAccess.isReady) {
          return _buildStatusScaffold(
            isDark: isDark,
            title: pageTitle,
            body: EmptyState(
              icon: Icons.lock_outline,
              title: 'Permissões indisponíveis',
              subtitle:
                  editAccess.errorMessage ??
                  'Não foi possível validar suas permissões para editar este evento.',
            ),
          );
        }
        if (!editAccess.canManageEvent) {
          return _buildStatusScaffold(
            isDark: isDark,
            title: pageTitle,
            body: const EmptyState(
              icon: Icons.lock_outline,
              title: 'Sem permissão para editar este evento',
              subtitle:
                  'Seu nível de acesso neste evento não autoriza esta operação.',
            ),
          );
        }
      }
    }

    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        backgroundColor: isDark ? AppColors.canvasDark : AppColors.canvasLight,
        appBar: AppBar(
          title: Text(pageTitle),
          backgroundColor: isDark
              ? AppColors.surfaceDark
              : AppColors.surfaceLight,
          surfaceTintColor: Colors.transparent,
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(1),
            child: Divider(
              height: 1,
              color: isDark ? AppColors.borderDark : AppColors.borderLight,
            ),
          ),
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: AppSpacing.formMaxWidth,
            ),
            child: ListView(
              padding: const EdgeInsets.all(AppSpacing.lg),
              children: [
                // ─── Seção: Informações gerais ──────────────────────────────
                _SectionCard(
                  title: 'Informações gerais',
                  icon: Icons.info_outline_rounded,
                  children: [
                    TextField(
                      controller: _theme,
                      enabled: !_saving,
                      decoration: const InputDecoration(
                        labelText: 'Tema do evento',
                        hintText: 'Ex.: "Fortalece os fracos"',
                        prefixIcon: Icon(Icons.title_rounded, size: 20),
                      ),
                    ),
                    const SizedBox(height: AppSpacing.md),
                    DropdownButtonFormField<EventKind>(
                      key: const ValueKey('event-kind-dropdown'),
                      initialValue: _kind,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Tipo de evento',
                        prefixIcon: Icon(Icons.category_outlined, size: 20),
                      ),
                      items: EventKind.values
                          .map(
                            (k) => DropdownMenuItem(
                              value: k,
                              child: Text(
                                k.label,
                                softWrap: true,
                                overflow: TextOverflow.ellipsis,
                                maxLines: 2,
                              ),
                            ),
                          )
                          .toList(),
                      onChanged: _saving
                          ? null
                          : (v) {
                              if (v == null) return;
                              setState(() => _kind = v);
                            },
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),

                // ─── Seção: Datas ──────────────────────────────────────────
                _SectionCard(
                  title: 'Período do evento',
                  icon: Icons.calendar_month_outlined,
                  children: [
                    _DateField(
                      label: 'Data de início',
                      date: _start,
                      onPick: _saving
                          ? null
                          : () async {
                              final d = await _pickDate(_start);
                              if (!mounted || !context.mounted || !OperationalUiBoundary.isCurrent(context)) return;
                              if (d != null) setState(() => _start = d);
                            },
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    _DateField(
                      label: 'Data de término',
                      date: _end,
                      onPick: _saving
                          ? null
                          : () async {
                              final d = await _pickDate(_end);
                              if (!mounted || !context.mounted || !OperationalUiBoundary.isCurrent(context)) return;
                              if (d != null) setState(() => _end = d);
                            },
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),

                // ─── Seção: Financeiro ─────────────────────────────────────
                _SectionCard(
                  title: 'Configurações financeiras',
                  icon: Icons.payments_outlined,
                  children: [
                    MoneyCentsField(
                      valueCents: _fareCents,
                      enabled: !_saving,
                      labelText: 'Valor da diária',
                      helperText: 'Tarifa cobrada por passageiro em cada dia',
                      onChanged: (cents) => setState(() => _fareCents = cents),
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    TextField(
                      controller: _minimumPayingAge,
                      enabled: !_saving,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Idade mínima para cobrança (Colo)',
                        helperText:
                            'Colo com esta idade ou mais na data do evento '
                            'deve pagar a passagem',
                        prefixIcon: Icon(Icons.cake_outlined, size: 20),
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),

                // ─── Seção: Prazos ─────────────────────────────────────────
                _SectionCard(
                  title: 'Prazos operacionais',
                  icon: Icons.schedule_outlined,
                  children: [
                    _DeadlineField(
                      title: 'Limite para receber passagens',
                      date: _passageDl,
                      onPick: _saving
                          ? null
                          : () async {
                              final d = await _pickDate(_passageDl ?? _start);
                              if (!mounted || !context.mounted || !OperationalUiBoundary.isCurrent(context)) return;
                              setState(() => _passageDl = d);
                            },
                      onClear: _saving
                          ? null
                          : () => setState(() => _passageDl = null),
                    ),
                    const Divider(height: 1),
                    _DeadlineField(
                      title: 'Lista prévia ao Coord. de Transporte',
                      date: _preDl,
                      onPick: _saving
                          ? null
                          : () async {
                              final d = await _pickDate(_preDl ?? _start);
                              if (!mounted || !context.mounted || !OperationalUiBoundary.isCurrent(context)) return;
                              setState(() => _preDl = d);
                            },
                      onClear: _saving
                          ? null
                          : () => setState(() => _preDl = null),
                    ),
                    const Divider(height: 1),
                    _DeadlineField(
                      title: 'Lista definitiva ao Coord. de Transporte',
                      date: _finalDl,
                      onPick: _saving
                          ? null
                          : () async {
                              final d = await _pickDate(_finalDl ?? _start);
                              if (!mounted || !context.mounted || !OperationalUiBoundary.isCurrent(context)) return;
                              setState(() => _finalDl = d);
                            },
                      onClear: _saving
                          ? null
                          : () => setState(() => _finalDl = null),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.xl),

                // ─── Botão de salvar ───────────────────────────────────────
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    OutlinedButton(
                      onPressed: _saving ? null : () => Navigator.pop(context),
                      child: const Text('Cancelar'),
                    ),
                    const SizedBox(width: AppSpacing.md),
                    FilledButton.icon(
                      onPressed: _saving ? null : _save,
                      icon: _saving
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(Icons.save_rounded, size: 18),
                      label: Text(
                        isEdit ? 'Salvar alterações' : 'Criar evento',
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.xl),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Componentes internos do formulário
// ─────────────────────────────────────────────────────────────────────────────

class _SectionCard extends StatelessWidget {
  final String title;
  final IconData icon;
  final List<Widget> children;

  const _SectionCard({
    required this.title,
    required this.icon,
    required this.children,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      decoration: BoxDecoration(
        color: isDark ? AppColors.surfaceDark : AppColors.surfaceLight,
        borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
        border: Border.all(
          color: isDark ? AppColors.borderDark : AppColors.borderLight,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              AppSpacing.md,
              AppSpacing.md,
              AppSpacing.sm,
            ),
            child: Row(
              children: [
                Icon(icon, size: 18, color: AppColors.brand),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    title,
                    style: Theme.of(
                      context,
                    ).textTheme.titleSmall?.copyWith(color: AppColors.brand),
                    softWrap: true,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
          Divider(
            height: 1,
            color: isDark ? AppColors.borderDark : AppColors.borderLight,
          ),
          Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: children,
            ),
          ),
        ],
      ),
    );
  }
}

class _DateField extends StatelessWidget {
  final String label;
  final DateTime date;
  final VoidCallback? onPick;

  const _DateField({
    required this.label,
    required this.date,
    required this.onPick,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return InkWell(
      onTap: onPick,
      borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.md,
        ),
        decoration: BoxDecoration(
          color: isDark ? AppColors.surfaceElevatedDark : AppColors.canvasLight,
          borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
          border: Border.all(
            color: isDark ? AppColors.borderDark : AppColors.borderLight,
          ),
        ),
        child: Row(
          children: [
            const Icon(
              Icons.calendar_today_outlined,
              size: 18,
              color: AppColors.brand,
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  Text(
                    AppFormatters.date(date),
                    style: Theme.of(context).textTheme.bodyMedium,
                  ),
                ],
              ),
            ),
            const Icon(Icons.chevron_right, size: 18, color: AppColors.brand),
          ],
        ),
      ),
    );
  }
}

class _DeadlineField extends StatelessWidget {
  final String title;
  final DateTime? date;
  final VoidCallback? onPick;
  final VoidCallback? onClear;

  const _DeadlineField({
    required this.title,
    required this.date,
    required this.onPick,
    required this.onClear,
  });

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final isSet = date != null;
    final now = DateTime.now();
    final isLate = isSet && now.isAfter(date!);

    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
      leading: Icon(
        isLate ? Icons.warning_amber_rounded : Icons.event_available_outlined,
        size: 18,
        color: isLate ? AppColors.warning : cs.onSurfaceVariant,
      ),
      title: Text(title, style: Theme.of(context).textTheme.bodyMedium),
      subtitle: Text(
        isSet ? AppFormatters.date(date!) : 'Não definido',
        style: Theme.of(context).textTheme.bodySmall?.copyWith(
          color: isLate
              ? AppColors.warning
              : (isSet ? AppColors.brand : cs.onSurfaceVariant),
          fontWeight: isSet ? FontWeight.w600 : FontWeight.w400,
        ),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (isSet)
            IconButton(
              onPressed: onClear,
              icon: const Icon(Icons.clear, size: 16),
              tooltip: 'Remover prazo',
              color: cs.onSurfaceVariant,
              constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
              padding: EdgeInsets.zero,
            ),
          IconButton(
            onPressed: onPick,
            icon: const Icon(Icons.edit_calendar_outlined, size: 16),
            tooltip: 'Definir prazo',
            color: AppColors.brand,
            constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
            padding: EdgeInsets.zero,
          ),
        ],
      ),
    );
  }
}
