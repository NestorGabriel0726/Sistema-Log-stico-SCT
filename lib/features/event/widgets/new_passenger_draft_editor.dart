import 'package:flutter/material.dart';

import '../../../core/formatters.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../domain/models.dart';
import '../operational_typography.dart';

/// Estado editável de um passageiro ainda não persistido (rascunho).
class NewPassengerDraftControllers {
  final name = TextEditingController();
  final document = TextEditingController();
  final responsible = TextEditingController();
  String? documentType = 'CPF';
  DateTime? birthDate;
  PassengerCategory category = PassengerCategory.adult;
  String? responsiblePassengerId;
  final Set<String> dayIds = {};
  bool wantsBirthDate = false;

  void dispose() {
    name.dispose();
    document.dispose();
    responsible.dispose();
  }

  PassengerDraft toDraft() {
    final isColo = category == PassengerCategory.colo;
    return PassengerDraft(
      name: name.text.trim(),
      documentType: documentType,
      documentNumber: document.text.trim().isEmpty
          ? null
          : document.text.trim(),
      birthDate: birthDate,
      category: category,
      responsibleName: isColo
          ? null
          : responsible.text.trim().isEmpty
          ? null
          : responsible.text.trim(),
      responsiblePassengerId: isColo ? responsiblePassengerId : null,
      dayIds: dayIds.toList(),
    );
  }
}

/// Formulário inline do novo passageiro no registro de pagamento (Etapa 2.8).
class NewPassengerDraftEditor extends StatelessWidget {
  final NewPassengerDraftControllers draft;
  final TransportEvent event;
  final List<EventDay> eventDays;
  final List<Passenger> responsibleCandidates;
  final bool enabled;
  final VoidCallback onChanged;

  const NewPassengerDraftEditor({
    super.key,
    required this.draft,
    required this.event,
    required this.eventDays,
    this.responsibleCandidates = const [],
    required this.onChanged,
    this.enabled = true,
  });

