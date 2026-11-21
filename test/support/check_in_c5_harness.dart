import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/check_in_list_query.dart';
import 'package:transport_logistics/features/event/check_in_metrics.dart';
import 'package:transport_logistics/features/event/tabs/check_in_tab.dart';

/// Ambiente de widget para a [CheckInTab] real (Etapa C5 / 2.12).
class CheckInC5Harness {
  CheckInC5Harness(this.store);

  final LocalAppStore store;

  static const eventId = SeedData.eventId;
  static const day1 = 'day-1';
  static const day2 = 'day-2';
  static const bus1 = 'bus-1';
  static const bus2 = 'bus-2';
  static const car1 = 'car-1';

  static LocalAppStore signedCoordinator() {
    final store = LocalAppStore();
    store.signIn(name: 'Coord C5', role: UserRole.coordinator);
    return store;
  }

  static LocalAppStore signedCaptain({required String vehicleId}) {
    final store = LocalAppStore();
    store.signIn(
      name: 'Capitão C5',
      role: UserRole.captain,
      assignedVehicleId: vehicleId,
    );
    return store;
  }

  static LocalAppStore signedHelper({required String vehicleId}) {
    final store = LocalAppStore();
    store.signIn(
      name: 'Ajudante C5',
      role: UserRole.captainHelper,
      assignedVehicleId: vehicleId,
    );
    return store;
  }

