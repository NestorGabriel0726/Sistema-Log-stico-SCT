import '../../app/operational_ui_boundary.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config/backend_mode.dart';
import '../../core/formatters.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/utils/passage_financial_calculator.dart';
import '../../core/utils/payment_destination_planner.dart';
import '../../core/widgets/money_cents_field.dart';
import '../../core/widgets/ui_bits.dart';
import '../../data/authorization_providers.dart';
import '../../domain/models.dart';
import '../../domain/repositories/passages_repository.dart';
import '../../domain/repositories/repositories_provider.dart';
import 'widgets/civil_date_field.dart';
import 'widgets/passage_financial_summary.dart';
import 'widgets/payment_beneficiaries_editor.dart';
import 'widgets/payment_destination_banner.dart';
import 'widgets/remote_payment_attachments.dart';

/// Financial consultation and writes using only remote repositories.
class RemotePaymentPage extends ConsumerStatefulWidget {
  const RemotePaymentPage({super.key, required this.eventId, required this.passageId});
  final String eventId;
  final String passageId;

  @override
  ConsumerState<RemotePaymentPage> createState() => _RemotePaymentPageState();
}

class _RemotePaymentPageState extends ConsumerState<RemotePaymentPage> {
  final _payer = TextEditingController();
  final _notes = TextEditingController();
  CivilDate _date = CivilDate.fromLocalDateTime(DateTime.now());
  PaymentMethod _method = PaymentMethod.pix;
  int _amount = 0;
  bool _busy = false;
  bool _mutating = false;
  bool _valid = true;
  bool _initialized = false;
  int _editorRevision = 0;
  List<PaymentCellSelection> _selection = const [];

  @override
  void dispose() {
    _payer.dispose();
    _notes.dispose();
    super.dispose();
  }

  bool get _mayWrite =>
      mounted && OperationalUiBoundary.isCurrent(context) &&
      ref.read(backendModeProvider) == BackendMode.supabase &&
      ref.read(eventEffectiveAccessProvider(widget.eventId)).canManagePayments;

  void _refresh() {
    ref.invalidate(eventPassagesProvider(widget.eventId));
    ref.invalidate(eventPassengersProvider(widget.eventId));
    ref.invalidate(eventDetailProvider(widget.eventId));
    ref.invalidate(eventDaysProvider(widget.eventId));
  }

  Future<void> _run(Future<StoreResult> Function() action, {bool reset = false}) async {
    if (!_mayWrite) return;
    setState(() => _mutating = true);
    try {
      final result = await action();
      if ((!mounted || !OperationalUiBoundary.isCurrent(context))) return;
      if (reset) {
        setState(() {
          _amount = 0;
          _notes.clear();
          _selection = const [];
          _valid = true;
          _editorRevision++;
        });
      }
      _refresh();
      await showStoreMessage(context, result.ok
          ? result
          : StoreResult.error('${result.message} Consulte o histórico atualizado antes de repetir.'));

    } catch (_) {
      if ((!mounted || !OperationalUiBoundary.isCurrent(context))) return;
      if (reset) {
        setState(() {
          _amount = 0;
          _selection = const [];
          _valid = true;
          _editorRevision++;
        });
      }
      _refresh();
      await showStoreMessage(context, const StoreResult.error(
        'Operação não confirmada. Consulte o histórico antes de tentar novamente.',
      ));
    } finally {
      if ((mounted && OperationalUiBoundary.isCurrent(context))) setState(() => _mutating = false);
    }
  }

