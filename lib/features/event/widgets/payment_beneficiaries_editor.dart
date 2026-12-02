import 'package:flutter/material.dart';

import '../../../core/formatters.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/money_cents_field.dart';
import '../../../domain/models.dart';

/// Passageiro candidato a receber indicação de valor neste pagamento
/// (já cadastrado na passagem ou rascunho na criação).
class PaymentBeneficiaryCandidate {
  /// `passengerId` estável ou `draft:<index>` na criação.
  final String ref;
  final String name;
  final List<String> selectableDayIds;
  final bool isPayingPassenger;

  const PaymentBeneficiaryCandidate({
    required this.ref,
    required this.name,
    required this.selectableDayIds,
    this.isPayingPassenger = true,
  });

  bool get isDraft => ref.startsWith('draft:');

  int? get draftIndex =>
      isDraft ? int.tryParse(ref.substring('draft:'.length)) : null;
}

/// Estado de uma célula passageiro/dia selecionada.
class PaymentCellSelection {
  final String passengerRef;
  final String dayId;
  final int amountCents;

  const PaymentCellSelection({
    required this.passengerRef,
    required this.dayId,
    required this.amountCents,
  });
}

/// Motivo de invalidade de um valor digitado na distribuição.
enum PaymentCellLimitKind {
  /// Ultrapassa o saldo pendente da célula (passageiro/dia).
  cellDue,

  /// Ultrapassa o restante disponível do recebimento atual.
  remainingReceipt,
}

/// Resultado da validação de um valor informado (sem alterar o digitado).
@immutable
class PaymentCellValidation {
  final bool isValid;
  final PaymentCellLimitKind? limitKind;
  final int maxAllowedCents;
  final String? message;

  const PaymentCellValidation._({
    required this.isValid,
    this.limitKind,
    required this.maxAllowedCents,
    this.message,
  });

  factory PaymentCellValidation.valid({required int maxAllowedCents}) {
    return PaymentCellValidation._(
      isValid: true,
      maxAllowedCents: maxAllowedCents < 0 ? 0 : maxAllowedCents,
    );
  }

  factory PaymentCellValidation.invalid({
    required PaymentCellLimitKind kind,
    required int maxAllowedCents,
  }) {
    final max = maxAllowedCents < 0 ? 0 : maxAllowedCents;
    final message = switch (kind) {
      PaymentCellLimitKind.cellDue =>
        'O valor informado ultrapassa o saldo pendente deste passageiro '
            'neste dia. Máximo: ${AppFormatters.cents(max)}.',
      PaymentCellLimitKind.remainingReceipt =>
        'O valor informado ultrapassa o restante disponível do recebimento. '
            'Máximo: ${AppFormatters.cents(max)}.',
    };
    return PaymentCellValidation._(
      isValid: false,
      limitKind: kind,
      maxAllowedCents: max,
      message: message,
    );
  }
}

/// Valida um valor bruto digitado contra saldo da célula e restante do
/// recebimento. Não altera o valor — apenas classifica.
PaymentCellValidation validatePaymentCellAmount({
  required int amountCents,
  required int cellDueCents,
  required int remainingReceiptCents,
}) {
  final amount = amountCents < 0 ? 0 : amountCents;
  final due = cellDueCents < 0 ? 0 : cellDueCents;
  final remaining = remainingReceiptCents < 0 ? 0 : remainingReceiptCents;
  final effectiveMax = due < remaining ? due : remaining;

  if (amount > due) {
    return PaymentCellValidation.invalid(
      kind: PaymentCellLimitKind.cellDue,
      maxAllowedCents: due,
    );
  }
  if (amount > remaining) {
    return PaymentCellValidation.invalid(
      kind: PaymentCellLimitKind.remainingReceipt,
      maxAllowedCents: remaining,
    );
  }
  return PaymentCellValidation.valid(maxAllowedCents: effectiveMax);
}

class _PassengerPaymentSlot {
  String? passengerRef;
}

/// Editor para indicar, por passageiro e dia, quanto deste pagamento se aplica.
///
/// Experiência em slots: o usuário escolhe um passageiro por vez e pode
/// adicionar outros com “+ Adicionar outro passageiro”. Um único recebimento
/// permanece; as destinações são explícitas por passageiro/dia.
class PaymentBeneficiariesEditor extends StatefulWidget {
  final List<PaymentBeneficiaryCandidate> candidates;
  final List<EventDay> eventDays;
  final int paymentAmountCents;
  final Map<String, int> alreadyAllocatedByKey;
  final Map<String, int> suggestedDueByKey;
  final ValueChanged<List<PaymentCellSelection>> onChanged;

