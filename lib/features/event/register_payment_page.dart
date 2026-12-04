import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config/backend_mode.dart';
import '../../core/formatters.dart';
import '../../core/services/receipt_storage_service.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/utils/domain_calculations.dart';
import '../../core/utils/payment_destination_planner.dart';
import '../../core/widgets/money_cents_field.dart';
import '../../core/widgets/receipt_view_modal.dart';
import '../../core/widgets/ui_bits.dart';
import '../../data/providers.dart';
import '../../domain/models.dart';
import '../../domain/repositories/repositories_provider.dart';
import 'remote_payment_page.dart';
import 'widgets/civil_date_field.dart';
import 'widgets/new_passenger_draft_editor.dart';
import 'widgets/passage_financial_summary.dart';
import 'widgets/payment_beneficiaries_editor.dart';
import 'widgets/payment_destination_banner.dart';

/// Fluxo completo de “Registrar pagamento” com data, quem pagou e
/// distribuição do valor entre passageiros.
class RegisterPaymentPage extends ConsumerStatefulWidget {
  final String eventId;
  final String passageId;

  const RegisterPaymentPage({
    super.key,
    required this.eventId,
    required this.passageId,
  });

  @override
  ConsumerState<RegisterPaymentPage> createState() =>
      RegisterPaymentPageState();
}

class RegisterPaymentPageState extends ConsumerState<RegisterPaymentPage> {
  int _amountCents = 0;
  final _note = TextEditingController();
  final _payer = TextEditingController();
  PaymentMethod _method = PaymentMethod.pix;
  CivilDate _paymentDate = CivilDate.fromLocalDateTime(DateTime.now());
  ReceiptFileInfo? _attachedReceipt;
  List<PaymentCellSelection> _selections = const [];

  /// F-R2.2: falso enquanto alguma célula selecionada estiver acima do limite.
  bool _destinationsValid = true;
  bool _saving = false;
  bool _loaded = false;
  bool _addNewPassenger = false;
  NewPassengerDraftControllers? _newPassenger;
  PassageGroup? _passage;
  List<Passenger> _passengers = const [];

  /// Injeta um anexo pendente em testes sem abrir o seletor de arquivos.
  @visibleForTesting
  void debugAttachReceipt(ReceiptFileInfo info) {
    setState(() => _attachedReceipt = info);
  }

  @visibleForTesting
  ReceiptFileInfo? get debugAttachedReceipt => _attachedReceipt;

  @visibleForTesting
  Future<void> debugRemovePendingReceipt() => _removePendingReceipt();

  @visibleForTesting
  Future<void> debugDiscardOrphanReceipt() => _discardOrphanReceipt();

  @override
  void initState() {
    super.initState();
    if (ref.read(backendModeProvider) == BackendMode.local) {
      _load();
    }
  }

  Future<void> _load() async {
    final store = ref.read(localStoreProvider);
    final passage = store.passageById(widget.passageId);
    if (passage == null || passage.eventId != widget.eventId) {
      if (mounted) Navigator.pop(context);
      return;
    }
    final passengers = passage.passengerIds
        .map(store.passengerById)
        .whereType<Passenger>()
        .toList();
    setState(() {
      _passage = passage;
      _passengers = passengers;
      _payer.text = passage.buyerName;
      _loaded = true;
    });
  }

  @override
  void dispose() {
    _note.dispose();
    _payer.dispose();
    _newPassenger?.dispose();
    super.dispose();
  }

  void _setAddNewPassenger(bool value, List<EventDay> days) {
    if (_saving) return;
    setState(() {
      _addNewPassenger = value;
      if (value) {
        _newPassenger ??= NewPassengerDraftControllers();
        if (days.length == 1) {
          _newPassenger!.dayIds
            ..clear()
            ..add(days.single.id);
        }
      } else {
        _newPassenger?.dispose();
        _newPassenger = null;
        _selections = _selections
            .where((s) => !s.passengerRef.startsWith('draft:'))
            .toList();
      }
    });
  }

