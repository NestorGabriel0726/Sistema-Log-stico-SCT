import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/config/backend_mode.dart';
import '../../core/formatters.dart';
import '../../core/services/receipt_storage_service.dart';
import '../../core/theme/app_colors.dart';
import '../../core/theme/app_spacing.dart';
import '../../core/utils/domain_calculations.dart';
import '../../core/utils/passenger_removal_impact.dart';
import '../../core/utils/payment_destination_planner.dart';
import '../../core/widgets/money_cents_field.dart';
import '../../core/widgets/receipt_view_modal.dart';
import '../../core/widgets/ui_bits.dart';
import '../../data/providers.dart';
import '../../domain/models.dart';
import '../../domain/repositories/repositories_provider.dart';
import 'operational_typography.dart';
import 'widgets/civil_date_field.dart';
import 'widgets/passage_financial_summary.dart';
import 'widgets/payment_beneficiaries_editor.dart';
import 'widgets/payment_destination_banner.dart';

class PassageFormPage extends ConsumerStatefulWidget {
  final String eventId;
  final String? passageId;

  const PassageFormPage({super.key, required this.eventId, this.passageId});

  bool get isEditing => passageId != null;

  @override
  ConsumerState<PassageFormPage> createState() => _PassageFormPageState();
}

class _Draft {
  String? id;
  String? responsiblePassengerId;
  final name = TextEditingController();
  final document = TextEditingController();
  final responsible = TextEditingController();
  String? documentType = 'CPF';
  DateTime? birthDate;
  PassengerCategory category = PassengerCategory.adult;

  /// Categoria persistida ao carregar (edição); null em rascunhos novos.
  PassengerCategory? originalCategory;

  /// Nascimento persistido ao carregar (edição); null em rascunhos novos.
  DateTime? originalBirthDate;
  final Set<String> dayIds = {};
  bool wantsBirthDate = false;

  void dispose() {
    name.dispose();
    document.dispose();
    responsible.dispose();
  }
}

class _PassageFormPageState extends ConsumerState<PassageFormPage> {
  int _draftIdSeq = 0;
  final _buyer = TextEditingController();
  int _paidCents = 0;
  final _receipt = TextEditingController();
  PaymentMethod _method = PaymentMethod.pix;
  final _drafts = <_Draft>[];
  bool _saving = false;
  bool _loaded = false;
  int? _initialPaidCents;
  List<String> _existingReceiptNotes = const [];
  List<String> _existingReceiptPaths = const [];

  /// Criação: única data de negócio (registro = pagamento inicial, se houver).
  CivilDate _registrationDate = CivilDate.fromLocalDateTime(DateTime.now());
  CivilDate? _existingRegistrationDate;
  List<PaymentCellSelection> _paymentSelections = const [];

  /// F-R2.2: falso enquanto alguma célula selecionada estiver acima do limite.
  bool _paymentDestinationsValid = true;

  /// Novos arquivos gravados no storage, ainda não confirmados no salvamento.
  final List<ReceiptFileInfo> _pendingAttachments = [];

  /// Paths existentes marcados para remoção — só efetivados após salvar.
  final Set<String> _pathsMarkedForRemoval = {};
  bool _orphansDiscarded = false;

  /// Libera o PopScope para saídas intencionais (salvar/cancelar/voltar).
  bool _allowPop = false;