  Future<void> _register(PassageGroup passage, PaymentDestinationPlan plan, Map<String, int> pending) async {
    if (_busy || !_mayWrite) return;
    final amount = _amount;
    final payer = _payer.text.trim();
    final date = _date;
    final method = _method;
    final notes = _notes.text.trim();
    if (amount <= 0 || payer.isEmpty || (plan.showsBeneficiaryEditor && !_valid)) {
      await showStoreMessage(context, const StoreResult.error('Informe valor, pagador e destinações válidos.'));
      return;
    }
    final specs = plan.usesAutomaticDestination ? plan.toAllocationSpecs()
        : plan.showsBeneficiaryEditor ? specsFromSelections(_selection) : <PaymentAllocationSpec>[];
    final seen = <String>{};
    var allocated = 0;
    for (final spec in specs) {
      final key = PaymentAllocationTotals.key(spec.passengerId ?? '', spec.dayId);
      if (spec.passengerId == null || spec.passengerDraftIndex != null ||
          !seen.add(key) || spec.amountCents <= 0 || spec.amountCents > (pending[key] ?? 0)) {
        await showStoreMessage(context, const StoreResult.error('Revise a destinação por passageiro e dia.'));
        return;
      }
      allocated += spec.amountCents;
    }
    if (allocated > amount) {
      await showStoreMessage(context, const StoreResult.error('Destinações acima do valor recebido.'));
      return;
    }
    setState(() => _busy = true);
    try {
      final remainder = amount - allocated;
      final confirmed = await confirmDialog(context,
        'Registrar ${AppFormatters.cents(amount)} de $payer por ${method.label}?'
        '${remainder > 0 ? '\n\n${AppFormatters.cents(remainder)} ficará sem indicação de passageiro/dia.' : ''}',
        title: 'Confirmar recebimento');
      if (!confirmed || (!mounted || !OperationalUiBoundary.isCurrent(context)) || !_mayWrite) return;
      await _run(() => ref.read(passagesRepositoryProvider).addPayment(
        passageId: passage.id, extraCents: amount, method: method,
        receiptNote: notes.isEmpty ? null : notes, paymentDate: date,
        payerNameSnapshot: payer, paymentAllocations: specs,
      ), reset: true);
    } finally {
      if ((mounted && OperationalUiBoundary.isCurrent(context))) setState(() => _busy = false);
    }
  }

  Future<void> _void(PaymentRecord record) async {
    if (_busy || !_mayWrite || record.id == null) return;
    final repo = ref.read(passagesRepositoryProvider);
    if (repo is! RemotePaymentMaintenance) return;
    final maintenance = repo as RemotePaymentMaintenance;
    setState(() => _busy = true);
    try {
      final reason = await showDialog<String>(context: context, builder: (_) => _VoidDialog(record: record));
      if (reason == null || (!mounted || !OperationalUiBoundary.isCurrent(context)) || !_mayWrite) return;
      await _run(() => maintenance.voidPayment(paymentId: record.id!, reason: reason));
    } finally {
      if ((mounted && OperationalUiBoundary.isCurrent(context))) setState(() => _busy = false);
    }
  }

  Future<void> _reconcile(PaymentRecord record, PassageGroup passage, TransportEvent event,
      List<Passenger> passengers, List<EventDay> days) async {
    if (_busy || !_mayWrite || record.id == null) return;
    final repo = ref.read(passagesRepositoryProvider);
    if (repo is! RemotePaymentMaintenance) return;
    final maintenance = repo as RemotePaymentMaintenance;
    final others = PaymentAllocationTotals.byPassengerDay(passage.paymentRecords.where((r) => r.id != record.id));
    final previous = {
      for (final a in record.allocations ?? <PaymentAllocation>[])
        PaymentAllocationTotals.key(a.passengerId, a.dayId): a.amountCents,
    };
    final dayById = {for (final d in days) d.id: d};
    final cells = <_DestinationCell>[];
    for (final p in passengers) {
      if (!p.isPayingForEvent(event)) continue;
      for (final dayId in p.dayIds.toSet()) {
        final day = dayById[dayId];
        if (day == null) continue;
        final key = PaymentAllocationTotals.key(p.id, dayId);
        final maximum = (event.dailyFareCents - (others[key] ?? 0)).clamp(0, event.dailyFareCents);
        if (maximum > 0) cells.add(_DestinationCell(p.id, dayId, '${p.name} · ${day.label}', maximum, previous[key] ?? 0));
      }
    }
    if (previous.keys.any((key) => !cells.any((c) => c.key == key))) {
      await showStoreMessage(context, const StoreResult.error('Há destinações históricas que não podem ser editadas.'));
      return;
    }
    setState(() => _busy = true);
    try {
      final specs = await showDialog<List<PaymentAllocationSpec>>(context: context,
        builder: (_) => _ReconcileDialog(amount: record.amountCents, cells: cells));
      if (specs == null || (!mounted || !OperationalUiBoundary.isCurrent(context)) || !_mayWrite) return;
      await _run(() => maintenance.reconcilePaymentAllocations(paymentId: record.id!, paymentAllocations: specs));
    } finally {
      if ((mounted && OperationalUiBoundary.isCurrent(context))) setState(() => _busy = false);
    }
  }