  int _draftExpectedCents(TransportEvent event) {
    final draft = _newPassenger;
    if (!_addNewPassenger || draft == null) return 0;
    return DomainCalculations.calculatePassengerDueCents(
      selectedDaysCount: draft.dayIds.length,
      dailyFareCents: event.dailyFareCents,
      isPayingPassenger: PassengerDomain.isPayingPassenger(
        draft.category,
        birthDate: draft.birthDate,
        eventDate: PassengerDomain.eventReferenceDate(event),
        minimumPayingAge: event.minimumPayingAge,
      ),
    );
  }

  Future<void> _discardOrphanReceipt() async {
    final path = _attachedReceipt?.path;
    if (path == null) return;
    _attachedReceipt = null;
    final store = ref.read(localStoreProvider);
    if (store.isReceiptPathReferenced(path)) return;
    try {
      await ReceiptStorageService.deleteReceipt(path);
    } catch (_) {}
  }

  Future<void> _removePendingReceipt() async {
    if (_saving) return;
    final info = _attachedReceipt;
    if (info == null) return;
    setState(() => _attachedReceipt = null);
    final store = ref.read(localStoreProvider);
    if (store.isReceiptPathReferenced(info.path)) return;
    try {
      await ReceiptStorageService.deleteReceipt(info.path);
    } catch (_) {}
  }

  void _viewReceipt({
    required String path,
    String? fileName,
    Uint8List? bytes,
  }) {
    ReceiptViewModal.show(
      context: context,
      filePath: path,
      fileName: fileName,
      bytes: bytes,
    );
  }

  Map<String, int> _alreadyAllocated() {
    final passage = _passage;
    if (passage == null) return {};
    return PaymentAllocationTotals.byPassengerDay(passage.paymentRecords);
  }

  Map<String, int> _suggestedDue(TransportEvent event) {
    final already = _alreadyAllocated();
    final map = <String, int>{};
    for (final p in _passengers) {
      final paying = p.isPayingForEvent(event);
      for (final dayId in p.dayIds) {
        final key = PaymentAllocationTotals.key(p.id, dayId);
        final allocated = already[key] ?? 0;
        final due = paying ? event.dailyFareCents : 0;
        map[key] = (due - allocated).clamp(0, due);
      }
    }
    final draft = _newPassenger;
    if (_addNewPassenger && draft != null) {
      final paying = PassengerDomain.isPayingPassenger(
        draft.category,
        birthDate: draft.birthDate,
        eventDate: PassengerDomain.eventReferenceDate(event),
        minimumPayingAge: event.minimumPayingAge,
      );
      for (final dayId in draft.dayIds) {
        final key = PaymentAllocationTotals.key('draft:0', dayId);
        final due = paying ? event.dailyFareCents : 0;
        map[key] = due;
      }
    }
    return map;
  }

  PaymentDestinationPlan _destinationPlan(TransportEvent event) {
    final receivedNow = _amountCents;
    final candidates =
        <({String ref, List<String> dayIds, bool isPayingPassenger})>[
          for (final p in _passengers)
            (
              ref: p.id,
              dayIds: p.dayIds,
              isPayingPassenger: p.isPayingForEvent(event),
            ),
        ];
    final draft = _newPassenger;
    if (_addNewPassenger && draft != null) {
      candidates.add((
        ref: 'draft:0',
        dayIds: draft.dayIds.toList(),
        isPayingPassenger: PassengerDomain.isPayingPassenger(
          draft.category,
          birthDate: draft.birthDate,
          eventDate: PassengerDomain.eventReferenceDate(event),
          minimumPayingAge: event.minimumPayingAge,
        ),
      ));
    }
    final pending = PaymentDestinationPlanner.pendingByPassengerDay(
      candidates: candidates,
      dailyFareCents: event.dailyFareCents,
      alreadyAllocatedByKey: _alreadyAllocated(),
    );
    return PaymentDestinationPlanner.plan(
      receivedNowCents: receivedNow,
      pendingByKey: pending,
      hasAmbiguousHistory: PaymentDestinationPlanner.isAmbiguousPassage(
        _passage,
      ),
    );
  }