  @override
  void initState() {
    super.initState();
    if (widget.isEditing) {
      _loadExisting();
    } else {
      _drafts.add(_newDraft());
      // Dia único: associação após o 1º frame (precisa do store/dias).
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || widget.isEditing) return;
        final days = ref.read(localStoreProvider).daysForEvent(widget.eventId);
        _ensureSingleDayAssociation(days, notify: true);
      });
    }
    _loaded = true;
  }

  Future<void> _loadExisting() async {
    final passagesRepo = ref.read(passagesRepositoryProvider);
    final passengersRepo = ref.read(passengersRepositoryProvider);
    final passage = await passagesRepo.getPassage(widget.passageId!);
    if (passage == null || passage.eventId != widget.eventId || !mounted) {
      return;
    }
    setState(() {
      _buyer.text = passage.buyerName;
      _method = passage.paymentMethod;
      _initialPaidCents = passage.paidCents;
      _existingReceiptNotes = List<String>.from(passage.receiptNotes);
      _existingReceiptPaths = List<String>.from(passage.receiptPaths);
      _existingRegistrationDate = passage.registrationDate;
      _paidCents = passage.paidCents;
      _drafts.clear();
    });
    final allPassengers = await passengersRepo.listPassengers(widget.eventId);
    final passengerMap = {for (final p in allPassengers) p.id: p};
    for (final id in passage.passengerIds) {
      final p = passengerMap[id];
      if (p == null) continue;
      final d = _Draft()
        ..id = p.id
        ..documentType = p.documentType ?? 'CPF'
        ..birthDate = p.birthDate
        ..category = p.category
        ..originalCategory = p.category
        ..originalBirthDate = p.birthDate
        ..responsiblePassengerId = p.responsiblePassengerId
        ..wantsBirthDate =
            p.birthDate != null || p.category == PassengerCategory.colo;
      d.name.text = p.name;
      d.document.text = p.documentNumber ?? '';
      d.responsible.text = p.responsibleName ?? '';
      d.dayIds.addAll(p.dayIds);
      _drafts.add(d);
    }
    if (_drafts.isEmpty) {
      _drafts.add(_newDraft()); // edição: não força dia único
    }
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    // Best-effort: se o formulário for descartado sem PopScope, limpa órfãos.
    if (!_orphansDiscarded) {
      _discardPendingOrphans();
    }
    _buyer.dispose();
    _receipt.dispose();
    for (final d in _drafts) {
      d.dispose();
    }
    super.dispose();
  }

  List<String> get _keptExistingPaths => _existingReceiptPaths
      .where((p) => !_pathsMarkedForRemoval.contains(p))
      .toList();

  List<String> get _effectiveReceiptPaths {
    final kept = _keptExistingPaths;
    final pending = _pendingAttachments.map((a) => a.path);
    final result = <String>[...kept];
    for (final p in pending) {
      if (!result.contains(p)) result.add(p);
    }
    return result;
  }

  Future<void> _discardPendingOrphans() async {
    if (_orphansDiscarded) return;
    _orphansDiscarded = true;
    final paths = _pendingAttachments.map((a) => a.path).toList();
    _pendingAttachments.clear();
    for (final path in paths) {
      try {
        await ReceiptStorageService.deleteReceipt(path);
      } catch (_) {}
    }
  }

  List<PassengerDraft> _buildDrafts() {
    return _drafts
        .map(
          (d) => PassengerDraft(
            id: d.id,
            name: d.name.text,
            documentType: d.documentType,
            documentNumber: d.document.text.trim().isEmpty
                ? null
                : d.document.text.trim(),
            birthDate: d.birthDate,
            category: d.category,
            responsibleName: d.responsible.text.trim().isEmpty
                ? null
                : d.responsible.text.trim(),
            responsiblePassengerId: d.responsiblePassengerId,
            dayIds: d.dayIds.toList(),
          ),
        )
        .toList();
  }

  bool _draftIsPaying(_Draft d, TransportEvent event) =>
      PassengerDomain.isPayingPassenger(
        d.category,
        birthDate: d.birthDate,
        eventDate: PassengerDomain.eventReferenceDate(event),
        minimumPayingAge: event.minimumPayingAge,
      );

  String? _coloChargeWarning(_Draft d, TransportEvent event) =>
      PassengerDomain.coloFareChargeWarning(
        category: d.category,
        birthDate: d.birthDate,
        eventDate: PassengerDomain.eventReferenceDate(event),
        minimumPayingAge: event.minimumPayingAge,
      );

  int _expectedCentsForDrafts(TransportEvent event) {
    var total = 0;
    for (final d in _drafts) {
      total += DomainCalculations.calculatePassengerDueCents(
        selectedDaysCount: d.dayIds.length,
        dailyFareCents: event.dailyFareCents,
        isPayingPassenger: _draftIsPaying(d, event),
      );
    }
    return total;
  }

  int _coloPassengerCount() =>
      _drafts.where((d) => d.category == PassengerCategory.colo).length;

  int _payingPassengerCount(TransportEvent event) =>
      _drafts.where((d) => _draftIsPaying(d, event)).length;

  /// Em evento de um dia, garante associação automática (criação apenas).
  /// Pode ser chamado no `build` (sem [notify]) ou após ações do usuário.
  void _ensureSingleDayAssociation(List<EventDay> days, {bool notify = false}) {
    if (widget.isEditing || days.length != 1) return;
    final onlyId = days.single.id;
    var changed = false;
    for (final d in _drafts) {
      if (d.dayIds.length == 1 && d.dayIds.contains(onlyId)) continue;
      d.dayIds
        ..clear()
        ..add(onlyId);
      changed = true;
    }
    if (changed && notify && mounted) setState(() {});
  }

  _Draft _newDraft({List<EventDay> days = const []}) {
    final d = _Draft()..id = 'draft_${++_draftIdSeq}';
    if (!widget.isEditing && days.length == 1) {
      d.dayIds.add(days.single.id);
    }
    return d;
  }

  List<_Draft> _eligibleColoResponsibles(int coloIndex) {
    final colo = _drafts[coloIndex];
    final selfId = colo.id;
    return _drafts.where((d) {
      if (d.category == PassengerCategory.colo) return false;
      if (selfId != null && d.id == selfId) return false;
      if (colo.dayIds.isEmpty) return true;
      return colo.dayIds.every(d.dayIds.contains);
    }).toList();
  }

  Passenger? _draftAsPassenger(_Draft d) {
    final id = d.id?.trim();
    if (id == null || id.isEmpty) return null;
    return Passenger(
      id: id,
      eventId: widget.eventId,
      passageId: widget.passageId ?? '',
      name: d.name.text.trim(),
      category: d.category,
      dayIds: d.dayIds.toList(),
    );
  }

  String? _validateColoDraftsClientSide() {
    for (var i = 0; i < _drafts.length; i++) {
      final d = _drafts[i];
      if (d.category != PassengerCategory.colo) continue;
      final label = d.name.text.trim().isEmpty ? 'Colo' : d.name.text.trim();
      final fieldsErr = PassengerDomain.validateColoRequiredFields(
        birthDate: d.birthDate,
        documentType: d.documentType,
        documentNumber: d.document.text.trim().isEmpty
            ? null
            : d.document.text.trim(),
      );
      if (fieldsErr != null) return '$label: $fieldsErr';
      final coloId = d.id ?? 'draft_$i';
      Passenger? responsible;
      final rid = d.responsiblePassengerId?.trim();
      if (rid != null) {
        for (var j = 0; j < _drafts.length; j++) {
          if (j == i) continue;
          final other = _drafts[j];
          if (other.id == rid) {
            responsible = _draftAsPassenger(other);
            break;
          }
        }
      }
      final eligible = _eligibleColoResponsibles(i);
      if (eligible.isEmpty) {
        return '$label: cadastre antes um passageiro pagante na mesma passagem '
            'com os dias necessários para servir de responsável do Colo.';
      }
      if (d.responsiblePassengerId == null ||
          d.responsiblePassengerId!.trim().isEmpty) {
        return '$label: selecione o responsável do Colo.';
      }
      final linkErr = PassengerDomain.validateColoResponsibleLink(
        coloPassengerId: coloId,
        responsiblePassengerId: d.responsiblePassengerId,
        coloDayIds: d.dayIds.toList(),
        responsible: responsible,
        expectedPassageId: widget.isEditing ? widget.passageId : null,
      );
      if (linkErr != null) return '$label: $linkErr';
    }
    return null;
  }

  /// Pendências por passageiro/dia do rascunho (criação, sem histórico).
  Map<String, int> _createPendingByKey(TransportEvent event) {
    return PaymentDestinationPlanner.pendingByPassengerDay(
      candidates: [
        for (var i = 0; i < _drafts.length; i++)
          (
            ref: 'draft:$i',
            dayIds: _drafts[i].dayIds.toList(),
            isPayingPassenger: _draftIsPaying(_drafts[i], event),
          ),
      ],
      dailyFareCents: event.dailyFareCents,
      alreadyAllocatedByKey: const {},
    );
  }

  PaymentDestinationPlan _createDestinationPlan({
    required TransportEvent event,
    required int receivedNowCents,
  }) {
    return PaymentDestinationPlanner.plan(
      receivedNowCents: receivedNowCents,
      pendingByKey: _createPendingByKey(event),
      hasAmbiguousHistory: false,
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

  Future<void> _onRemovePassengerPressed(int index) async {
    if (_saving || index < 0 || index >= _drafts.length) return;
    final draft = _drafts[index];

    // Passageiro ainda não persistido: só remove o draft.
    if (draft.id == null || !widget.isEditing || widget.passageId == null) {
      setState(() => _drafts.removeAt(index).dispose());
      return;
    }

    final isLocal = ref.read(backendModeProvider) == BackendMode.local;
    if (!isLocal) {
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Remoção indisponível'),
          content: const Text(
            'A remoção segura de passageiros ainda não está disponível '
            'no modo remoto.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Entendi'),
            ),
          ],
        ),
      );
      return;
    }

    final store = ref.read(localStoreProvider);
    final impact = store.describePassengerRemovalImpact(
      passageId: widget.passageId!,
      passengerId: draft.id!,
    );
    if (impact == null) {
      await showStoreMessage(
        context,
        const StoreResult.error('Passageiro ou passagem não encontrados.'),
      );
      return;
    }

    if (!impact.canRemove) {
      await _showRemovalBlockedDialog(impact);
      return;
    }

    final confirmed = await _showRemovalConfirmDialog(impact);
    if (!confirmed || !mounted) return;

    setState(() => _saving = true);
    final passageBefore = store.passageById(widget.passageId!);
    final passengersBefore = passageBefore == null
        ? const <Passenger>[]
        : passageBefore.passengerIds
              .map(store.passengerById)
              .whereType<Passenger>()
              .toList();
    final allocationsBefore = List<Allocation>.from(
      store
          .allocationsForEvent(widget.eventId, activeOnly: false)
          .where((a) => a.passengerId == draft.id),
    );
    final allocationIds = allocationsBefore.map((a) => a.id).toSet();
    final checkInsBefore = store.checkIns
        .where((c) => allocationIds.contains(c.allocationId))
        .toList();

    final outcome = await ref
        .read(passagesRepositoryProvider)
        .removePassengerFromPassage(
          passageId: widget.passageId!,
          passengerId: draft.id!,
        );

    if (!outcome.result.ok) {
      if (mounted) {
        setState(() => _saving = false);
        await showStoreMessage(context, outcome.result);
      }
      return;
    }

    await store.flushPersist();
    if (!mounted) return;

    if (store.lastPersistError != null && passageBefore != null) {
      store.revertPassageInMemory(
        passage: passageBefore,
        passengersSnapshot: passengersBefore,
        allocationsToRestore: allocationsBefore,
        checkInsToRestore: checkInsBefore,
      );
      setState(() => _saving = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            store.lastPersistError ??
                'Não foi possível gravar a remoção. Nada foi confirmado.',
          ),
        ),
      );
      await _loadExisting();
      return;
    }

    final failedDeletes = <String>[];
    for (final path in outcome.orphanReceiptCandidates) {
      if (store.isReceiptPathReferenced(path)) continue;
      try {
        await ReceiptStorageService.deleteReceipt(path);
      } catch (_) {
        failedDeletes.add(path.split(RegExp(r'[\\/]')).last);
      }
    }

    if (!mounted) return;
    setState(() {
      _saving = false;
      if (index < _drafts.length && _drafts[index].id == draft.id) {
        _drafts.removeAt(index).dispose();
      } else {
        final i = _drafts.indexWhere((d) => d.id == draft.id);
        if (i >= 0) _drafts.removeAt(i).dispose();
      }
    });

    await showStoreMessage(context, outcome.result);
    if (failedDeletes.isNotEmpty && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Passageiro removido, mas a limpeza de arquivos ficou pendente: '
            '${failedDeletes.join(', ')}.',
          ),
        ),
      );
    }
  }

  Future<void> _showRemovalBlockedDialog(PassengerRemovalImpact impact) async {
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remoção bloqueada'),
        content: SingleChildScrollView(
          child: Text(impact.blockMessages.join('\n\n')),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Entendi'),
          ),
        ],
      ),
    );
  }

  Future<bool> _showRemovalConfirmDialog(PassengerRemovalImpact impact) async {
    final exclusiveLines = impact.exclusiveRecords
        .map((r) {
          final date = r.paymentDate?.value ?? 'sem data';
          final payer = r.payerNameSnapshot?.trim().isNotEmpty == true
              ? r.payerNameSnapshot!
              : 'não informado';
          final receipt = r.receiptPath != null && r.receiptPath!.isNotEmpty
              ? 'com comprovante'
              : 'sem comprovante';
          return '• ${AppFormatters.cents(r.amountCents)} · ${r.method.label} · '
              '$date · pagador $payer · $receipt · '
              'passageiro ${impact.passengerName}';
        })
        .join('\n');

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Confirmar remoção do passageiro'),
        content: SingleChildScrollView(
          child: Text(
            'Passageiro: ${impact.passengerName}\n'
            'Passagem: ${impact.buyerName}\n'
            'Dias: ${impact.dayIds.isEmpty ? 'nenhum' : impact.dayIds.join(', ')}\n'
            'Valor esperado: ${AppFormatters.cents(impact.expectedCents)}\n'
            'Pagamentos exclusivos a remover: ${impact.exclusivePaymentCount}\n'
            'Valor que deixa os recebimentos: '
            '${AppFormatters.cents(impact.paidCentsToSubtract)}\n'
            '${impact.receiptPathsToMaybeDelete.isEmpty ? '' : 'Comprovantes a verificar após gravação: ${impact.receiptPathsToMaybeDelete.length}\n'}'
            '${exclusiveLines.isEmpty ? '' : '\nTransações exclusivas:\n$exclusiveLines\n'}'
            '\nEsta ação é irreversível após a confirmação.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Confirmar remoção'),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  String? _categoryChangeImpactMessage(TransportEvent event) {
    final lines = <String>[];
    final eventDate = PassengerDomain.eventReferenceDate(event);
    for (final d in _drafts) {
      final original = d.originalCategory;
      if (original == null) continue;
      final wasPaying = PassengerDomain.isPayingPassenger(
        original,
        birthDate: d.originalBirthDate ?? d.birthDate,
        eventDate: eventDate,
        minimumPayingAge: event.minimumPayingAge,
      );
      final willPay = _draftIsPaying(d, event);
      if (wasPaying == willPay && original == d.category) continue;
      if (wasPaying == willPay) continue;
      final name = d.name.text.trim().isEmpty
          ? 'Passageiro'
          : d.name.text.trim();
      final before = DomainCalculations.calculatePassengerDueCents(
        selectedDaysCount: d.dayIds.length,
        dailyFareCents: event.dailyFareCents,
        isPayingPassenger: wasPaying,
      );
      final after = DomainCalculations.calculatePassengerDueCents(
        selectedDaysCount: d.dayIds.length,
        dailyFareCents: event.dailyFareCents,
        isPayingPassenger: willPay,
      );
      lines.add(
        '$name: ${original.label} → ${d.category.label} '
        '(esperado ${AppFormatters.cents(before)} → '
        '${AppFormatters.cents(after)}).',
      );
    }
    if (lines.isEmpty) return null;
    return 'A mudança de categoria altera o valor esperado da passagem. '
        'Recebimentos e destinações já registrados não serão '
        'redistribuídos automaticamente.\n\n${lines.join('\n')}';
  }

  Future<bool> _confirmCategoryChangeImpact(TransportEvent event) async {
    final message = _categoryChangeImpactMessage(event);
    if (message == null) return true;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Mudança de categoria'),
        content: SingleChildScrollView(child: Text(message)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Continuar'),
          ),
        ],
      ),
    );
    return ok ?? false;
  }

  Future<void> _save({bool bypass = false}) async {
    if (_saving) return;
    final coloClientErr = _validateColoDraftsClientSide();
    if (coloClientErr != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(coloClientErr)));
      return;
    }
    if (widget.isEditing) {
      final eventForCat = ref
          .read(localStoreProvider)
          .eventById(widget.eventId);
      if (eventForCat != null &&
          !await _confirmCategoryChangeImpact(eventForCat)) {
        return;
      }
      if (!mounted) return;
    }
    setState(() => _saving = true);
    final passagesRepo = ref.read(passagesRepositoryProvider);
    final isLocal = ref.read(backendModeProvider) == BackendMode.local;
    final hasReceiptOps =
        _pendingAttachments.isNotEmpty || _pathsMarkedForRemoval.isNotEmpty;

    if (!isLocal && !widget.isEditing) {
      if (mounted) {
        setState(() => _saving = false);
        await showStoreMessage(
          context,
          const StoreResult.error(
            'O cadastro financeiro detalhado (data, quem pagou e '
            'distribuição do pagamento) ainda não está disponível no modo remoto.',
          ),
        );
      }
      return;
    }

    if (!widget.isEditing) {
      final paidCents = _paidCents;
      if (paidCents > 0) {
        final eventForPay = ref
            .read(localStoreProvider)
            .eventById(widget.eventId);
        PaymentDestinationPlan? plan;
        var selections = _paymentSelections;
        if (eventForPay != null) {
          plan = _createDestinationPlan(
            event: eventForPay,
            receivedNowCents: paidCents,
          );
          if (plan.usesAutomaticDestination) {
            selections = _selectionsFromPlan(plan);
            _paymentSelections = selections;
          }
        }

        if (plan?.showsBeneficiaryEditor == true &&
            !_paymentDestinationsValid) {
          if (mounted) {
            setState(() => _saving = false);
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'Corrija os valores destinados que ultrapassam o permitido '
                  'antes de registrar.',
                ),
              ),
            );
          }
          return;
        }

        final allocatedSum = selections.fold<int>(
          0,
          (s, c) => s + c.amountCents,
        );
        if (allocatedSum > paidCents) {
          if (mounted) {
            setState(() => _saving = false);
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'A soma dos valores por passageiro não pode ultrapassar '
                  'o valor recebido.',
                ),
              ),
            );
          }
          return;
        }
        final unallocated = paidCents - allocatedSum;
        final autoOk = plan?.usesAutomaticDestination ?? false;
        if (!autoOk && (unallocated > 0 || selections.isEmpty)) {
          final ok = await confirmDialog(
            context,
            unallocated > 0 && selections.isNotEmpty
                ? 'Há ${AppFormatters.cents(unallocated)} ainda sem indicação '
                      'de passageiro. Esse valor não quitará nenhum '
                      'passageiro/dia. Confirmar mesmo assim?'
                : 'Nenhum passageiro foi selecionado. O pagamento inicial '
                      'será registrado sem indicar passageiros. Confirmar?',
            title: unallocated > 0 && selections.isNotEmpty
                ? 'Parte do valor sem passageiro'
                : 'Pagamento sem indicar passageiros',
          );
          if (!ok) {
            if (mounted) setState(() => _saving = false);
            return;
          }
        }
      }
    }

    // Modo Supabase: RPC remoto ainda não persiste arquivos locais.
    var skipReceiptPersistence = false;
    if (!isLocal && hasReceiptOps) {
      if (!mounted) return;
      final continueWithoutReceipts = await confirmDialog(
        context,
        'O gerenciamento remoto de comprovantes (anexar/excluir arquivos) '
        'ainda não está disponível neste modo. '
        'Deseja salvar as demais alterações da passagem sem modificar os comprovantes?',
        title: 'Comprovantes indisponíveis no modo remoto',
      );
      if (!continueWithoutReceipts) {
        if (mounted) setState(() => _saving = false);
        return;
      }
      // Descarta novos arquivos com confirmação explícita (não silenciosa).
      await _discardPendingOrphans();
      _orphansDiscarded = false;
      _pathsMarkedForRemoval.clear();
      skipReceiptPersistence = true;
      if (mounted) setState(() {});
    }

    final pendingSnapshot = List<ReceiptFileInfo>.from(_pendingAttachments);
    final removalSnapshot = Set<String>.from(_pathsMarkedForRemoval);
    final nextPaths = skipReceiptPersistence ? null : _effectiveReceiptPaths;
    final store = ref.read(localStoreProvider);

    PassageGroup? passageBefore;
    List<Passenger> passengersBefore = const [];
    Set<String>? passageIdsBeforeCreate;

    if (isLocal) {
      if (widget.isEditing) {
        passageBefore = store.passageById(widget.passageId!);
        if (passageBefore != null) {
          passengersBefore = passageBefore.passengerIds
              .map(store.passengerById)
              .whereType<Passenger>()
              .toList();
        }
      } else {
        passageIdsBeforeCreate = store
            .passagesForEvent(widget.eventId)
            .map((p) => p.id)
            .toSet();
      }
    }

    try {
      final passengers = _buildDrafts();
      late StoreResult result;
      if (widget.isEditing) {
        result = await passagesRepo.updatePassage(
          passageId: widget.passageId!,
          eventId: widget.eventId,
          buyerName: _buyer.text,
          method: _method,
          passengers: passengers,
          receiptPaths: nextPaths,
        );
      } else {
        final paidCents = _paidCents;
        final notes = _receipt.text.trim().isEmpty
            ? <String>[]
            : [_receipt.text.trim()];
        final pathsForCreate = nextPaths ?? const <String>[];
        final first = skipReceiptPersistence || pendingSnapshot.isEmpty
            ? null
            : pendingSnapshot.first;
        // Etapa 2.4: um nome e uma data na criação.
        // buyerName = responsável; payerNameSnapshot = o mesmo nome se houver pagamento.
        // Sem payerId inventado. Sem paymentDate se paidCents == 0.
        final responsibleName = _buyer.text.trim();
        final allocations = paidCents > 0
            ? specsFromSelections(_paymentSelections)
            : null;
        result = await passagesRepo.createPassage(
          eventId: widget.eventId,
          buyerName: responsibleName,
          paidCents: paidCents,
          method: _method,
          passengers: passengers,
          receiptNotes: notes,
          receiptPaths: pathsForCreate,
          receiptPath: first?.path,
          receiptFileName: first?.fileName,
          confirmBypass: bypass,
          registrationDate: _registrationDate,
          paymentDate: paidCents > 0 ? _registrationDate : null,
          payerNameSnapshot: paidCents > 0 ? responsibleName : null,
          paymentAllocations: allocations,
        );
        if (result.needsConfirm) {
          if (!mounted) return;
          final ok = await confirmDialog(context, result.message);
          if (ok) {
            result = await passagesRepo.createPassage(
              eventId: widget.eventId,
              buyerName: responsibleName,
              paidCents: paidCents,
              method: _method,
              passengers: passengers,
              receiptNotes: notes,
              receiptPaths: pathsForCreate,
              receiptPath: first?.path,
              receiptFileName: first?.fileName,
              confirmBypass: true,
              registrationDate: _registrationDate,
              paymentDate: paidCents > 0 ? _registrationDate : null,
              payerNameSnapshot: paidCents > 0 ? responsibleName : null,
              paymentAllocations: allocations,
            );
          } else {
            return;
          }
        }
      }

      if (!result.ok) {
        if (mounted) await showStoreMessage(context, result);
        return;
      }

      if (isLocal) {
        await store.flushPersist();
        if (!mounted) return;
        if (store.lastPersistError != null) {
          if (widget.isEditing && passageBefore != null) {
            store.revertPassageInMemory(
              passage: passageBefore,
              passengersSnapshot: passengersBefore,
            );
          } else if (!widget.isEditing && passageIdsBeforeCreate != null) {
            final created = store
                .passagesForEvent(widget.eventId)
                .where((p) => !passageIdsBeforeCreate!.contains(p.id));
            for (final p in created) {
              store.discardUnpersistedPassageInMemory(p.id);
            }
          }
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                store.lastPersistError ??
                    'Não foi possível salvar as alterações. Nada foi confirmado.',
              ),
            ),
          );
          return;
        }

        // Exclusão física somente após persistência bem-sucedida e sem outras refs.
        final failedDeletes = <String>[];
        for (final path in removalSnapshot) {
          if (store.isReceiptPathReferenced(path)) continue;
          try {
            await ReceiptStorageService.deleteReceipt(path);
          } catch (_) {
            failedDeletes.add(path.split(RegExp(r'[\\/]')).last);
          }
        }

        _orphansDiscarded = true;
        _pendingAttachments.clear();
        _pathsMarkedForRemoval.clear();

        if (!mounted) return;
        if (failedDeletes.isNotEmpty) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                widget.isEditing
                    ? 'Passagem atualizada, mas a limpeza de arquivos ficou pendente: '
                          '${failedDeletes.join(', ')}.'
                    : 'Passagem registrada, mas a limpeza de arquivos ficou pendente: '
                          '${failedDeletes.join(', ')}.',
              ),
              duration: const Duration(seconds: 5),
            ),
          );
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                widget.isEditing
                    ? 'Passagem atualizada.'
                    : 'Passagem registrada.',
              ),
            ),
          );
        }
        await _popForm(true);
        return;
      }

      // Backend remoto: demais campos salvos; comprovantes não foram persistidos.
      _orphansDiscarded = true;
      _pendingAttachments.clear();
      _pathsMarkedForRemoval.clear();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            skipReceiptPersistence
                ? (widget.isEditing
                      ? 'Passagem atualizada. Comprovantes não foram alterados no modo remoto.'
                      : 'Passagem registrada. Comprovantes não foram enviados no modo remoto.')
                : (widget.isEditing
                      ? 'Passagem atualizada.'
                      : 'Passagem registrada.'),
          ),
        ),
      );
      await _popForm(true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _pickReceiptFile() async {
    try {
      final info = await ReceiptStorageService.instance.pickReceiptFromFiles();
      if (info != null && mounted) {
        setState(() {
          if (!_pendingAttachments.any((a) => a.path == info.path) &&
              !_existingReceiptPaths.contains(info.path)) {
            _pendingAttachments.add(info);
          }
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Erro ao anexar arquivo: $e')));
      }
    }
  }

  Future<void> _takeReceiptPhoto() async {
    try {
      final info = await ReceiptStorageService.instance.pickReceiptFromCamera();
      if (info != null && mounted) {
        setState(() {
          if (!_pendingAttachments.any((a) => a.path == info.path) &&
              !_existingReceiptPaths.contains(info.path)) {
            _pendingAttachments.add(info);
          }
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Erro ao capturar foto: $e')));
      }
    }
  }

  Future<void> _removePendingAttachment(ReceiptFileInfo info) async {
    setState(() => _pendingAttachments.removeWhere((a) => a.path == info.path));
    try {
      await ReceiptStorageService.deleteReceipt(info.path);
    } catch (_) {}
  }

  Future<void> _requestRemoveExistingReceipt(String path) async {
    final fileName = path.split(RegExp(r'[\\/]')).last;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) {
        final theme = Theme.of(ctx);
        return AlertDialog(
          title: const Text('Excluir comprovante'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                fileName,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              const Text(
                'Tem certeza de que deseja excluir este comprovante? '
                'Esta ação removerá o anexo da passagem. O pagamento e seu '
                'histórico financeiro serão preservados.',
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppColors.danger),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Excluir comprovante'),
            ),
          ],
        );
      },
    );
    if (confirmed == true && mounted) {
      setState(() => _pathsMarkedForRemoval.add(path));
    }
  }

  Future<void> _popForm([Object? result]) async {
    if (!mounted) return;
    setState(() => _allowPop = true);
    await Future<void>.delayed(Duration.zero);
    if (mounted) Navigator.pop(context, result);
  }

  Future<void> _cancelForm() async {
    await _discardPendingOrphans();
    await _popForm();
  }

  void _applySuggestion(int index, PersonMemory person) {
    final d = _drafts[index];
    d.name.text = person.fullName;
    d.documentType = person.documentType ?? d.documentType;
    d.document.text = person.documentNumber ?? '';
    d.birthDate = person.birthDate;
    d.responsible.text = person.responsibleName ?? '';
    setState(() {});
  }

  Widget _buildReceiptsSection({
    required ThemeData theme,
    required bool isDark,
    required ColorScheme cs,
  }) {
    final kept = _keptExistingPaths;
    return Container(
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
          Row(
            children: [
              const Icon(
                Icons.attach_file_rounded,
                size: 18,
                color: AppColors.primary,
              ),
              const SizedBox(width: AppSpacing.xs),
              Expanded(
                child: Text(
                  'Comprovantes',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            'JPG, PNG ou PDF · máx. 10 MB. Novos arquivos são acumulados aos existentes.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: cs.onSurfaceVariant,
            ),
          ),
          if (kept.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.sm),
            Text(
              'Anexos existentes',
              style: theme.textTheme.labelMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 6),
            ...kept.map(
              (path) => _receiptTile(
                theme: theme,
                isDark: isDark,
                cs: cs,
                path: path,
                fileName: path.split(RegExp(r'[\\/]')).last,
                subtitle: 'Salvo na passagem',
                isPending: false,
              ),
            ),
          ],
          if (_pendingAttachments.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.sm),
            Text(
              'Novos (ainda não salvos)',
              style: theme.textTheme.labelMedium?.copyWith(
                fontWeight: FontWeight.w600,
                color: AppColors.primary,
              ),
            ),
            const SizedBox(height: 6),
            ..._pendingAttachments.map(
              (info) => _receiptTile(
                theme: theme,
                isDark: isDark,
                cs: cs,
                path: info.path,
                fileName: info.fileName,
                subtitle:
                    'Pendente · ${ReceiptStorageService.formatFileSize(info.sizeBytes)}',
                isPending: true,
                bytes: info.bytes,
                onRemovePending: () => _removePendingAttachment(info),
              ),
            ),
          ],
          if (kept.isEmpty && _pendingAttachments.isEmpty) ...[
            const SizedBox(height: AppSpacing.sm),
            Text(
              'Nenhum comprovante anexado.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: cs.onSurfaceVariant,
              ),
            ),
          ],
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              OutlinedButton.icon(
                onPressed: _saving ? null : _takeReceiptPhoto,
                icon: const Icon(Icons.photo_camera_outlined, size: 18),
                label: const Text('Tirar foto'),
              ),
              OutlinedButton.icon(
                onPressed: _saving ? null : _pickReceiptFile,
                icon: const Icon(Icons.attach_file_rounded, size: 18),
                label: const Text('Anexar arquivo'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _receiptTile({
    required ThemeData theme,
    required bool isDark,
    required ColorScheme cs,
    required String path,
    required String fileName,
    required String subtitle,
    required bool isPending,
    Uint8List? bytes,
    VoidCallback? onRemovePending,
  }) {
    final isPdf = fileName.toLowerCase().endsWith('.pdf');
    final typeLabel = isPdf ? 'PDF' : 'Imagem';
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: isDark ? AppColors.surfaceElevatedDark : AppColors.canvasLight,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: isPending
                ? AppColors.primary.withValues(alpha: 0.35)
                : (isDark ? AppColors.borderDark : AppColors.borderLight),
          ),
        ),
        child: Row(
          children: [
            Icon(
              isPdf ? Icons.picture_as_pdf_rounded : Icons.image_rounded,
              color: isPdf ? AppColors.danger : AppColors.primary,
              size: 22,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    fileName,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    '$typeLabel · $subtitle',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Visualizar',
              icon: const Icon(Icons.visibility_outlined, size: 20),
              onPressed: () {
                ReceiptViewModal.show(
                  context: context,
                  filePath: path,
                  fileName: fileName,
                  bytes: bytes,
                );
              },
            ),
            IconButton(
              tooltip: isPending ? 'Remover anexo' : 'Excluir comprovante',
              icon: const Icon(
                Icons.delete_outline_rounded,
                size: 20,
                color: AppColors.danger,
              ),
              onPressed: _saving
                  ? null
                  : () {
                      if (isPending) {
                        onRemovePending?.call();
                      } else {
                        _requestRemoveExistingReceipt(path);
                      }
                    },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildExpectedSummaryCard({
    required TransportEvent event,
    required int expectedCents,
    required int receivedNowCents,
  }) {
    return PassageFinancialSummaryPanel(
      panelKey: const ValueKey('passage-section-expected-summary'),
      data: PassageFinancialSummaryData.forCreate(
        expectedCents: expectedCents,
        receivedNowCents: receivedNowCents,
        payingPassengerCount: _payingPassengerCount(event),
        coloPassengerCount: _coloPassengerCount(),
        dailyFareCents: event.dailyFareCents,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final store = ref.watch(localStoreProvider);
    final days = store.daysForEvent(widget.eventId);
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final cs = theme.colorScheme;

    final missing =
        widget.isEditing &&
        _loaded &&
        store.passageById(widget.passageId!) == null;

    if (missing) {
      return Scaffold(
        appBar: AppBar(title: const Text('Editar passagem')),
        body: const Center(
          child: EmptyState(
            icon: Icons.error_outline,
            title: 'Passagem não encontrada',
            subtitle:
                'Ela pode ter sido removida ou não pertence a este evento.',
          ),
        ),
      );
    }

    final event = store.eventById(widget.eventId);
    if (!widget.isEditing) {
      _ensureSingleDayAssociation(days);
    }
    final expectedPreview = event != null
        ? _expectedCentsForDrafts(event)
        : null;
    final paidNowCents = _paidCents;
    final createPlan = !widget.isEditing && event != null
        ? _createDestinationPlan(event: event, receivedNowCents: paidNowCents)
        : null;
    final showBeneficiaryEditor = createPlan?.showsBeneficiaryEditor ?? false;

    return PopScope(
      canPop: _allowPop,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop) return;
        await _discardPendingOrphans();
        await _popForm(result);
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.isEditing ? 'Editar passagem' : 'Nova passagem'),
        ),
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 780),
            child: ListView(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: AppSpacing.md,
              ),
              children: [
                // Seção 1: Responsável pela passagem
                Container(
                  padding: const EdgeInsets.all(AppSpacing.md),
                  decoration: BoxDecoration(
                    color: isDark
                        ? AppColors.surfaceDark
                        : AppColors.surfaceLight,
                    borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
                    border: Border.all(
                      color: isDark
                          ? AppColors.borderDark
                          : AppColors.borderLight,
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(
                            Icons.person_outline_rounded,
                            size: 18,
                            color: AppColors.primary,
                          ),
                          const SizedBox(width: AppSpacing.xs),
                          Expanded(
                            child: Text(
                              widget.isEditing
                                  ? 'Responsável pela passagem'
                                  : 'Registro da passagem',
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      TextField(
                        controller: _buyer,
                        enabled: !_saving,
                        decoration: InputDecoration(
                          labelText: widget.isEditing
                              ? 'Comprador / responsável da passagem'
                              : 'Quem pagou?',
                          helperText: widget.isEditing
                              ? null
                              : 'Responsável da passagem e pagador do '
                                    'pagamento inicial, se houver',
                          prefixIcon: const Icon(
                            Icons.badge_outlined,
                            size: 20,
                          ),
                        ),
                      ),
                      const SizedBox(height: AppSpacing.sm),
                      if (!widget.isEditing) ...[
                        CivilDateField(
                          key: const ValueKey('passage-create-business-date'),
                          label: 'Data',
                          value: _registrationDate,
                          enabled: !_saving,
                          helperText:
                              'Registro da passagem e do pagamento inicial, '
                              'se houver',
                          onChanged: (d) =>
                              setState(() => _registrationDate = d),
                        ),
                        if (event != null &&
                            event.isAfterPassageDeadline(
                              _registrationDate,
                            )) ...[
                          const SizedBox(height: AppSpacing.xs),
                          Text(
                            key: const ValueKey('passage-deadline-late-hint'),
                            'Esta data está após o prazo de receber passagens.',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: AppColors.warning,
                            ),
                          ),
                        ],
                      ] else if (_existingRegistrationDate != null) ...[
                        InputDecorator(
                          decoration: const InputDecoration(
                            labelText: 'Data do cadastro',
                            prefixIcon: Icon(
                              Icons.calendar_today_outlined,
                              size: 20,
                            ),
                          ),
                          child: Text(
                            AppFormatters.date(
                              _existingRegistrationDate!.asLocalDateTime,
                            ),
                          ),
                        ),
                      ] else ...[
                        Text(
                          'Cadastro legado: data de negócio não registrada.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                      ],
                      if (widget.isEditing) ...[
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
                                (m) => DropdownMenuItem(
                                  value: m,
                                  child: Text(m.label),
                                ),
                              )
                              .toList(),
                          onChanged: _saving
                              ? null
                              : (v) => setState(() => _method = v ?? _method),
                        ),
                      ],
                    ],
                  ),
                ),

                const SizedBox(height: AppSpacing.md),

                // Edição: histórico financeiro (inalterado).
                if (widget.isEditing) ...[
                  Container(
                    padding: const EdgeInsets.all(AppSpacing.md),
                    decoration: BoxDecoration(
                      color: isDark
                          ? AppColors.surfaceDark
                          : AppColors.surfaceLight,
                      borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
                      border: Border.all(
                        color: isDark
                            ? AppColors.borderDark
                            : AppColors.borderLight,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(
                              Icons.account_balance_wallet_outlined,
                              size: 18,
                              color: AppColors.primary,
                            ),
                            const SizedBox(width: AppSpacing.xs),
                            Expanded(
                              child: Text(
                                'Histórico financeiro',
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        Wrap(
                          spacing: AppSpacing.md,
                          runSpacing: AppSpacing.sm,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: AppSpacing.md,
                                vertical: AppSpacing.xs,
                              ),
                              decoration: BoxDecoration(
                                color: AppColors.success.withValues(
                                  alpha: 0.08,
                                ),
                                borderRadius: BorderRadius.circular(
                                  AppSpacing.radiusMd,
                                ),
                                border: Border.all(
                                  color: AppColors.success.withValues(
                                    alpha: 0.2,
                                  ),
                                ),
                              ),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Já recebido',
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: AppColors.success,
                                    ),
                                  ),
                                  Text(
                                    AppFormatters.cents(_initialPaidCents ?? 0),
                                    style: theme.textTheme.titleMedium
                                        ?.copyWith(
                                          fontWeight: FontWeight.w800,
                                          color: AppColors.success,
                                        ),
                                  ),
                                ],
                              ),
                            ),
                            if (expectedPreview != null)
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: AppSpacing.md,
                                  vertical: AppSpacing.xs,
                                ),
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
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      'Valor esperado (recalculado)',
                                      style: theme.textTheme.labelSmall
                                          ?.copyWith(
                                            color: cs.onSurfaceVariant,
                                          ),
                                    ),
                                    Text(
                                      AppFormatters.cents(expectedPreview),
                                      style: theme.textTheme.titleMedium
                                          ?.copyWith(
                                            fontWeight: FontWeight.w800,
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          'O valor já recebido não é alterado aqui. Use “Registrar pagamento” na lista para novos recebimentos.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
                        ),
                        if (_existingReceiptNotes.isNotEmpty) ...[
                          const SizedBox(height: AppSpacing.sm),
                          Text(
                            'Notas de comprovante registradas:',
                            style: theme.textTheme.labelMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          ..._existingReceiptNotes.map(
                            (n) => Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text(
                                    '• ',
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  Expanded(
                                    child: Text(
                                      n,
                                      style: theme.textTheme.bodySmall,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  _buildReceiptsSection(theme: theme, isDark: isDark, cs: cs),
                  const SizedBox(height: AppSpacing.md),
                ],

                // Quem viaja (criação: antes do pagamento; edição: após histórico).
                KeyedSubtree(
                  key: const ValueKey('passage-section-passengers'),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final narrow = constraints.maxWidth < 420;
                      final titleStyle = theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                      );
                      final badge = Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.primary.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          '${_drafts.length}',
                          style: OperationalTypography.meta(
                            theme.textTheme,
                            color: AppColors.primary,
                            weight: FontWeight.w700,
                          ),
                        ),
                      );
                      final addBtn = FilledButton.tonalIcon(
                        onPressed: _saving
                            ? null
                            : () => setState(
                                () => _drafts.add(_newDraft(days: days)),
                              ),
                        icon: const Icon(Icons.person_add_outlined, size: 18),
                        label: const Text('Passageiro'),
                      );
                      if (narrow) {
                        return Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              children: [
                                const Icon(
                                  Icons.groups_outlined,
                                  size: 20,
                                  color: AppColors.primary,
                                ),
                                const SizedBox(width: AppSpacing.xs),
                                Expanded(
                                  child: Text(
                                    'Quem viaja',
                                    style: titleStyle,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                                const SizedBox(width: AppSpacing.xs),
                                badge,
                              ],
                            ),
                            const SizedBox(height: AppSpacing.xs),
                            Align(
                              alignment: Alignment.centerRight,
                              child: addBtn,
                            ),
                          ],
                        );
                      }
                      return Row(
                        children: [
                          const Icon(
                            Icons.groups_outlined,
                            size: 20,
                            color: AppColors.primary,
                          ),
                          const SizedBox(width: AppSpacing.xs),
                          Expanded(
                            child: Text(
                              'Quem viaja',
                              style: titleStyle,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: AppSpacing.xs),
                          badge,
                          const SizedBox(width: AppSpacing.xs),
                          addBtn,
                        ],
                      );
                    },
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),

                ...List.generate(_drafts.length, (i) {
                  final d = _drafts[i];
                  final suggestions = store.suggestPeople(d.name.text);
                  return Container(
                    margin: const EdgeInsets.only(bottom: AppSpacing.md),
                    padding: const EdgeInsets.all(AppSpacing.md),
                    decoration: BoxDecoration(
                      color: isDark
                          ? AppColors.surfaceDark
                          : AppColors.surfaceLight,
                      borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
                      border: Border.all(
                        color: isDark
                            ? AppColors.borderDark
                            : AppColors.borderLight,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 26,
                              height: 26,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: AppColors.primary.withValues(alpha: 0.1),
                                shape: BoxShape.circle,
                              ),
                              child: Text(
                                '${i + 1}',
                                style: OperationalTypography.secondary(
                                  theme.textTheme,
                                  color: AppColors.primary,
                                  weight: FontWeight.w700,
                                ),
                              ),
                            ),
                            const SizedBox(width: AppSpacing.sm),
                            Text(
                              'Passageiro ${i + 1}',
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const Spacer(),
                            if (_drafts.length > 1)
                              IconButton(
                                tooltip: 'Remover passageiro',
                                onPressed: _saving
                                    ? null
                                    : () => _onRemovePassengerPressed(i),
                                icon: const Icon(
                                  Icons.delete_outline,
                                  color: AppColors.danger,
                                ),
                              ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        TextField(
                          controller: d.name,
                          enabled: !_saving,
                          decoration: const InputDecoration(
                            labelText: 'Nome completo',
                            prefixIcon: Icon(Icons.person_outline, size: 20),
                          ),
                          onChanged: (_) => setState(() {}),
                        ),
                        if (suggestions.isNotEmpty) ...[
                          const SizedBox(height: AppSpacing.xs),
                          Wrap(
                            spacing: 8,
                            children: suggestions
                                .map(
                                  (p) => ActionChip(
                                    avatar: const Icon(
                                      Icons.history_rounded,
                                      size: 16,
                                    ),
                                    label: Text('Usar ${p.fullName}'),
                                    onPressed: _saving
                                        ? null
                                        : () => _applySuggestion(i, p),
                                  ),
                                )
                                .toList(),
                          ),
                        ],
                        const SizedBox(height: AppSpacing.sm),
                        DropdownButtonFormField<PassengerCategory>(
                          initialValue: d.category,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Categoria',
                            prefixIcon: Icon(Icons.category_outlined, size: 20),
                          ),
                          items: PassengerCategory.values
                              .map(
                                (c) => DropdownMenuItem(
                                  value: c,
                                  child: Text(c.label),
                                ),
                              )
                              .toList(),
                          onChanged: _saving
                              ? null
                              : (v) => setState(() {
                                  final wasColo =
                                      d.category == PassengerCategory.colo;
                                  final next = v ?? d.category;
                                  d.category = next;
                                  if (next == PassengerCategory.colo) {
                                    d.wantsBirthDate = true;
                                    d.responsible.clear();
                                  } else if (wasColo) {
                                    d.responsiblePassengerId = null;
                                  }
                                }),
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        Row(
                          children: [
                            Expanded(
                              flex: 2,
                              child: DropdownButtonFormField<String>(
                                initialValue: d.documentType,
                                isExpanded: true,
                                decoration: const InputDecoration(
                                  labelText: 'Tipo Doc.',
                                ),
                                items: const ['CPF', 'RG', 'Certidão', 'Outro']
                                    .map(
                                      (e) => DropdownMenuItem(
                                        value: e,
                                        child: Text(e),
                                      ),
                                    )
                                    .toList(),
                                onChanged: _saving
                                    ? null
                                    : (v) => setState(() => d.documentType = v),
                              ),
                            ),
                            const SizedBox(width: AppSpacing.sm),
                            Expanded(
                              flex: 3,
                              child: TextField(
                                controller: d.document,
                                enabled: !_saving,
                                inputFormatters: [
                                  DocumentInputFormatter(
                                    documentType: d.documentType,
                                  ),
                                ],
                                decoration: InputDecoration(
                                  labelText:
                                      d.category == PassengerCategory.colo
                                      ? 'Número (obrigatório)'
                                      : 'Número (pode ficar pendente)',
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        Builder(
                          builder: (context) {
                            final isMinor =
                                d.category == PassengerCategory.minor;
                            final isColo = d.category == PassengerCategory.colo;
                            final showBirthDate =
                                isMinor ||
                                isColo ||
                                d.birthDate != null ||
                                d.wantsBirthDate;

                            if (!showBirthDate) {
                              return Align(
                                alignment: Alignment.centerLeft,
                                child: TextButton.icon(
                                  icon: const Icon(
                                    Icons.cake_outlined,
                                    size: 16,
                                  ),
                                  label: const Text(
                                    'Informar data de nascimento (opcional)',
                                  ),
                                  onPressed: _saving
                                      ? null
                                      : () => setState(
                                          () => d.wantsBirthDate = true,
                                        ),
                                ),
                              );
                            }

                            return Material(
                              color: Colors.transparent,
                              child: InkWell(
                                borderRadius: BorderRadius.circular(
                                  AppSpacing.radiusMd,
                                ),
                                onTap: _saving
                                    ? null
                                    : () async {
                                        final picked = await showDatePicker(
                                          context: context,
                                          initialDate:
                                              d.birthDate ?? DateTime(2018),
                                          firstDate: DateTime(1920),
                                          lastDate: DateTime.now(),
                                        );
                                        if (picked != null) {
                                          setState(() => d.birthDate = picked);
                                        }
                                      },
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: AppSpacing.md,
                                    vertical: AppSpacing.sm,
                                  ),
                                  decoration: BoxDecoration(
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
                                      const Icon(
                                        Icons.cake_outlined,
                                        color: AppColors.primary,
                                        size: 20,
                                      ),
                                      const SizedBox(width: AppSpacing.sm),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              isColo
                                                  ? 'Data de Nascimento (obrigatório)'
                                                  : 'Data de Nascimento',
                                              style:
                                                  OperationalTypography.primaryInfo(
                                                    theme.textTheme,
                                                  ),
                                            ),
                                            Text(
                                              d.birthDate == null
                                                  ? 'Toque para informar data de nascimento'
                                                  : AppFormatters.date(
                                                      d.birthDate!,
                                                    ),
                                              style: d.birthDate == null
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
                                      if (d.birthDate != null &&
                                          !isMinor &&
                                          !isColo)
                                        IconButton(
                                          icon: const Icon(
                                            Icons.close,
                                            size: 16,
                                          ),
                                          tooltip: 'Remover data',
                                          onPressed: _saving
                                              ? null
                                              : () => setState(() {
                                                  d.birthDate = null;
                                                  d.wantsBirthDate = false;
                                                }),
                                        )
                                      else if (!isColo || d.birthDate == null)
                                        const Icon(
                                          Icons.calendar_today_outlined,
                                          size: 18,
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            );
                          },
                        ),
                        Builder(
                          builder: (context) {
                            final warning = event == null
                                ? null
                                : _coloChargeWarning(d, event);
                            if (warning == null) {
                              return const SizedBox.shrink();
                            }
                            return Padding(
                              padding: const EdgeInsets.only(
                                top: AppSpacing.sm,
                              ),
                              child: Text(
                                key: ValueKey('colo-charge-warning-$i'),
                                warning,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  color: AppColors.danger,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            );
                          },
                        ),
                        if (d.category == PassengerCategory.colo) ...[
                          const SizedBox(height: AppSpacing.sm),
                          Builder(
                            builder: (context) {
                              final eligible = _eligibleColoResponsibles(i);
                              if (eligible.isEmpty) {
                                return Text(
                                  'Cadastre um passageiro pagante (não Colo) na '
                                  'mesma passagem, com os dias necessários, antes '
                                  'de vincular este Colo.',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: AppColors.warning,
                                  ),
                                );
                              }
                              return DropdownButtonFormField<String>(
                                initialValue:
                                    eligible.any(
                                      (e) => e.id == d.responsiblePassengerId,
                                    )
                                    ? d.responsiblePassengerId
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
                                      (e) => DropdownMenuItem(
                                        value: e.id,
                                        child: Text(
                                          e.name.text.trim().isEmpty
                                              ? 'Passageiro'
                                              : e.name.text.trim(),
                                        ),
                                      ),
                                    )
                                    .toList(),
                                onChanged: _saving
                                    ? null
                                    : (v) => setState(
                                        () => d.responsiblePassengerId = v,
                                      ),
                              );
                            },
                          ),
                        ],
                        if (d.category == PassengerCategory.minor ||
                            d.category == PassengerCategory.student) ...[
                          const SizedBox(height: AppSpacing.sm),
                          TextField(
                            controller: d.responsible,
                            enabled: !_saving,
                            decoration: const InputDecoration(
                              labelText: 'Responsável',
                              prefixIcon: Icon(
                                Icons.supervisor_account_outlined,
                                size: 20,
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(height: AppSpacing.sm),
                        Text(
                          days.length == 1 && !widget.isEditing
                              ? 'Dia da viagem'
                              : 'Dias de viagem',
                          style: theme.textTheme.labelMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        if (days.length == 1 && !widget.isEditing)
                          InputChip(
                            avatar: const Icon(Icons.event_available, size: 16),
                            label: Text(
                              days.single.label.isNotEmpty
                                  ? days.single.label
                                  : AppFormatters.date(days.single.date),
                            ),
                            onPressed: null,
                          )
                        else
                          Wrap(
                            spacing: 8,
                            children: days
                                .map(
                                  (day) => FilterChip(
                                    label: Text(day.label),
                                    selected: d.dayIds.contains(day.id),
                                    onSelected: _saving
                                        ? null
                                        : (sel) => setState(() {
                                            if (sel) {
                                              d.dayIds.add(day.id);
                                            } else {
                                              d.dayIds.remove(day.id);
                                            }
                                          }),
                                  ),
                                )
                                .toList(),
                          ),
                      ],
                    ),
                  );
                }),

                // Criação: resumo → pagamento → indicação → comprovante.
                if (!widget.isEditing && event != null) ...[
                  const SizedBox(height: AppSpacing.md),
                  _buildExpectedSummaryCard(
                    event: event,
                    expectedCents: expectedPreview ?? 0,
                    receivedNowCents: paidNowCents,
                  ),
                  const SizedBox(height: AppSpacing.md),
                  Container(
                    key: const ValueKey('passage-section-payment'),
                    padding: const EdgeInsets.all(AppSpacing.md),
                    decoration: BoxDecoration(
                      color: isDark
                          ? AppColors.surfaceDark
                          : AppColors.surfaceLight,
                      borderRadius: BorderRadius.circular(AppSpacing.radiusLg),
                      border: Border.all(
                        color: isDark
                            ? AppColors.borderDark
                            : AppColors.borderLight,
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(
                              Icons.monetization_on_outlined,
                              size: 18,
                              color: AppColors.primary,
                            ),
                            const SizedBox(width: AppSpacing.xs),
                            Expanded(
                              child: Text(
                                'Pagamento inicial',
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        Text(
                          'Opcional. Você pode cadastrar a passagem sem '
                          'registrar pagamento agora.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: cs.onSurfaceVariant,
                          ),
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
                                (m) => DropdownMenuItem(
                                  value: m,
                                  child: Text(m.label),
                                ),
                              )
                              .toList(),
                          onChanged: _saving
                              ? null
                              : (v) => setState(() => _method = v ?? _method),
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        MoneyCentsField(
                          valueCents: _paidCents,
                          enabled: !_saving,
                          labelText: 'Valor recebido agora',
                          textFieldKey: const ValueKey(
                            'passage-paid-money-field',
                          ),
                          onChanged: (cents) =>
                              setState(() => _paidCents = cents),
                        ),
                        if (createPlan != null &&
                            createPlan.mode != PaymentDestinationMode.none) ...[
                          const SizedBox(height: AppSpacing.sm),
                          PaymentDestinationBanner(plan: createPlan),
                        ],
                        const SizedBox(height: AppSpacing.sm),
                        TextField(
                          controller: _receipt,
                          enabled: !_saving,
                          decoration: const InputDecoration(
                            labelText: 'Comprovante (nota / referência)',
                            hintText:
                                'Ex.: PIX 14/10 Banco X — fotos no celular depois',
                            prefixIcon: Icon(
                              Icons.receipt_long_outlined,
                              size: 20,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (showBeneficiaryEditor) ...[
                    const SizedBox(height: AppSpacing.md),
                    PaymentBeneficiariesEditor(
                      candidates: [
                        for (var i = 0; i < _drafts.length; i++)
                          PaymentBeneficiaryCandidate(
                            ref: 'draft:$i',
                            name: _drafts[i].name.text.trim().isEmpty
                                ? 'Passageiro ${i + 1}'
                                : _drafts[i].name.text.trim(),
                            selectableDayIds: _drafts[i].dayIds.toList(),
                            isPayingPassenger: _draftIsPaying(
                              _drafts[i],
                              event,
                            ),
                          ),
                      ],
                      eventDays: days,
                      paymentAmountCents: paidNowCents,
                      alreadyAllocatedByKey: const {},
                      suggestedDueByKey: {
                        for (var i = 0; i < _drafts.length; i++)
                          for (final dayId in _drafts[i].dayIds)
                            PaymentAllocationTotals.key(
                              'draft:$i',
                              dayId,
                            ): _draftIsPaying(_drafts[i], event)
                                ? event.dailyFareCents
                                : 0,
                      },
                      enabled: !_saving,
                      onChanged: (s) => setState(() => _paymentSelections = s),
                      onValidityChanged: (ok) =>
                          setState(() => _paymentDestinationsValid = ok),
                    ),
                  ],
                  const SizedBox(height: AppSpacing.md),
                  _buildReceiptsSection(theme: theme, isDark: isDark, cs: cs),
                ],

                const SizedBox(height: AppSpacing.md),

                // Botões de ação
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: _saving ? null : _cancelForm,
                        child: const Text('Cancelar'),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      flex: 2,
                      child: FilledButton(
                        onPressed:
                            _saving ||
                                (showBeneficiaryEditor &&
                                    !_paymentDestinationsValid)
                            ? null
                            : () => _save(),
                        child: _saving
                            ? const SizedBox(
                                height: 22,
                                width: 22,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : Text(
                                widget.isEditing
                                    ? 'Salvar alterações'
                                    : 'Registrar passagem',
                              ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.lg),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