  Widget _history(PaymentRecord r, {required bool voided, VoidCallback? reconcile, VoidCallback? voidPayment}) =>
      Card(child: Padding(padding: const EdgeInsets.all(AppSpacing.md), child: Column(
        crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('${AppFormatters.cents(r.amountCents)} · ${r.method.label}', style: Theme.of(context).textTheme.titleMedium),
          if (voided) const Text('Estornado — fora do total recebido'),
          Text(r.paymentDate == null ? 'Data não informada' : AppFormatters.date(r.paymentDate!.asLocalDateTime)),
          Text('Pagador: ${r.payerNameSnapshot ?? 'Não informado'}'),
          if (r.notes?.isNotEmpty ?? false) Text(r.notes!),
          if (r.voidReason?.isNotEmpty ?? false) Text('Motivo: ${r.voidReason}'),
          if (r.voidedAt != null) Text('Estornado em ${AppFormatters.date(r.voidedAt!.toLocal())}'),
          if (r.hasUnknownAllocations) const Text('Destinação histórica desconhecida')
          else ...[
            for (final a in r.allocations!)
              Text('${a.passengerNameSnapshot} · ${AppFormatters.date(a.eventDate.asLocalDateTime)} · ${AppFormatters.cents(a.amountCents)}'),
            if (r.unallocatedCents > 0) Text('Sem destinação: ${AppFormatters.cents(r.unallocatedCents)}'),
          ],
          if (r.id != null) RemotePaymentAttachments(eventId:widget.eventId,paymentId:r.id!,canWrite:!voided && reconcile != null),
          if (reconcile != null || voidPayment != null) Wrap(spacing: 8, children: [
            if (reconcile != null) TextButton(onPressed: _busy ? null : reconcile, child: const Text('Reconciliar destinações')),
            if (voidPayment != null) TextButton(onPressed: _busy ? null : voidPayment, child: const Text('Estornar')),
          ]),
        ],
      )));

  Widget _status(Widget body) => Scaffold(appBar: AppBar(title: const Text('Financeiro')), body: Center(child: body));

  @override
  Widget build(BuildContext context) {
    final remote = ref.watch(backendModeProvider) == BackendMode.supabase;
    final access = ref.watch(eventEffectiveAccessProvider(widget.eventId));
    if (remote && access.isLoading) return _status(const CircularProgressIndicator());
    if (!remote || !access.isReady || !access.canViewFinancialData || !access.canViewPassages) {
      return _status(const Text('Sem permissão para consultar pagamentos.'));
    }
    final eventAsync = ref.watchOperational(eventDetailProvider(widget.eventId));
    final daysAsync = ref.watchOperational(eventDaysProvider(widget.eventId));
    final passagesAsync = ref.watchOperational(eventPassagesProvider(widget.eventId));
    final passengersAsync = ref.watchOperational(eventPassengersProvider(widget.eventId));
    if (eventAsync.isLoading || daysAsync.isLoading || passagesAsync.isLoading || passengersAsync.isLoading) {
      return _status(const CircularProgressIndicator());
    }
    if (eventAsync.hasError || daysAsync.hasError || passagesAsync.hasError || passengersAsync.hasError) {
      return _status(Column(mainAxisSize: MainAxisSize.min, children: [
        const Text('Não foi possível carregar os dados financeiros remotos.'),
        FilledButton(onPressed: _refresh, child: const Text('Tentar novamente')),
      ]));
    }
    final event = eventAsync.value;
    final matches = (passagesAsync.value ?? <PassageGroup>[]).where(
      (p) => p.id == widget.passageId && p.eventId == widget.eventId).toList();
    if (event == null || event.id != widget.eventId || matches.length != 1) {
      return _status(const Text('Passagem não encontrada.'));
    }
    final passage = matches.single;
    final byId = {for (final p in passengersAsync.value ?? <Passenger>[]) p.id: p};
    final passengers = passage.passengerIds.map((id) => byId[id]).whereType<Passenger>().toList();
    final days = daysAsync.value ?? <EventDay>[];
    final dayIds = days.map((d) => d.id).toSet();
    if (passengers.length != passage.passengerIds.length ||
        passengers.any((p) => p.eventId != widget.eventId || p.dayIds.any((d) => !dayIds.contains(d)))) {
      return _status(Column(mainAxisSize: MainAxisSize.min, children: [
        const Text('Dados da passagem incompletos.'),
        FilledButton(onPressed: _refresh, child: const Text('Recarregar')),
      ]));
    }
    if (!_initialized) {
      _payer.text = passage.buyerName;
      _initialized = true;
    }
    final canWrite = access.canManagePayments && !event.isDeleted && event.lifecycle != EventLifecycle.completed;
    final maintenance = canWrite && ref.watch(passagesRepositoryProvider) is RemotePaymentMaintenance;
    final already = PaymentAllocationTotals.byPassengerDay(passage.paymentRecords);
    final candidates = [
      for (final p in passengers)
        PaymentBeneficiaryCandidate(ref: p.id, name: p.name, selectableDayIds: p.dayIds,
          isPayingPassenger: p.isPayingForEvent(event)),
    ];
    final pending = PaymentDestinationPlanner.pendingByPassengerDay(
      candidates: candidates.map((c) => (ref: c.ref, dayIds: c.selectableDayIds, isPayingPassenger: c.isPayingPassenger)),
      dailyFareCents: event.dailyFareCents, alreadyAllocatedByKey: already,
    );
    final plan = PaymentDestinationPlanner.plan(receivedNowCents: _amount,
      pendingByKey: pending, hasAmbiguousHistory: PaymentDestinationPlanner.isAmbiguousPassage(passage));
    final expected = PassageFinancialCalculator.expectedCentsForPassage(
      passage: passage, event: event, passengerById: (id) => byId[id]);
    final heading = Theme.of(context).textTheme.titleMedium;
    return PopScope(canPop: !_busy, child: Scaffold(
      appBar: AppBar(title: Text('Financeiro — ${passage.buyerName}'), actions: [
        IconButton(onPressed: _busy ? null : _refresh, tooltip: 'Atualizar financeiro', icon: const Icon(Icons.refresh)),
      ]),
      body: Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 780),
        child: ListView(padding: const EdgeInsets.all(AppSpacing.md), children: [
          PassageFinancialSummaryPanel(data: PassageFinancialSummaryData.forAdditionalPayment(
            expectedCents: expected, previouslyReceivedCents: passage.paidCents,
            receivedNowCents: canWrite ? _amount : 0, hasAmbiguousDayDestination: plan.hasAmbiguousHistory)),
          const SizedBox(height: AppSpacing.md),
          if (canWrite) ...[
            Text('Registrar pagamento', style: heading),
            CivilDateField(label: 'Data do pagamento', value: _date, enabled: !_busy,
              onChanged: (value) => setState(() => _date = value)),
            const SizedBox(height: AppSpacing.sm),
            TextField(controller: _payer, enabled: !_busy, decoration: const InputDecoration(labelText: 'Quem pagou')),
            const SizedBox(height: AppSpacing.sm),
            MoneyCentsField(valueCents: _amount, enabled: !_busy, labelText: 'Valor recebido agora',
              textFieldKey: const ValueKey('remote-payment-amount'), onChanged: (value) => setState(() {
                _amount = value;
              })),
            const SizedBox(height: AppSpacing.sm),
            DropdownButtonFormField<PaymentMethod>(initialValue: _method,
              decoration: const InputDecoration(labelText: 'Forma de pagamento'),
              items: PaymentMethod.values.map((m) => DropdownMenuItem(value: m, child: Text(m.label))).toList(),
              onChanged: _busy ? null : (v) => setState(() => _method = v ?? _method)),
            const SizedBox(height: AppSpacing.sm),
            TextField(controller: _notes, enabled: !_busy, decoration: const InputDecoration(labelText: 'Nota / referência')),
            if (plan.mode != PaymentDestinationMode.none) PaymentDestinationBanner(plan: plan),
            if (plan.showsBeneficiaryEditor) PaymentBeneficiariesEditor(
              key: ValueKey(_editorRevision), candidates: candidates, eventDays: days, paymentAmountCents: _amount,
              alreadyAllocatedByKey: already, suggestedDueByKey: pending, enabled: !_busy,
              onChanged: (value) => setState(() => _selection = value), onValidityChanged: (value) => setState(() => _valid = value)),
            const SizedBox(height: AppSpacing.md),
            FilledButton(key: const ValueKey('remote-payment-submit'),
              onPressed: _busy || _amount <= 0 || (plan.showsBeneficiaryEditor && !_valid)
                ? null : () => _register(passage, plan, pending), child: const Text('Registrar recebimento')),
            const Text('Após registrar o recebimento, use Comprovantes no histórico do pagamento para anexar um arquivo ou foto. A inclusão simultânea de passageiro com pagamento ainda está indisponível.'),
          ] else const Text('Consulta financeira — alterações indisponíveis para este perfil ou evento.'),
          if (_mutating) const LinearProgressIndicator(),
          const SizedBox(height: AppSpacing.lg),
          Text('Pagamentos ativos', style: heading),
          if (passage.paymentRecords.isEmpty) const Text('Nenhum recebimento ativo.'),
          for (final r in passage.paymentRecords) _history(r, voided: false,
            reconcile: maintenance && r.id != null ? () => _reconcile(r, passage, event, passengers, days) : null,
            voidPayment: maintenance && r.id != null ? () => _void(r) : null),
          if (passage.voidedPaymentRecords.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.md),
            Text('Pagamentos estornados', style: heading),
            for (final r in passage.voidedPaymentRecords) _history(r, voided: true),
          ],
        ]),
      )),
    ));
  }
}