  List<PaymentCellSelection> _selectionsFromPlan(PaymentDestinationPlan plan) {
    return [
      for (final c in plan.autoCells)
        PaymentCellSelection(
          passengerRef: c.passengerRef,
          dayId: c.dayId,
          amountCents: c.pendingCents,
        ),
    ];
  }

  List<Passenger> get _coloResponsibleCandidates =>
      _passengers.where((p) => p.category != PassengerCategory.colo).toList();

  int _payingPassengerCountFor(TransportEvent event) =>
      _passengers.where((p) => p.isPayingForEvent(event)).length;

  bool _isAddingPayingPassenger(TransportEvent event) {
    final draft = _newPassenger;
    return _addNewPassenger &&
        draft != null &&
        PassengerDomain.isPayingPassenger(
          draft.category,
          birthDate: draft.birthDate,
          eventDate: PassengerDomain.eventReferenceDate(event),
          minimumPayingAge: event.minimumPayingAge,
        );
  }

  String? _validateColoInclusion(NewPassengerDraftControllers draft) {
    final name = draft.name.text.trim();
    if (name.isEmpty) return 'Informe o nome do novo passageiro.';
    if (draft.dayIds.isEmpty) {
      return 'Selecione os dias de viagem do novo passageiro.';
    }
    final fieldsErr = PassengerDomain.validateColoRequiredFields(
      birthDate: draft.birthDate,
      documentType: draft.documentType,
      documentNumber: draft.document.text.trim().isEmpty
          ? null
          : draft.document.text.trim(),
    );
    if (fieldsErr != null) return '$name: $fieldsErr';
    final eligible = _coloResponsibleCandidates.where((p) {
      if (draft.dayIds.isEmpty) return true;
      return draft.dayIds.every(p.dayIds.contains);
    }).toList();
    if (eligible.isEmpty) {
      return 'Não há passageiro pagante nesta passagem com os dias '
          'necessários para servir de responsável do Colo.';
    }
    if (draft.responsiblePassengerId == null ||
        draft.responsiblePassengerId!.trim().isEmpty) {
      return '$name: selecione o responsável do Colo.';
    }
    Passenger? responsible;
    for (final p in _passengers) {
      if (p.id == draft.responsiblePassengerId) {
        responsible = p;
        break;
      }
    }
    final linkErr = PassengerDomain.validateColoResponsibleLink(
      coloPassengerId: 'draft_new',
      responsiblePassengerId: draft.responsiblePassengerId,
      coloDayIds: draft.dayIds.toList(),
      responsible: responsible,
      expectedPassageId: widget.passageId,
    );
    if (linkErr != null) return '$name: $linkErr';
    return null;
  }

