import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/core/widgets/ui_bits.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';

class _AllocateProbe extends ConsumerStatefulWidget {
  final String passengerId;
  final String dayId;
  final String vehicleId;

  const _AllocateProbe({
    required this.passengerId,
    required this.dayId,
    required this.vehicleId,
  });

  @override
  ConsumerState<_AllocateProbe> createState() => _AllocateProbeState();
}

class _AllocateProbeState extends ConsumerState<_AllocateProbe> {
  String? _message;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final store = ref.read(localStoreProvider);
      final result = store.allocate(
        passengerId: widget.passengerId,
        vehicleId: widget.vehicleId,
        dayId: widget.dayId,
      );
      if (!mounted) return;
      setState(() => _message = result.message);
      await showStoreMessage(context, result);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(body: Center(child: Text(_message ?? 'aguardando')));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  ({LocalAppStore store, String passengerId}) createUnpaidMaria() {
    final store = LocalAppStore();
    store.signIn(name: 'Carlos', role: UserRole.coordinator);
    final before = store
        .passagesForEvent(SeedData.eventId)
        .map((p) => p.id)
        .toSet();
    expect(
      store
          .createPassage(
            eventId: SeedData.eventId,
            buyerName: 'Maria UI',
            paidCents: 0,
            method: PaymentMethod.pix,
            passengers: const [
              PassengerDraft(
                name: 'Maria UI',
                category: PassengerCategory.adult,
                dayIds: ['day-1'],
              ),
            ],
            confirmBypass: true,
          )
          .ok,
      isTrue,
    );
    final passage = store
        .passagesForEvent(SeedData.eventId)
        .firstWhere((p) => !before.contains(p.id));
    return (store: store, passengerId: passage.passengerIds.first);
  }

  ({LocalAppStore store, String passengerId}) createAmbiguousMaria() {
    final store = LocalAppStore();
    store.signIn(name: 'Carlos', role: UserRole.coordinator);
    final before = store
        .passagesForEvent(SeedData.eventId)
        .map((p) => p.id)
        .toSet();
    final fare = store.eventById(SeedData.eventId)!.dailyFareCents;
    expect(
      store
          .createPassage(
            eventId: SeedData.eventId,
            buyerName: 'Maria Amb',
            paidCents: fare,
            method: PaymentMethod.pix,
            passengers: const [
              PassengerDraft(
                name: 'Maria Amb',
                category: PassengerCategory.adult,
                dayIds: ['day-1'],
              ),
            ],
            confirmBypass: true,
          )
          .ok,
      isTrue,
    );
    final passage = store
        .passagesForEvent(SeedData.eventId)
        .firstWhere((p) => !before.contains(p.id));
    return (store: store, passengerId: passage.passengerIds.first);
  }

  Future<void> pumpProbe(
    WidgetTester tester, {
    required LocalAppStore store,
    required String passengerId,
    Size size = const Size(1280, 900),
    ThemeData? theme,
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final t = theme ?? AppTheme.light;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [localStoreProvider.overrideWith((ref) => store)],
        child: MaterialApp(
          theme: AppTheme.light,
          darkTheme: AppTheme.dark,
          themeMode: t.brightness == Brightness.dark
              ? ThemeMode.dark
              : ThemeMode.light,
          home: _AllocateProbe(
            passengerId: passengerId,
            dayId: 'day-1',
            vehicleId: 'car-1',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('mensagem com passageiro, dia e valor pendente', (tester) async {
    final created = createUnpaidMaria();
    await pumpProbe(
      tester,
      store: created.store,
      passengerId: created.passengerId,
    );
    expect(find.textContaining('Maria UI'), findsWidgets);
    expect(find.textContaining('pendentes'), findsWidgets);
    expect(find.textContaining('Sexta-feira'), findsWidgets);
  });

  testWidgets('mensagem ambígua não inventa valor pendente', (tester) async {
    final created = createAmbiguousMaria();
    await pumpProbe(
      tester,
      store: created.store,
      passengerId: created.passengerId,
    );
    expect(find.textContaining('sem destinação identificada'), findsWidgets);
    expect(find.textContaining('pendentes'), findsNothing);
  });

  testWidgets('temas claro e escuro', (tester) async {
    for (final theme in [AppTheme.light, AppTheme.dark]) {
      final created = createUnpaidMaria();
      await pumpProbe(
        tester,
        store: created.store,
        passengerId: created.passengerId,
        theme: theme,
        size: const Size(430, 900),
      );
      expect(tester.takeException(), isNull);
      expect(find.textContaining('Maria UI'), findsWidgets);
    }
  });

  testWidgets('responsivo 360/430/768/1440', (tester) async {
    for (final size in const [
      Size(360, 800),
      Size(430, 900),
      Size(768, 1024),
      Size(1440, 900),
    ]) {
      final created = createUnpaidMaria();
      await pumpProbe(
        tester,
        store: created.store,
        passengerId: created.passengerId,
        size: size,
      );
      expect(tester.takeException(), isNull);
      expect(find.textContaining('Maria UI'), findsWidgets);
    }
  });
}