  List<Passenger> _eligibleColoResponsibles() {
    return responsibleCandidates.where((p) {
      if (p.category == PassengerCategory.colo) return false;
      if (draft.dayIds.isEmpty) return true;
      return draft.dayIds.every(p.dayIds.contains);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final cs = theme.colorScheme;
    final singleDay = eventDays.length == 1;
    final isMinor = draft.category == PassengerCategory.minor;
    final isColo = draft.category == PassengerCategory.colo;
    final showBirthDate =
        isMinor || isColo || draft.birthDate != null || draft.wantsBirthDate;

    return Container(
      key: const ValueKey('new-passenger-draft-editor'),
      padding: const EdgeInsets.all(AppSpacing.md),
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
          Text(
            'Novo passageiro',
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          TextField(
            controller: draft.name,
            enabled: enabled,
            decoration: const InputDecoration(
              labelText: 'Nome completo',
              prefixIcon: Icon(Icons.person_outline, size: 20),
            ),
            onChanged: (_) => onChanged(),
          ),
          const SizedBox(height: AppSpacing.sm),
          DropdownButtonFormField<PassengerCategory>(
            // ignore: deprecated_member_use
            value: draft.category,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Categoria',
              prefixIcon: Icon(Icons.category_outlined, size: 20),
            ),
            items: PassengerCategory.values
                .map((c) => DropdownMenuItem(value: c, child: Text(c.label)))
                .toList(),
            onChanged: !enabled
                ? null
                : (v) {
                    final wasColo = draft.category == PassengerCategory.colo;
                    draft.category = v ?? draft.category;
                    if (draft.category == PassengerCategory.colo) {
                      draft.wantsBirthDate = true;
                      draft.responsible.clear();
                    } else if (wasColo) {
                      draft.responsiblePassengerId = null;
                    }
                    onChanged();
                  },
          ),
          const SizedBox(height: AppSpacing.sm),
          Row(
            children: [
              Expanded(
                flex: 2,
                child: DropdownButtonFormField<String>(
                  // ignore: deprecated_member_use
                  value: draft.documentType,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Tipo Doc.'),
                  items: const ['CPF', 'RG', 'Certidão', 'Outro']
                      .map((e) => DropdownMenuItem(value: e, child: Text(e)))
                      .toList(),
                  onChanged: !enabled
                      ? null
                      : (v) {
                          draft.documentType = v;
                          onChanged();
                        },
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                flex: 3,
                child: TextField(
                  controller: draft.document,
                  enabled: enabled,
                  inputFormatters: [
                    DocumentInputFormatter(documentType: draft.documentType),
                  ],
                  decoration: InputDecoration(
                    labelText: isColo
                        ? 'Número (obrigatório)'
                        : 'Número (pode ficar pendente)',
                  ),
                  onChanged: (_) => onChanged(),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          if (!showBirthDate)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                icon: const Icon(Icons.cake_outlined, size: 16),
                label: const Text('Informar data de nascimento (opcional)'),
                onPressed: !enabled
                    ? null
                    : () {
                        draft.wantsBirthDate = true;
                        onChanged();
                      },
              ),
            )
          else
            Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
                onTap: !enabled
                    ? null
                    : () async {
                        final picked = await showDatePicker(
                          context: context,
                          initialDate: draft.birthDate ?? DateTime(2018),
                          firstDate: DateTime(1920),
                          lastDate: DateTime.now(),
                        );
                        if (picked != null) {
                          draft.birthDate = picked;
                          onChanged();
                        }
                      },
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md,
                    vertical: AppSpacing.sm,
                  ),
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
                        Icons.cake_outlined,
                        color: AppColors.primary,
                        size: 20,
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              isColo
                                  ? 'Data de Nascimento (obrigatório)'
                                  : 'Data de Nascimento',
                              style: OperationalTypography.primaryInfo(
                                theme.textTheme,
                              ),
                            ),
                            Text(
                              draft.birthDate == null
                                  ? 'Toque para informar data de nascimento'
                                  : AppFormatters.date(draft.birthDate!),
                              style: draft.birthDate == null
                                  ? OperationalTypography.formHint(
                                      theme.textTheme,
                                      cs,
                                    )
                                  : OperationalTypography.content(
                                      theme.textTheme,
                                      color: cs.onSurface,
                                    ),
                            ),
                          ],
                        ),
                      ),
                      if (draft.birthDate != null && !isMinor && !isColo)
                        IconButton(
                          icon: const Icon(Icons.close, size: 16),
                          tooltip: 'Remover data',
                          onPressed: !enabled
                              ? null
                              : () {
                                  draft.birthDate = null;
                                  draft.wantsBirthDate = false;
                                  onChanged();
                                },
                        )
                      else if (!isColo || draft.birthDate == null)
                        const Icon(Icons.calendar_today_outlined, size: 18),
                    ],
                  ),
                ),
              ),
            ),
          Builder(
            builder: (context) {
              final warning = PassengerDomain.coloFareChargeWarning(
                category: draft.category,
                birthDate: draft.birthDate,
                eventDate: PassengerDomain.eventReferenceDate(event),
                minimumPayingAge: event.minimumPayingAge,
              );
              if (warning == null) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(top: AppSpacing.sm),
                child: Text(
                  key: const ValueKey('new-passenger-colo-charge-warning'),
                  warning,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: AppColors.danger,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              );
            },
          ),
          if (isColo) ...[
            const SizedBox(height: AppSpacing.sm),
            Builder(
              builder: (context) {
                final eligible = _eligibleColoResponsibles();
                if (eligible.isEmpty) {
                  return Text(
                    'Não há passageiro pagante nesta passagem com os dias '
                    'necessários para servir de responsável. Inclua o responsável '
                    'antes ou ajuste os dias do Colo.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: AppColors.warning,
                    ),
                  );
                }
                return DropdownButtonFormField<String>(
                  // ignore: deprecated_member_use
                  value:
                      eligible.any((p) => p.id == draft.responsiblePassengerId)
                      ? draft.responsiblePassengerId
                      : null,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Responsável (obrigatório)',
                    prefixIcon: Icon(
                      Icons.supervisor_account_outlined,
                      size: 20,
                    ),
                  ),
                  items: eligible
                      .map(
                        (p) =>
                            DropdownMenuItem(value: p.id, child: Text(p.name)),
                      )
                      .toList(),
                  onChanged: !enabled
                      ? null
                      : (v) {
                          draft.responsiblePassengerId = v;
                          onChanged();
                        },
                );
              },
            ),
          ],
          if (draft.category == PassengerCategory.minor ||
              draft.category == PassengerCategory.student) ...[
            const SizedBox(height: AppSpacing.sm),
            TextField(
              controller: draft.responsible,
              enabled: enabled,
              decoration: const InputDecoration(
                labelText: 'Responsável',
                prefixIcon: Icon(Icons.supervisor_account_outlined, size: 20),
              ),
              onChanged: (_) => onChanged(),
            ),
          ],
          const SizedBox(height: AppSpacing.sm),
          Text(
            singleDay ? 'Dia da viagem' : 'Dias de viagem',
            style: theme.textTheme.labelMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          if (singleDay)
            InputChip(
              key: const ValueKey('new-passenger-single-day-chip'),
              avatar: const Icon(Icons.event_available, size: 16),
              label: Text(
                eventDays.single.label.isNotEmpty
                    ? eventDays.single.label
                    : AppFormatters.date(eventDays.single.date),
              ),
              onPressed: null,
            )
          else
            Wrap(
              spacing: 8,
              children: eventDays
                  .map(
                    (day) => FilterChip(
                      label: Text(
                        day.label.isNotEmpty
                            ? day.label
                            : AppFormatters.date(day.date),
                      ),
                      selected: draft.dayIds.contains(day.id),
                      onSelected: !enabled
                          ? null
                          : (sel) {
                              if (sel) {
                                draft.dayIds.add(day.id);
                              } else {
                                draft.dayIds.remove(day.id);
                              }
                              onChanged();
                            },
                    ),
                  )
                  .toList(),
            ),
        ],
      ),
    );
  }
}