  Future<void> _saveColoOnly(NewPassengerDraftControllers draftCtrl) async {
    final validationErr = _validateColoInclusion(draftCtrl);
    if (validationErr != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(validationErr)));
      return;
    }

    setState(() => _saving = true);
    final passagesRepo = ref.read(passagesRepositoryProvider);
    final store = ref.read(localStoreProvider);
    final before = store.passageById(widget.passageId);
    final beforePassengers = before == null
        ? const <Passenger>[]
        : before.passengerIds
              .map(store.passengerById)
              .whereType<Passenger>()
              .toList();

    final result = await passagesRepo.addPassenger(
      passageId: widget.passageId,
      newPassenger: draftCtrl.toDraft(),
    );

    if (!result.ok) {
      if (mounted) {
        setState(() => _saving = false);
        await showStoreMessage(context, result);
      }
      return;
    }

    await store.flushPersist();
    if (!mounted) return;
    if (store.lastPersistError != null && before != null) {
      store.revertPassageInMemory(
        passage: before,
        passengersSnapshot: beforePassengers,
      );
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            store.lastPersistError ??
                'Não foi possível salvar. Nada foi confirmado.',
          ),
        ),
      );
      return;
    }

    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Colo incluído.')));
      Navigator.pop(context, true);
    }
  }

  Future<void> _save() async {
    if (_saving || _passage == null) return;
    final isLocal = ref.read(backendModeProvider) == BackendMode.local;
    if (!isLocal) {
      await showStoreMessage(
        context,
        StoreResult.error(
          _addNewPassenger
              ? 'Adicionar passageiro junto com o pagamento ainda não está '
                    'disponível no modo remoto.'
              : 'O registro financeiro detalhado ainda não está disponível '
                    'no modo remoto.',
        ),
      );
      return;
    }

    final event = ref.read(localStoreProvider).eventById(widget.eventId);
    if (event == null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Evento não encontrado.')));
      return;
    }

    final draftCtrl = _newPassenger;
    if (_addNewPassenger &&
        draftCtrl != null &&
        draftCtrl.category == PassengerCategory.colo &&
        !PassengerDomain.isPayingPassenger(
          draftCtrl.category,
          birthDate: draftCtrl.birthDate,
          eventDate: PassengerDomain.eventReferenceDate(event),
          minimumPayingAge: event.minimumPayingAge,
        )) {
      await _saveColoOnly(draftCtrl);
      return;
    }

    if (_payingPassengerCountFor(event) == 0 &&
        !_isAddingPayingPassenger(event)) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Esta passagem só tem passageiros Colo isentos. Inclua um '
            'passageiro pagante ou cadastre um novo Colo antes de '
            'registrar pagamento.',
          ),
        ),
      );
      return;
    }

    final extraCents = _amountCents;
    if (extraCents <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Informe um valor de pagamento válido.')),
      );
      return;
    }

    final payerName = _payer.text.trim();
    if (payerName.isEmpty) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Informe quem pagou.')));
      return;
    }

    final store = ref.read(localStoreProvider);

    PassengerDraft? newPassengerDraft;
    if (_addNewPassenger) {
      final draftCtrl = _newPassenger;
      if (draftCtrl == null) return;
      final days = store.daysForEvent(widget.eventId);
      if (days.length == 1) {
        draftCtrl.dayIds
          ..clear()
          ..add(days.single.id);
      }
      if (draftCtrl.name.text.trim().isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Informe o nome do novo passageiro.')),
        );
        return;
      }
      if (draftCtrl.dayIds.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Selecione os dias de viagem do novo passageiro.'),
          ),
        );
        return;
      }
      newPassengerDraft = draftCtrl.toDraft();
    }

    final plan = _destinationPlan(event);
    var selections = _selections;
    if (plan.usesAutomaticDestination) {
      selections = _selectionsFromPlan(plan);
      _selections = selections;
    } else if (plan.mode == PaymentDestinationMode.excessOnly) {
      selections = const [];
      _selections = selections;
    }

    // F-R2.2: valores brutos inválidos não seguem para a gravação.
    if (plan.showsBeneficiaryEditor && !_destinationsValid) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Corrija os valores destinados que ultrapassam o permitido '
            'antes de registrar.',
          ),
        ),
      );
      return;
    }

    // Apenas valores > 0 entram na soma financeira / gravação.
    final positiveSelections = selections
        .where((s) => s.amountCents > 0)
        .toList();
    final allocatedSum = positiveSelections.fold<int>(
      0,
      (s, c) => s + c.amountCents,
    );
    if (allocatedSum > extraCents) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'A soma dos valores por passageiro não pode ultrapassar '
            'o valor recebido agora.',
          ),
        ),
      );
      return;
    }

    // Limite por saldo individual (nunca destinar além do pendente).
    final suggested = _suggestedDue(event);
    for (final s in positiveSelections) {
      final key = PaymentAllocationTotals.key(s.passengerRef, s.dayId);
      final maxDue = suggested[key] ?? 0;
      if (s.amountCents > maxDue) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'O valor destinado não pode ultrapassar o que ainda falta '
              '(${AppFormatters.cents(maxDue)}).',
            ),
          ),
        );
        return;
      }
    }

    // Segunda barreira: specs inválidas nunca chegam ao builder/store.
    if (plan.showsBeneficiaryEditor) {
      final validSpecs = validSpecsFromSelections(
        paymentAmountCents: extraCents,
        selections: selections,
        suggestedDueByKey: suggested,
      );
      final positiveSpecSum = positiveSelections.fold<int>(
        0,
        (a, s) => a + s.amountCents,
      );
      final validSum = validSpecs.fold<int>(0, (a, s) => a + s.amountCents);
      if (validSum != positiveSpecSum) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Corrija os valores destinados que ultrapassam o permitido '
              'antes de registrar.',
            ),
          ),
        );
        return;
      }
    }

    final expectedCents =
        store.expectedCentsForPassage(_passage!) + _draftExpectedCents(event);
    final projectedPaid = _passage!.paidCents + extraCents;
    if (expectedCents > 0 && projectedPaid > expectedCents) {
      final excess = projectedPaid - expectedCents;
      if (!mounted) return;
      final ok = await confirmDialog(
        context,
        'Este recebimento deixará a passagem com '
        '${AppFormatters.cents(excess)} a mais do que o valor esperado '
        '(${AppFormatters.cents(expectedCents)}). Deseja registrar mesmo assim?',
        title: 'Pagamento acima do esperado',
      );
      if (!ok) return;
    }

    final unallocated = extraCents - allocatedSum;
    final autoOk = plan.usesAutomaticDestination;
    if (!autoOk && unallocated > 0) {
      if (!mounted) return;
      final ok = await confirmDialog(
        context,
        'Há ${AppFormatters.cents(unallocated)} ainda sem indicação de '
        'passageiro. Esse valor não quitará nenhum passageiro/dia. '
        'Confirmar mesmo assim?',
        title: 'Parte do valor sem passageiro',
      );
      if (!ok) return;
    } else if (!autoOk && positiveSelections.isEmpty) {
      if (!mounted) return;
      final ok = await confirmDialog(
        context,
        'Nenhum passageiro foi selecionado. O pagamento será registrado '
        'sem indicar passageiros. Confirmar?',
        title: 'Pagamento sem indicar passageiros',
      );
      if (!ok) return;
    }

    selections = positiveSelections;
    setState(() => _saving = true);
    final passagesRepo = ref.read(passagesRepositoryProvider);
    final before = store.passageById(widget.passageId);
    final beforePassengers = before == null
        ? const <Passenger>[]
        : before.passengerIds
              .map(store.passengerById)
              .whereType<Passenger>()
              .toList();

    final StoreResult result;
    if (newPassengerDraft != null) {
      result = await passagesRepo.addPassengerAndPayment(
        passageId: widget.passageId,
        newPassenger: newPassengerDraft,
        extraCents: extraCents,
        method: _method,
        receiptNote: _note.text.trim().isEmpty ? null : _note.text.trim(),
        receiptPath: _attachedReceipt?.path,
        receiptFileName: _attachedReceipt?.fileName,
        paymentDate: _paymentDate,
        payerNameSnapshot: payerName,
        paymentAllocations: specsFromSelections(selections),
      );
    } else {
      result = await passagesRepo.addPayment(
        passageId: widget.passageId,
        extraCents: extraCents,
        method: _method,
        receiptNote: _note.text.trim().isEmpty ? null : _note.text.trim(),
        receiptPath: _attachedReceipt?.path,
        receiptFileName: _attachedReceipt?.fileName,
        paymentDate: _paymentDate,
        payerNameSnapshot: payerName,
        paymentAllocations: specsFromSelections(selections),
      );
    }

    if (!result.ok) {
      await _discardOrphanReceipt();
      if (mounted) {
        setState(() => _saving = false);
        await showStoreMessage(context, result);
      }
      return;
    }

    await store.flushPersist();
    if (!mounted) return;
    if (store.lastPersistError != null && before != null) {
      store.revertPassageInMemory(
        passage: before,
        passengersSnapshot: beforePassengers,
      );
      await _discardOrphanReceipt();
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            store.lastPersistError ??
                'Não foi possível salvar. Nada foi confirmado.',
          ),
        ),
      );
      return;
    }

    // Não apagar o arquivo: já associado à transação persistida.
    _attachedReceipt = null;
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            newPassengerDraft != null
                ? 'Passageiro e pagamento registrados.'
                : 'Pagamento registrado.',
          ),
        ),
      );
      Navigator.pop(context, true);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (ref.watch(backendModeProvider) == BackendMode.supabase) {
      return RemotePaymentPage(eventId: widget.eventId, passageId: widget.passageId);
    }
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final store = ref.watch(localStoreProvider);
    final event = store.eventById(widget.eventId);
    final days = store.daysForEvent(widget.eventId);

    if (!_loaded || _passage == null || event == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    final passage = _passage!;
    final already = _alreadyAllocated();
    final suggested = _suggestedDue(event);
    final candidates = <PaymentBeneficiaryCandidate>[
      for (final p in _passengers)
        PaymentBeneficiaryCandidate(
          ref: p.id,
          name: p.name,
          selectableDayIds: p.dayIds,
          isPayingPassenger: p.isPayingForEvent(event),
        ),
    ];
    final draft = _newPassenger;
    if (_addNewPassenger && draft != null) {
      candidates.add(
        PaymentBeneficiaryCandidate(
          ref: 'draft:0',
          name: draft.name.text.trim().isEmpty
              ? 'Novo passageiro'
              : draft.name.text.trim(),
          selectableDayIds: draft.dayIds.toList(),
          isPayingPassenger: PassengerDomain.isPayingPassenger(
            draft.category,
            birthDate: draft.birthDate,
            eventDate: PassengerDomain.eventReferenceDate(event),
            minimumPayingAge: event.minimumPayingAge,
          ),
        ),
      );
    }

    final plan = _destinationPlan(event);
    final expectedCents =
        store.expectedCentsForPassage(passage) + _draftExpectedCents(event);
    final receivedNowCents = _amountCents;
    var coloCount = _passengers
        .where((p) => p.category == PassengerCategory.colo)
        .length;
    var payingCount = _passengers
        .where((p) => p.isPayingForEvent(event))
        .length;
    if (_addNewPassenger && draft != null) {
      if (draft.category == PassengerCategory.colo) {
        coloCount += 1;
      }
      if (PassengerDomain.isPayingPassenger(
        draft.category,
        birthDate: draft.birthDate,
        eventDate: PassengerDomain.eventReferenceDate(event),
        minimumPayingAge: event.minimumPayingAge,
      )) {
        payingCount += 1;
      }
    }

    return PopScope(
      canPop: !_saving,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) {
          await _discardOrphanReceipt();
        }
      },
      child: Scaffold(
        appBar: AppBar(title: Text('Pagamento — ${passage.buyerName}')),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 780),
            child: ListView(
              padding: const EdgeInsets.all(AppSpacing.md),
              children: [
                PassageFinancialSummaryPanel(
                  panelKey: const ValueKey(
                    'register-payment-financial-summary',
                  ),
                  data: PassageFinancialSummaryData.forAdditionalPayment(
                    expectedCents: expectedCents,
                    previouslyReceivedCents: passage.paidCents,
                    receivedNowCents: receivedNowCents,
                    payingPassengerCount: payingCount,
                    coloPassengerCount: coloCount,
                    showPassengerCounts: true,
                    hasAmbiguousDayDestination: plan.hasAmbiguousHistory,
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                Text(
                  key: const ValueKey('add-passenger-question'),
                  'Há um novo passageiro nesta passagem?',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                RadioGroup<bool>(
                  groupValue: _addNewPassenger,
                  onChanged: (v) {
                    if (_saving || v == null) return;
                    _setAddNewPassenger(v, days);
                  },
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      RadioListTile<bool>(
                        key: const ValueKey('add-passenger-option-no'),
                        value: false,
                        enabled: !_saving,
                        title: const Text('Não'),
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                      ),
                      RadioListTile<bool>(
                        key: const ValueKey('add-passenger-option-yes'),
                        value: true,
                        enabled: !_saving,
                        title: const Text('Sim, adicionar passageiro'),
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                      ),
                    ],
                  ),
                ),
                if (_addNewPassenger && draft != null) ...[
                  const SizedBox(height: AppSpacing.sm),
                  NewPassengerDraftEditor(
                    draft: draft,
                    event: event,
                    eventDays: days,
                    responsibleCandidates: _coloResponsibleCandidates,
                    enabled: !_saving,
                    onChanged: () => setState(() {}),
                  ),
                ],
                if (passage.paymentRecords.isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    'Pagamentos anteriores',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  ...passage.paymentRecords.map((r) {
                    final dateLabel = r.paymentDate == null
                        ? 'sem data registrada'
                        : AppFormatters.date(r.paymentDate!.asLocalDateTime);
                    final payer = r.payerNameSnapshot ?? '—';
                    final allocLabel = r.hasUnknownAllocations
                        ? 'antigo, sem indicar passageiros'
                        : r.hasExplicitEmptyAllocations
                        ? 'sem indicar passageiros'
                        : '${r.allocations!.length} indicação(ões) de passageiro/dia';
                    final hasReceipt =
                        r.receiptPath != null && r.receiptPath!.isNotEmpty;
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Text(
                              '• ${AppFormatters.cents(r.amountCents)} · '
                              '${r.method.label} · $dateLabel · $payer · $allocLabel',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ),
                          if (hasReceipt)
                            IconButton(
                              key: ValueKey(
                                'view-saved-receipt-${r.id ?? r.receiptPath}',
                              ),
                              tooltip: 'Visualizar comprovante',
                              visualDensity: VisualDensity.compact,
                              iconSize: 20,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(
                                minWidth: 32,
                                minHeight: 32,
                              ),
                              icon: const Icon(Icons.visibility_outlined),
                              onPressed: () => _viewReceipt(
                                path: r.receiptPath!,
                                fileName: r.receiptFileName,
                              ),
                            ),
                        ],
                      ),
                    );
                  }),
                ],
                const SizedBox(height: AppSpacing.md),
                CivilDateField(
                  label: 'Data do pagamento',
                  value: _paymentDate,
                  enabled: !_saving,
                  onChanged: (d) => setState(() => _paymentDate = d),
                ),
                if (event.isAfterPassageDeadline(_paymentDate)) ...[
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    key: const ValueKey('payment-deadline-late-hint'),
                    'Esta data de recebimento está após o prazo de receber passagens.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: AppColors.warning,
                    ),
                  ),
                ],
                const SizedBox(height: AppSpacing.sm),
                TextField(
                  controller: _payer,
                  enabled: !_saving,
                  decoration: const InputDecoration(
                    labelText: 'Quem pagou',
                    prefixIcon: Icon(Icons.person_outline, size: 20),
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  key: const ValueKey('register-payment-payer-hint'),
                  'O pagador pode ser diferente do responsável pela passagem '
                  'e dos passageiros.',
                  softWrap: true,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                MoneyCentsField(
                  valueCents: _amountCents,
                  enabled: !_saving,
                  labelText: 'Valor recebido agora',
                  textFieldKey: const ValueKey('register-payment-amount-field'),
                  onChanged: (cents) => setState(() => _amountCents = cents),
                ),
                const SizedBox(height: AppSpacing.sm),
                DropdownButtonFormField<PaymentMethod>(
                  initialValue: _method,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Forma de pagamento',
                    prefixIcon: Icon(Icons.payment_outlined, size: 20),
                  ),
                  items: PaymentMethod.values
                      .map(
                        (m) => DropdownMenuItem(value: m, child: Text(m.label)),
                      )
                      .toList(),
                  onChanged: _saving
                      ? null
                      : (v) => setState(() => _method = v ?? _method),
                ),
                const SizedBox(height: AppSpacing.sm),
                TextField(
                  controller: _note,
                  enabled: !_saving,
                  decoration: InputDecoration(
                    labelText: 'Comprovante / nota',
                    hintText: _method == PaymentMethod.pix
                        ? 'Ex.: PIX 14/10'
                        : 'Ex.: dinheiro entregue em mãos',
                    prefixIcon: const Icon(Icons.note_outlined, size: 20),
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                Text(
                  'Anexar comprovante',
                  style: theme.textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                if (_attachedReceipt == null)
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      OutlinedButton.icon(
                        key: const ValueKey('attach-receipt-camera'),
                        onPressed: _saving
                            ? null
                            : () async {
                                final info = await ReceiptStorageService
                                    .instance
                                    .pickReceiptFromCamera();
                                if (info != null) {
                                  setState(() => _attachedReceipt = info);
                                }
                              },
                        icon: const Icon(Icons.photo_camera_outlined, size: 16),
                        label: const Text('Tirar foto'),
                      ),
                      OutlinedButton.icon(
                        key: const ValueKey('attach-receipt-file'),
                        onPressed: _saving
                            ? null
                            : () async {
                                final info = await ReceiptStorageService
                                    .instance
                                    .pickReceiptFromFiles();
                                if (info != null) {
                                  setState(() => _attachedReceipt = info);
                                }
                              },
                        icon: const Icon(Icons.attach_file_rounded, size: 16),
                        label: const Text('Anexar arquivo'),
                      ),
                    ],
                  )
                else
                  _PendingReceiptTile(
                    info: _attachedReceipt!,
                    enabled: !_saving,
                    onView: () => _viewReceipt(
                      path: _attachedReceipt!.path,
                      fileName: _attachedReceipt!.fileName,
                      bytes: _attachedReceipt!.bytes,
                    ),
                    onRemove: _removePendingReceipt,
                  ),
                if (plan.mode != PaymentDestinationMode.none) ...[
                  const SizedBox(height: AppSpacing.md),
                  PaymentDestinationBanner(plan: plan),
                ],
                if (plan.showsBeneficiaryEditor) ...[
                  const SizedBox(height: AppSpacing.md),
                  PaymentBeneficiariesEditor(
                    candidates: candidates,
                    eventDays: days,
                    paymentAmountCents: receivedNowCents,
                    alreadyAllocatedByKey: already,
                    suggestedDueByKey: suggested,
                    enabled: !_saving,
                    onChanged: (s) => setState(() => _selections = s),
                    onValidityChanged: (ok) =>
                        setState(() => _destinationsValid = ok),
                  ),
                ],
                const SizedBox(height: AppSpacing.xl),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _saving
                            ? null
                            : () async {
                                await _discardOrphanReceipt();
                                if (context.mounted) Navigator.pop(context);
                              },
                        child: const Text('Cancelar'),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: FilledButton.icon(
                        onPressed:
                            _saving ||
                                (plan.showsBeneficiaryEditor &&
                                    !_destinationsValid)
                            ? null
                            : _save,
                        icon: _saving
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.check_rounded, size: 18),
                        label: const Text('Registrar'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _PendingReceiptTile extends StatelessWidget {
  final ReceiptFileInfo info;
  final bool enabled;
  final VoidCallback onView;
  final VoidCallback onRemove;

  const _PendingReceiptTile({
    required this.info,
    required this.enabled,
    required this.onView,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final cs = theme.colorScheme;
    final typeLabel = info.isPdf ? 'PDF' : 'Imagem';
    final sizeLabel = ReceiptStorageService.formatFileSize(info.sizeBytes);

    return Container(
      key: const ValueKey('pending-receipt-tile'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: isDark ? AppColors.surfaceElevatedDark : AppColors.canvasLight,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: AppColors.primary.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          Icon(
            info.isPdf ? Icons.picture_as_pdf_rounded : Icons.image_rounded,
            color: info.isPdf ? AppColors.danger : AppColors.primary,
            size: 22,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  info.fileName,
                  key: const ValueKey('pending-receipt-name'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  '$typeLabel · $sizeLabel',
                  key: const ValueKey('pending-receipt-meta'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: cs.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            key: const ValueKey('view-pending-receipt'),
            tooltip: 'Visualizar comprovante',
            icon: const Icon(Icons.visibility_outlined, size: 20),
            onPressed: enabled ? onView : null,
          ),
          IconButton(
            key: const ValueKey('remove-pending-receipt'),
            tooltip: 'Remover comprovante',
            icon: const Icon(
              Icons.delete_outline_rounded,
              size: 20,
              color: AppColors.danger,
            ),
            onPressed: enabled ? onRemove : null,
          ),
        ],
      ),
    );
  }
}