  /// `true` quando todas as células selecionadas estão dentro dos limites.
  final ValueChanged<bool>? onValidityChanged;
  final bool enabled;

  const PaymentBeneficiariesEditor({
    super.key,
    required this.candidates,
    required this.eventDays,
    required this.paymentAmountCents,
    required this.alreadyAllocatedByKey,
    required this.suggestedDueByKey,
    required this.onChanged,
    this.onValidityChanged,
    this.enabled = true,
  });

  static String cellKey(String passengerRef, String dayId) =>
      '$passengerRef|$dayId';

  @override
  State<PaymentBeneficiariesEditor> createState() =>
      _PaymentBeneficiariesEditorState();
}

class _PaymentBeneficiariesEditorState
    extends State<PaymentBeneficiariesEditor> {
  final List<_PassengerPaymentSlot> _slots = [_PassengerPaymentSlot()];
  final Set<String> _selected = {};
  final Map<String, int> _amountCents = {};
  bool? _lastEmittedValidity;
  List<PaymentCellSelection> _lastEmittedSelections = const [];

  @override
  void initState() {
    super.initState();
    // Pré-seleciona o primeiro candidato para exibir dias imediatamente.
    if (widget.candidates.isNotEmpty) {
      _slots.first.passengerRef = widget.candidates.first.ref;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _emit();
    });
  }

  void _ensureAmount(String key) {
    _amountCents.putIfAbsent(key, () => 0);
  }

  int _sumExcept(String excludeKey) {
    var sum = 0;
    for (final key in _selected) {
      if (key == excludeKey) continue;
      sum += _amountCents[key] ?? 0;
    }
    return sum;
  }

  int _remainingFor(String key) {
    final remaining = widget.paymentAmountCents - _sumExcept(key);
    return remaining < 0 ? 0 : remaining;
  }

  int _cellDueFor(String passengerRef, String dayId) {
    return widget.suggestedDueByKey[PaymentAllocationTotals.key(
          passengerRef,
          dayId,
        )] ??
        0;
  }

  PaymentCellValidation _validationForKey(String key) {
    final parts = key.split('|');
    if (parts.length != 2) {
      return PaymentCellValidation.valid(maxAllowedCents: 0);
    }
    final amount = _amountCents[key] ?? 0;
    final due = _cellDueFor(parts[0], parts[1]);
    return validatePaymentCellAmount(
      amountCents: amount,
      cellDueCents: due,
      remainingReceiptCents: _remainingFor(key),
    );
  }

  bool get _allSelectedValid {
    for (final key in _selected) {
      if (!_validationForKey(key).isValid) return false;
    }
    return true;
  }

  bool _sameSelections(
    List<PaymentCellSelection> a,
    List<PaymentCellSelection> b,
  ) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i].passengerRef != b[i].passengerRef ||
          a[i].dayId != b[i].dayId ||
          a[i].amountCents != b[i].amountCents) {
        return false;
      }
    }
    return true;
  }

  bool _sameIntMap(Map<String, int> a, Map<String, int> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (final e in a.entries) {
      if (b[e.key] != e.value) return false;
    }
    return true;
  }

  void _emit() {
    final out = <PaymentCellSelection>[];
    for (final key in _selected) {
      final parts = key.split('|');
      if (parts.length != 2) continue;
      out.add(
        PaymentCellSelection(
          passengerRef: parts[0],
          dayId: parts[1],
          amountCents: _amountCents[key] ?? 0,
        ),
      );
    }
    if (!_sameSelections(_lastEmittedSelections, out)) {
      _lastEmittedSelections = out;
      widget.onChanged(out);
    }
    final valid = _allSelectedValid;
    if (_lastEmittedValidity != valid) {
      _lastEmittedValidity = valid;
      widget.onValidityChanged?.call(valid);
    }
  }

  void _clearPassengerSelections(String passengerRef) {
    final keys = _selected
        .where((k) => k.startsWith('$passengerRef|'))
        .toList(growable: false);
    for (final key in keys) {
      _selected.remove(key);
      _amountCents.remove(key);
    }
  }

  void _setSlotPassenger(int slotIndex, String? ref) {
    if (!widget.enabled) return;
    setState(() {
      final slot = _slots[slotIndex];
      final previous = slot.passengerRef;
      if (previous != null && previous != ref) {
        _clearPassengerSelections(previous);
      }
      slot.passengerRef = ref;
    });
    _emit();
  }

  void _addSlot() {
    if (!widget.enabled) return;
    if (_availableCandidates(excludingSlot: -1).isEmpty) return;
    setState(() => _slots.add(_PassengerPaymentSlot()));
  }

  void _removeSlot(int index) {
    if (!widget.enabled) return;
    if (_slots.length <= 1) {
      final ref = _slots.first.passengerRef;
      setState(() {
        if (ref != null) _clearPassengerSelections(ref);
        _slots.first.passengerRef = null;
      });
      _emit();
      return;
    }
    setState(() {
      final removed = _slots.removeAt(index);
      if (removed.passengerRef != null) {
        _clearPassengerSelections(removed.passengerRef!);
      }
    });
    _emit();
  }

  List<PaymentBeneficiaryCandidate> _availableCandidates({
    required int excludingSlot,
  }) {
    final used = <String>{};
    for (var i = 0; i < _slots.length; i++) {
      if (i == excludingSlot) continue;
      final ref = _slots[i].passengerRef;
      if (ref != null) used.add(ref);
    }
    return widget.candidates.where((c) => !used.contains(c.ref)).toList();
  }

  PaymentBeneficiaryCandidate? _candidateByRef(String? ref) {
    if (ref == null) return null;
    for (final c in widget.candidates) {
      if (c.ref == ref) return c;
    }
    return null;
  }

  void _toggleCell({
    required PaymentBeneficiaryCandidate candidate,
    required EventDay day,
  }) {
    if (!widget.enabled) return;
    final key = PaymentBeneficiariesEditor.cellKey(candidate.ref, day.id);
    final allocated =
        widget.alreadyAllocatedByKey[PaymentAllocationTotals.key(
          candidate.ref,
          day.id,
        )] ??
        0;
    final suggested =
        widget.suggestedDueByKey[PaymentAllocationTotals.key(
          candidate.ref,
          day.id,
        )] ??
        0;
    final fullyPaid =
        suggested <= 0 && allocated > 0 && candidate.isPayingPassenger;

    setState(() {
      if (_selected.contains(key)) {
        _selected.remove(key);
      } else if (fullyPaid) {
        return;
      } else {
        _selected.add(key);
        _ensureAmount(key);
        _amountCents[key] = 0;
      }
    });
    _emit();
  }

  int get _allocatedSum {
    var sum = 0;
    for (final key in _selected) {
      sum += _amountCents[key] ?? 0;
    }
    return sum;
  }

  @override
  void didUpdateWidget(covariant PaymentBeneficiariesEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    final amountChanged =
        oldWidget.paymentAmountCents != widget.paymentAmountCents;
    final dueChanged = !_sameIntMap(
      oldWidget.suggestedDueByKey,
      widget.suggestedDueByKey,
    );
    final candidateRefs = widget.candidates.map((c) => c.ref).toSet();
    var pruned = false;
    for (final slot in _slots) {
      final ref = slot.passengerRef;
      if (ref != null && !candidateRefs.contains(ref)) {
        _clearPassengerSelections(ref);
        slot.passengerRef = null;
        pruned = true;
      }
    }
    if (amountChanged || dueChanged || pruned) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() {});
        _emit();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final cs = theme.colorScheme;
    final singleDay = widget.eventDays.length == 1;
    final destined = _allocatedSum;
    final excess = destined - widget.paymentAmountCents;
    final unallocated = widget.paymentAmountCents - destined;
    final hasInvalid = !_allSelectedValid;
    final canAddMore = _availableCandidates(excludingSlot: -1).isNotEmpty;

    if (widget.candidates.isEmpty) {
      return Text(
        'Inclua passageiros na passagem para indicar para quem é este valor.',
        style: theme.textTheme.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Para quem é este valor?',
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          singleDay
              ? 'Selecione o passageiro e informe quanto deste recebimento '
                    'se aplica a ele. Use “+ Adicionar outro passageiro” '
                    'para incluir mais destinações no mesmo pagamento.'
              : 'Selecione o passageiro, os dias e o valor destinado a cada '
                    'combinação. Um único recebimento pode contemplar vários '
                    'passageiros.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: cs.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        for (var i = 0; i < _slots.length; i++) ...[
          _buildSlot(
            theme: theme,
            isDark: isDark,
            cs: cs,
            slotIndex: i,
            singleDay: singleDay,
          ),
        ],
        if (canAddMore) ...[
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const ValueKey('add-payment-passenger-slot'),
              onPressed: widget.enabled ? _addSlot : null,
              icon: const Icon(Icons.person_add_outlined, size: 18),
              label: const Text('+ Adicionar outro passageiro'),
            ),
          ),
        ],
        const SizedBox(height: AppSpacing.sm),
        Container(
          key: const ValueKey('beneficiaries-total-banner'),
          width: double.infinity,
          padding: const EdgeInsets.all(AppSpacing.sm),
          decoration: BoxDecoration(
            color: excess > 0 || hasInvalid
                ? AppColors.danger.withValues(alpha: 0.08)
                : unallocated > 0
                ? AppColors.warning.withValues(alpha: 0.12)
                : AppColors.success.withValues(alpha: 0.08),
            borderRadius: BorderRadius.circular(AppSpacing.radiusSm),
            border: Border.all(
              color: excess > 0 || hasInvalid
                  ? AppColors.danger.withValues(alpha: 0.35)
                  : unallocated > 0
                  ? AppColors.warning.withValues(alpha: 0.35)
                  : AppColors.success.withValues(alpha: 0.35),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Recebido: ${AppFormatters.cents(widget.paymentAmountCents)}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: cs.onSurfaceVariant,
                ),
              ),
              Text(
                'Total indicado para passageiros: ${AppFormatters.cents(destined)}',
                key: const ValueKey('beneficiaries-total-destined'),
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (excess > 0)
                Text(
                  'Os valores destinados ultrapassam o recebimento em '
                  '${AppFormatters.cents(excess)}.',
                  key: const ValueKey('beneficiaries-total-excess'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: AppColors.danger,
                    fontWeight: FontWeight.w600,
                  ),
                )
              else if (hasInvalid)
                Text(
                  'Há valores destinados acima do permitido. '
                  'Corrija os campos marcados para continuar.',
                  key: const ValueKey('beneficiaries-total-invalid'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: AppColors.danger,
                    fontWeight: FontWeight.w600,
                  ),
                )
              else if (unallocated > 0)
                Text(
                  'Valor ainda sem indicação de passageiro: '
                  '${AppFormatters.cents(unallocated)}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: AppColors.warning,
                  ),
                )
              else
                Text(
                  'Todo o valor recebido foi indicado para passageiros',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: AppColors.success,
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildSlot({
    required ThemeData theme,
    required bool isDark,
    required ColorScheme cs,
    required int slotIndex,
    required bool singleDay,
  }) {
    final slot = _slots[slotIndex];
    final selected = _candidateByRef(slot.passengerRef);
    // excludingSlot libera o passageiro do próprio slot; não reinserir
    // `selected` (valores duplicados quebram o DropdownButtonFormField).
    final options = _availableCandidates(excludingSlot: slotIndex)
      ..sort((a, b) => a.name.compareTo(b.name));

    return Container(
      key: ValueKey('payment-passenger-slot-$slotIndex'),
      margin: const EdgeInsets.only(bottom: AppSpacing.sm),
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: isDark ? AppColors.surfaceDark : AppColors.surfaceLight,
        borderRadius: BorderRadius.circular(AppSpacing.radiusMd),
        border: Border.all(
          color: isDark ? AppColors.borderDark : AppColors.borderLight,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: DropdownButtonFormField<String>(
                  key: ValueKey('payment-passenger-dropdown-$slotIndex'),
                  initialValue: slot.passengerRef,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: 'Passageiro ${slotIndex + 1}',
                    prefixIcon: const Icon(Icons.person_outline, size: 20),
                  ),
                  items: [
                    for (final c in options)
                      DropdownMenuItem(
                        value: c.ref,
                        child: Text(c.name, overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: widget.enabled
                      ? (v) => _setSlotPassenger(slotIndex, v)
                      : null,
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              IconButton(
                key: ValueKey('remove-payment-passenger-slot-$slotIndex'),
                tooltip: 'Remover seleção',
                onPressed: widget.enabled ? () => _removeSlot(slotIndex) : null,
                icon: const Icon(Icons.close),
              ),
            ],
          ),
          if (selected != null) ...[
            if (!selected.isPayingPassenger)
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.xs),
                child: Text(
                  'Colo isento — nada a receber (R\$ 0,00)',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: AppColors.success,
                  ),
                ),
              ),
            const SizedBox(height: AppSpacing.xs),
            ..._buildDayRows(
              theme: theme,
              cs: cs,
              candidate: selected,
              singleDay: singleDay,
            ),
          ],
        ],
      ),
    );
  }

  List<Widget> _buildDayRows({
    required ThemeData theme,
    required ColorScheme cs,
    required PaymentBeneficiaryCandidate candidate,
    required bool singleDay,
  }) {
    final days = widget.eventDays
        .where((d) => candidate.selectableDayIds.contains(d.id))
        .toList();
    if (days.isEmpty) {
      return [
        Text(
          '${candidate.name}: sem dias selecionados na passagem.',
          style: theme.textTheme.bodySmall?.copyWith(color: AppColors.warning),
        ),
      ];
    }

    return [
      for (final day in days)
        Builder(
          builder: (context) {
            final key = PaymentBeneficiariesEditor.cellKey(
              candidate.ref,
              day.id,
            );
            final allocated =
                widget.alreadyAllocatedByKey[PaymentAllocationTotals.key(
                  candidate.ref,
                  day.id,
                )] ??
                0;
            final due =
                widget.suggestedDueByKey[PaymentAllocationTotals.key(
                  candidate.ref,
                  day.id,
                )] ??
                0;
            final selected = _selected.contains(key);
            final fullyPaid = due <= 0 && allocated > 0;
            final remaining = selected ? _remainingFor(key) : 0;
            final validation = selected
                ? _validationForKey(key)
                : PaymentCellValidation.valid(maxAllowedCents: due);
            final amount = _amountCents[key] ?? 0;

            return Padding(
              padding: const EdgeInsets.only(top: AppSpacing.xs),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  FilterChip(
                    selected: selected,
                    label: Text(
                      singleDay
                          ? (selected
                                ? 'Incluído neste pagamento'
                                : 'Incluir neste pagamento')
                          : '${AppFormatters.date(day.date)}'
                                '${day.label.isNotEmpty ? ' · ${day.label}' : ''}',
                    ),
                    onSelected: !widget.enabled || fullyPaid
                        ? null
                        : (_) => _toggleCell(candidate: candidate, day: day),
                  ),
                  if (allocated > 0 || due > 0)
                    Padding(
                      padding: const EdgeInsets.only(top: 2, left: 4),
                      child: Text(
                        fullyPaid
                            ? 'Já pago (${AppFormatters.cents(allocated)})'
                            : 'Já recebido neste dia: ${AppFormatters.cents(allocated)} · '
                                  'saldo pendente da célula: ${AppFormatters.cents(due)}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: fullyPaid
                              ? AppColors.success
                              : cs.onSurfaceVariant,
                        ),
                      ),
                    ),
                  if (selected) ...[
                    const SizedBox(height: AppSpacing.xs),
                    MoneyCentsField(
                      key: ValueKey('beneficiary-money-$key'),
                      textFieldKey: ValueKey('money-cents-field-$key'),
                      valueCents: amount,
                      enabled: widget.enabled,
                      labelText: singleDay
                          ? 'Valor destinado a este passageiro'
                          : 'Valor destinado neste dia — ${AppFormatters.date(day.date)}',
                      helperText:
                          'Disponível do recebimento: ${AppFormatters.cents(remaining)}'
                          '${due > 0 ? ' · Saldo da célula: ${AppFormatters.cents(due)}' : ''}',
                      errorText: validation.message,
                      onChanged: (cents) {
                        setState(
                          () => _amountCents[key] = cents < 0 ? 0 : cents,
                        );
                        _emit();
                      },
                    ),
                  ],
                ],
              ),
            );
          },
        ),
    ];
  }
}