class _VoidDialog extends StatefulWidget {
  const _VoidDialog({required this.record});
  final PaymentRecord record;
  @override
  State<_VoidDialog> createState() => _VoidDialogState();
}

class _VoidDialogState extends State<_VoidDialog> {
  final _reason = TextEditingController();
  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Estornar pagamento'),
    content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
      Text('O recebimento de ${AppFormatters.cents(widget.record.amountCents)} sairá do total ativo. O histórico será preservado.'),
      TextField(controller: _reason, maxLength: 500, maxLines: 2,
        onChanged: (_) => setState(() {}), decoration: const InputDecoration(labelText: 'Motivo obrigatório')),
    ])),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
      FilledButton(onPressed: _reason.text.trim().isEmpty ? null : () => Navigator.pop(context, _reason.text.trim()),
        child: const Text('Confirmar estorno')),
    ],
  );
}

class _DestinationCell {
  const _DestinationCell(this.passengerId, this.dayId, this.label, this.maximum, this.previous);
  final String passengerId;
  final String dayId;
  final String label;
  final int maximum;
  final int previous;
  String get key => PaymentAllocationTotals.key(passengerId, dayId);
}

class _ReconcileDialog extends StatefulWidget {
  const _ReconcileDialog({required this.amount, required this.cells});
  final int amount;
  final List<_DestinationCell> cells;
  @override
  State<_ReconcileDialog> createState() => _ReconcileDialogState();
}

