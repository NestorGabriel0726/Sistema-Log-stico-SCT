import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/theme/app_theme.dart';
import 'package:transport_logistics/core/widgets/money_cents_field.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/events/event_form_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  LocalAppStore signedStore() {
    final store = LocalAppStore();
    store.signIn(name: 'Carlos', role: UserRole.coordinator);
    return store;
  }

  Future<void> openForm(
    WidgetTester tester, {
    required LocalAppStore store,
    TransportEvent? existing,
    Size size = const Size(900, 1600),
  }) async {
    await tester.binding.setSurfaceSize(size);
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [localStoreProvider.overrideWith((ref) => store)],
        child: MaterialApp(
          theme: AppTheme.light,
          home: Builder(
            builder: (context) {
              return Scaffold(
                body: Center(
                  child: TextButton(
                    onPressed: () {
                      Navigator.of(context).push(
                        MaterialPageRoute<bool>(
                          builder: (_) => EventFormPage(existing: existing),
                        ),
                      );
                    },
                    child: const Text('Abrir formulário'),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.tap(find.text('Abrir formulário'));
    await tester.pumpAndSettle();
  }

  TextField fareField(WidgetTester tester) {
    return tester.widget<TextField>(
      find.byKey(const ValueKey('money-cents-field')),
    );
  }

  Finder themeFieldFinder() {
    return find.byWidgetPredicate(
      (w) => w is TextField && w.decoration?.labelText == 'Tema do evento',
    );
  }

  group('EventFormPage — tarifa com MoneyCentsField', () {
    testWidgets('8) edição carrega tarifa existente sem ponto decimal', (
      tester,
    ) async {
      final store = signedStore();
      final existing = store
          .eventById(SeedData.eventId)!
          .copyWith(dailyFareCents: 3150);
      await openForm(tester, store: store, existing: existing);

      expect(find.byType(MoneyCentsField), findsOneWidget);
      expect(fareField(tester).controller!.text, '31,50');
      expect(fareField(tester).controller!.text.contains('.'), isFalse);
      expect(fareField(tester).decoration?.prefixText, 'R\$ ');
    });

    testWidgets('9) criação de evento grava diária em centavos', (
      tester,
    ) async {
      final store = signedStore();
      final beforeIds = store.listEvents().map((e) => e.id).toSet();
      await openForm(tester, store: store);

      await tester.enterText(themeFieldFinder(), 'Evento Money');
      await tester.enterText(
        find.byKey(const ValueKey('money-cents-field')),
        '3150',
      );
      await tester.pump();
      expect(fareField(tester).controller!.text, '31,50');

      final createBtn = find.widgetWithText(FilledButton, 'Criar evento');
      expect(createBtn, findsOneWidget);
      await tester.ensureVisible(createBtn);
      await tester.pumpAndSettle();
      await tester.tap(createBtn);
      await tester.pumpAndSettle();

      final created = store
          .listEvents()
          .where((e) => !beforeIds.contains(e.id))
          .toList();
      expect(created, hasLength(1));
      expect(created.single.theme, 'Evento Money');
      expect(created.single.dailyFareCents, 3150);
    });

    testWidgets('10) salvar e reabrir mantém a mesma tarifa', (tester) async {
      final store = signedStore();
      final original = store.eventById(SeedData.eventId)!;

      await openForm(tester, store: store, existing: original);
      await tester.enterText(
        find.byKey(const ValueKey('money-cents-field')),
        '9450',
      );
      await tester.pump();
      expect(fareField(tester).controller!.text, '94,50');

      final saveBtn = find.widgetWithText(FilledButton, 'Salvar alterações');
      expect(saveBtn, findsOneWidget);
      await tester.ensureVisible(saveBtn);
      await tester.pumpAndSettle();
      await tester.tap(saveBtn);
      await tester.pumpAndSettle();

      expect(store.eventById(SeedData.eventId)!.dailyFareCents, 9450);

      await openForm(
        tester,
        store: store,
        existing: store.eventById(SeedData.eventId),
      );
      expect(fareField(tester).controller!.text, '94,50');
      expect(
        MoneyCentsField.parseCents(fareField(tester).controller!.text),
        9450,
      );
    });

    testWidgets('criação padrão inicia em R\$ 50,00 (5000 centavos)', (
      tester,
    ) async {
      final store = signedStore();
      await openForm(tester, store: store);
      expect(fareField(tester).controller!.text, '50,00');
      expect(
        MoneyCentsField.parseCents(fareField(tester).controller!.text),
        5000,
      );
    });
  });
}