/// Converte seleções da UI em specs de gravação.
/// Células com valor zero não geram alocações artificiais.
List<PaymentAllocationSpec> specsFromSelections(
  List<PaymentCellSelection> selections,
) {
  return selections.where((s) => s.amountCents > 0).map((s) {
    final draft = s.passengerRef.startsWith('draft:')
        ? int.tryParse(s.passengerRef.substring('draft:'.length))
        : null;
    return PaymentAllocationSpec(
      passengerDraftIndex: draft,
      passengerId: draft == null ? s.passengerRef : null,
      dayId: s.dayId,
      amountCents: s.amountCents,
    );
  }).toList();
}

/// Specs apenas para células válidas (saldo e restante do recebimento).
/// Valores inválidos digitados na UI não viram destinação gravável.
List<PaymentAllocationSpec> validSpecsFromSelections({
  required List<PaymentCellSelection> selections,
  required int paymentAmountCents,
  required Map<String, int> suggestedDueByKey,
}) {
  final out = <PaymentAllocationSpec>[];
  var used = 0;
  for (final s in selections) {
    if (s.amountCents <= 0) continue;
    final due =
        suggestedDueByKey[PaymentAllocationTotals.key(
          s.passengerRef,
          s.dayId,
        )] ??
        0;
    final remaining = paymentAmountCents - used;
    final validation = validatePaymentCellAmount(
      amountCents: s.amountCents,
      cellDueCents: due,
      remainingReceiptCents: remaining < 0 ? 0 : remaining,
    );
    if (!validation.isValid) continue;
    out.addAll(specsFromSelections([s]));
    used += s.amountCents;
  }
  return out;
}