class _ReconcileDialogState extends State<_ReconcileDialog> {
  late final Map<String, int> _values = {for (final c in widget.cells) c.key: c.previous};

  @override
  Widget build(BuildContext context) {
    final sum = _values.values.fold<int>(0, (a, b) => a + b);
    bool invalid(_DestinationCell c) => _values[c.key]! > c.maximum || (c.previous > 0 && _values[c.key]! <= 0);
    final valid = sum <= widget.amount && !widget.cells.any(invalid);
    return AlertDialog(
      title: const Text('Reconciliar destinações'),
      content: SizedBox(width: 540, child: SingleChildScrollView(child: Column(
        mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Recebimento: ${AppFormatters.cents(widget.amount)}'),
          Text('Destinado: ${AppFormatters.cents(sum)}'),
          const Text('A operação não cria um novo recebimento. Destinações existentes não podem ser zeradas.'),
          for (final c in widget.cells) ...[
            const SizedBox(height: AppSpacing.sm),
            Text(c.label),
            MoneyCentsField(key: ValueKey(c.key), textFieldKey: ValueKey('reconcile-${c.key}'),
              valueCents: _values[c.key]!, helperText: 'Limite: ${AppFormatters.cents(c.maximum)}',
              errorText: invalid(c) ? 'Valor inválido para esta destinação.' : null,
              onChanged: (v) => setState(() => _values[c.key] = v)),
          ],
          if (sum > widget.amount) const Text('O total excede o recebimento.'),
        ],
      ))),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancelar')),
        FilledButton(onPressed: valid ? () => Navigator.pop(context, [
          for (final c in widget.cells) if (_values[c.key]! > 0)
            PaymentAllocationSpec(passengerId: c.passengerId, dayId: c.dayId, amountCents: _values[c.key]!),
        ]) : null, child: const Text('Salvar destinações')),
      ],
    );
  }
}