  Future<void> pumpTab(
    WidgetTester tester, {
    Size size = const Size(430, 900),
    ThemeData? theme,
    double textScale = 1.0,
    String? initialDayId,
    String? initialVehicleId,
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
    });
    final t = theme ?? AppTheme.light;
    await tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData(
          size: size,
          textScaler: TextScaler.linear(textScale),
        ),
        child: ProviderScope(
          overrides: [localStoreProvider.overrideWith((ref) => store)],
          child: MaterialApp(
            theme: AppTheme.light,
            darkTheme: AppTheme.dark,
            themeMode: t.brightness == Brightness.dark
                ? ThemeMode.dark
                : ThemeMode.light,
            home: Scaffold(
              body: CheckInTab(
                eventId: eventId,
                initialDayId: initialDayId,
                initialVehicleId: initialVehicleId,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// Abre a tela exclusiva via seleção (ou deep-link nos parâmetros de [pumpTab]).
  Future<void> openWorkspace(
    WidgetTester tester, {
    String dayId = day1,
    String vehicleId = bus1,
  }) async {
    final day = store.dayById(dayId)!;
    if (find
        .byKey(const ValueKey('checkin-day-selection'))
        .evaluate()
        .isNotEmpty) {
      await selectDay(tester, day.label);
    }
    if (find
        .byKey(const ValueKey('checkin-vehicle-selection'))
        .evaluate()
        .isNotEmpty) {
      final vehicle = store
          .vehiclesForEvent(eventId)
          .firstWhere((v) => v.id == vehicleId);
      await selectVehicleContaining(tester, vehicle.name);
    }
  }

  ({String passengerId, String allocationId, String passageId}) createPaid({
    required String name,
    required String vehicleId,
    required String dayId,
    PassengerCategory category = PassengerCategory.adult,
    DateTime? birthDate,
    String? responsibleName,
    String? stopId,
    List<String>? dayIds,
  }) {
    final days = dayIds ?? [dayId];
    final fare = store.eventById(eventId)!.dailyFareCents;
    final amount = category == PassengerCategory.minor && birthDate != null
        ? fare
        : fare;
    final before = store.passagesForEvent(eventId).map((p) => p.id).toSet();
    final ok = store.createPassage(
      eventId: eventId,
      buyerName: name,
      paidCents: amount * days.length,
      method: PaymentMethod.pix,
      confirmBypass: true,
      passengers: [
        PassengerDraft(
          name: name,
          category: category,
          birthDate: birthDate,
          responsibleName: responsibleName,
          dayIds: days,
        ),
      ],
      paymentAllocations: [
        for (final d in days)
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: d,
            amountCents: amount,
          ),
      ],
    );
    expect(ok.ok, isTrue, reason: ok.message);
    final passage = store
        .passagesForEvent(eventId)
        .firstWhere((p) => !before.contains(p.id));
    final passengerId = passage.passengerIds.first;
    final alloc = store.allocate(
      passengerId: passengerId,
      vehicleId: vehicleId,
      dayId: dayId,
      stopId: stopId,
    );
    expect(alloc.ok, isTrue, reason: alloc.message);
    final allocationId = store
        .allocationsForVehicleDay(vehicleId, dayId)
        .firstWhere((a) => a.passengerId == passengerId && a.isActive)
        .id;
    return (
      passengerId: passengerId,
      allocationId: allocationId,
      passageId: passage.id,
    );
  }

  Future<void> selectDay(WidgetTester tester, String label) async {
    // Prefer card key when on day selection; fallback to label text.
    final byLabel = find.text(label);
    await tester.ensureVisible(byLabel.first);
    await tester.tap(byLabel.first);
    await tester.pumpAndSettle();
  }

  Future<void> selectVehicleContaining(
    WidgetTester tester,
    String namePart,
  ) async {
    final target = find.textContaining(namePart);
    await tester.ensureVisible(target.first);
    await tester.tap(target.first, warnIfMissed: false);
    await tester.pumpAndSettle();
  }

  Future<void> backToVehicles(WidgetTester tester) async {
    final btn = find.byKey(const ValueKey('checkin-back-vehicles'));
    await tester.ensureVisible(btn);
    await tester.tap(btn);
    await tester.pumpAndSettle();
  }

  Future<void> backToDays(WidgetTester tester) async {
    final btn = find.byKey(const ValueKey('checkin-back-days'));
    await tester.ensureVisible(btn);
    await tester.tap(btn);
    await tester.pumpAndSettle();
  }

  Future<void> search(WidgetTester tester, String query) async {
    final field = find.byType(TextField).first;
    await tester.ensureVisible(field);
    await tester.enterText(field, query);
    await tester.pumpAndSettle();
  }

  Future<void> clearSearch(WidgetTester tester) async {
    await search(tester, '');
  }

  Future<void> expandFiltersIfNeeded(WidgetTester tester) async {
    final toggle = find.byKey(const ValueKey('checkin-filters-toggle'));
    if (toggle.evaluate().isEmpty) return;
    final hideLabel = find.text('Ocultar filtros');
    if (hideLabel.evaluate().isEmpty) {
      await tester.ensureVisible(toggle);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
    }
  }

  Future<void> tapFilterChip(WidgetTester tester, String label) async {
    await expandFiltersIfNeeded(tester);
    final chip = find.widgetWithText(FilterChip, label);
    final target = chip.evaluate().isNotEmpty ? chip : find.text(label);
    await tester.ensureVisible(target.first);
    await tester.tap(target.first);
    await tester.pumpAndSettle();
  }

  Future<void> tapConfirmIfPresent(WidgetTester tester) async {
    final confirm = find.text('Confirmar');
    if (confirm.evaluate().isNotEmpty) {
      await tester.tap(confirm.last);
      await tester.pumpAndSettle();
    }
  }

  Future<void> openSegment(
    WidgetTester tester, {
    required String allocationId,
    required String direction,
  }) async {
    final key = ValueKey(
      direction == 'OUTBOUND'
          ? 'segment-out-$allocationId'
          : 'segment-ret-$allocationId',
    );
    final btn = find.byKey(key);
    await tester.ensureVisible(btn);
    await tester.tap(btn, warnIfMissed: false);
    await tester.pumpAndSettle();
    // Se o item ficou fora da área útil (textScale alto), rola e tenta de novo.
    if (find.text('Compareceu').evaluate().isEmpty &&
        find.text('Cancelar').evaluate().isEmpty) {
      await tester.dragUntilVisible(
        btn,
        find.byType(ListView).last,
        const Offset(0, -80),
      );
      await tester.pumpAndSettle();
      await tester.tap(btn, warnIfMissed: false);
      await tester.pumpAndSettle();
    }
  }

  Future<void> registerAttendedViaUi(
    WidgetTester tester, {
    required String allocationId,
    required String direction,
  }) async {
    await openSegment(tester, allocationId: allocationId, direction: direction);
    final verb = direction == 'OUTBOUND' ? 'Compareceu' : 'Retornou';
    await tester.tap(find.text(verb).last);
    await tester.pumpAndSettle();
    await tapConfirmIfPresent(tester);
    if (find.text('Check-in Antecipado').evaluate().isNotEmpty) {
      await tapConfirmIfPresent(tester);
    }
  }

  Future<void> registerAbsentViaUi(
    WidgetTester tester, {
    required String allocationId,
    required String direction,
  }) async {
    await openSegment(tester, allocationId: allocationId, direction: direction);
    final verb = direction == 'OUTBOUND' ? 'Não embarcou' : 'Não retornou';
    await tester.tap(find.text(verb).last);
    await tester.pumpAndSettle();
    expect(find.text('Confirmar'), findsWidgets);
    await tapConfirmIfPresent(tester);
  }

  Future<void> revertToPendingViaUi(
    WidgetTester tester, {
    required String allocationId,
    required String direction,
  }) async {
    await openSegment(tester, allocationId: allocationId, direction: direction);
    await tester.tap(find.text('Voltar a Pendente'));
    await tester.pumpAndSettle();
    expect(find.text('Confirmar'), findsWidgets);
    await tapConfirmIfPresent(tester);
  }

  CheckInListMetrics metricsFor({
    required String vehicleId,
    required String dayId,
    CheckInListFilter filter = CheckInListFilter.all,
    bool filterMinor = false,
    bool filterStudent = false,
    String? filterStopId,
    String searchQuery = '',
  }) {
    final base = CheckInListQuery.baseForFilter(
      vehicleDayAllocs: store.allocationsForVehicleDay(vehicleId, dayId),
      filter: filter,
    );
    final filtered = CheckInListQuery.applyContentFilters(
      base: base,
      filterMinor: filterMinor,
      filterStudent: filterStudent,
      filterColo: false,
      filterStopId: filterStopId,
      searchQuery: searchQuery,
      passengerById: store.passengerById,
    );
    return CheckInListMetrics.fromDisplayList(
      displayList: filtered,
      store: store,
    );
  }

  void expectNoException(WidgetTester tester) {
    expect(tester.takeException(), isNull);
  }
}
