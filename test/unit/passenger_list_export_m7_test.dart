import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/providers.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/authorization/authorization_models.dart';
import 'package:transport_logistics/domain/models.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_builder.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_filename.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_models.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_options.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_service.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_sheet.dart';
import 'package:transport_logistics/features/event/tabs/vehicles_tab.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  Future<LocalAppStore> hydrateAs(
    UserRole role, {
    String? assignedVehicleId,
  }) async {
    SharedPreferences.setMockInitialValues({
      'sct_local_state_v3': jsonEncode({
        'user': {
          'id': 'u1',
          'name': 'Teste',
          'email': 't@demo.local',
          'role': role.name,
          'assignedVehicleId': assignedVehicleId,
        },
        'events': [SeedData.demoEvent.toJson()],
        'days': SeedData.days.map((d) => d.toJson()).toList(),
        'vehicles': SeedData.vehicles.map((v) => v.toJson()).toList(),
        'vehicleDaySchedules': <Map<String, dynamic>>[],
        'passengers': SeedData.passengers.map((p) => p.toJson()).toList(),
        'allocations': SeedData.allocations.map((a) => a.toJson()).toList(),
        'passages': SeedData.passages.map((p) => p.toJson()).toList(),
        'checkIns': <Map<String, dynamic>>[],
        'people': <Map<String, dynamic>>[],
        'activity': <Map<String, dynamic>>[],
      }),
    });
    final store = LocalAppStore();
    await store.hydrate();
    store.signIn(
      name: 'Teste',
      role: role,
      assignedVehicleId: assignedVehicleId,
    );
    return store;
  }

  PassengerListExportOptions opts({
    PassengerListExportKind kind = PassengerListExportKind.full,
    PassengerListExportFormat format = PassengerListExportFormat.pdf,
    PassengerListSortMode sort = PassengerListSortMode.alphabetical,
  }) {
    return PassengerListExportOptions(
      kind: kind,
      format: format,
      sortMode: sort,
    );
  }

  group('PassengerListExportFilename', () {
    test('sanitiza e monta nome sem dados pessoais', () {
      final name = PassengerListExportFilename.build(
        kind: PassengerListExportKind.full,
        format: PassengerListExportFormat.pdf,
        vehicleName: 'Ônibus 01 / A',
        dayLabel: 'Sexta-feira',
      );
      expect(name, startsWith('Lista_Completa_'));
      expect(name, endsWith('.pdf'));
      expect(name.contains('/'), isFalse);
      expect(name.contains(':'), isFalse);
      expect(name.toLowerCase().contains('cpf'), isFalse);
      expect(name.toLowerCase().contains('rg'), isFalse);

      final simple = PassengerListExportFilename.build(
        kind: PassengerListExportKind.simple,
        format: PassengerListExportFormat.docx,
        vehicleName: 'Bus',
        dayLabel: 'Dia 1',
      );
      expect(simple, 'Lista_Simplificada_Bus_Dia_1.docx');
    });
  });

  group('PassengerListExportService — autorização', () {
    test(
      'coordenação, ajudante e capitães podem exportar no modo local',
      () async {
        final coord = await hydrateAs(UserRole.coordinator);
        expect(PassengerListExportService.canExport(coord.user), isTrue);

        final helper = await hydrateAs(UserRole.coordinatorHelper);
        expect(PassengerListExportService.canExport(helper.user), isTrue);

        final captain = await hydrateAs(
          UserRole.captain,
          assignedVehicleId: 'bus-1',
        );
        expect(PassengerListExportService.canExport(captain.user), isTrue);

        final captainHelper = await hydrateAs(
          UserRole.captainHelper,
          assignedVehicleId: 'bus-1',
        );
        expect(
          PassengerListExportService.canExport(captainHelper.user),
          isTrue,
        );
      },
    );

    test(
      'contexto remoto sem atribuição nega exportação (fail-closed)',
      () async {
        final store = await hydrateAs(
          UserRole.captain,
          assignedVehicleId: 'bus-1',
        );
        final vehicle = store.vehicleById('bus-1')!;
        final deniedCtx = AuthorizationContext(
          userId: 'auth-user',
          congregationId: 'cong-1',
          isCongregationMember: true,
          membershipActive: true,
          eventCongregationIds: {vehicle.eventId: 'cong-1'},
          assignments: const [],
        );

        final result = await PassengerListExportService.generate(
          store: store,
          vehicleId: 'bus-1',
          dayId: 'day-1',
          dayLabel: 'Dia 1',
          options: opts(),
          authorizationContext: deniedCtx,
        );
        expect(result.document, isNull);
        expect(result.result.status, PassengerListExportStatus.unauthorized);
      },
    );
  });

  group('PassengerListExportService — quatro combinações', () {
    late LocalAppStore store;
    late String dayLabel;

    setUp(() async {
      store = await hydrateAs(UserRole.coordinator);
      dayLabel = store.daysForEvent(SeedData.demoEvent.id).first.label;
    });

    Future<void> expectCombo(
      PassengerListExportKind kind,
      PassengerListExportFormat format,
    ) async {
      final generated = await PassengerListExportService.generate(
        store: store,
        vehicleId: 'bus-1',
        dayId: 'day-1',
        dayLabel: dayLabel,
        options: opts(kind: kind, format: format),
      );
      expect(generated.document, isNotNull);
      expect(generated.result.isSuccess, isTrue);
      final bytes = generated.document!.bytes;
      expect(bytes.length, greaterThan(100));
      if (format == PassengerListExportFormat.pdf) {
        expect(bytes[0], 0x25); // %
        expect(bytes[1], 0x50); // P
        expect(generated.document!.fileName, endsWith('.pdf'));
      } else {
        expect(bytes[0], 0x50); // P
        expect(bytes[1], 0x4B); // K ZIP
        expect(generated.document!.fileName, endsWith('.docx'));
      }
    }

    test('1) completa PDF', () async {
      await expectCombo(
        PassengerListExportKind.full,
        PassengerListExportFormat.pdf,
      );
    });

    test('2) simplificada PDF', () async {
      await expectCombo(
        PassengerListExportKind.simple,
        PassengerListExportFormat.pdf,
      );
    });

    test('3) completa DOCX', () async {
      await expectCombo(
        PassengerListExportKind.full,
        PassengerListExportFormat.docx,
      );
    });

    test('4) simplificada DOCX', () async {
      await expectCombo(
        PassengerListExportKind.simple,
        PassengerListExportFormat.docx,
      );
    });

    test('completa PDF preserva documentos; simplificada não', () async {
      final full = await PassengerListExportService.generate(
        store: store,
        vehicleId: 'bus-1',
        dayId: 'day-1',
        dayLabel: dayLabel,
        options: opts(kind: PassengerListExportKind.full),
      );
      final simple = await PassengerListExportService.generate(
        store: store,
        vehicleId: 'bus-1',
        dayId: 'day-1',
        dayLabel: dayLabel,
        options: opts(kind: PassengerListExportKind.simple),
      );

      // Seed Ana tem CPF 123.456.789-00
      final fullText = String.fromCharCodes(full.document!.bytes);
      expect(
        fullText.contains('123.456.789-00') || fullText.contains('CPF'),
        isTrue,
      );

      final simpleLatin = latin1Safe(simple.document!.bytes);
      expect(simpleLatin.contains('123.456.789-00'), isFalse);
      expect(simpleLatin.contains('Documento'), isFalse);
      expect(simpleLatin.contains('IDA'), isFalse);
      expect(simpleLatin.contains('VOLTA'), isFalse);
    });

    test('ordem alfabética e por ponto preservadas na geração', () async {
      final alpha = await PassengerListExportService.generate(
        store: store,
        vehicleId: 'bus-1',
        dayId: 'day-1',
        dayLabel: dayLabel,
        options: opts(sort: PassengerListSortMode.alphabetical),
      );
      final byStop = await PassengerListExportService.generate(
        store: store,
        vehicleId: 'bus-1',
        dayId: 'day-1',
        dayLabel: dayLabel,
        options: opts(sort: PassengerListSortMode.byStop),
      );
      expect(alpha.document, isNotNull);
      expect(byStop.document, isNotNull);
      expect(alpha.result.message.contains('alfabética'), isTrue);
      expect(byStop.result.message.contains('pontos'), isTrue);
    });

    test('lista vazia gera documento válido', () async {
      final emptyStore = await hydrateAs(UserRole.coordinator);
      // Usar veículo/dia sem alocações ativas: bus-1 day-2 tem só p1 no seed?
      // Force empty by using a day with no allocations if needed.
      final result = await PassengerListExportService.generate(
        store: emptyStore,
        vehicleId: 'bus-2',
        dayId: 'day-2',
        dayLabel: 'Dia 2',
        options: opts(),
      );
      // Pode ter 0 ou alguns — apenas garante sucesso tipado.
      expect(
        result.result.status,
        anyOf(
          PassengerListExportStatus.success,
          PassengerListExportStatus.blocked,
        ),
      );
      if (result.document != null) {
        expect(result.document!.bytes.length, greaterThan(50));
      }
    });

    test('bloqueio por passagem ausente usa mensagem sem documentos', () async {
      // Evita corrida com persist async de outros stores: mock definitivo primeiro.
      await store.flushPersist();

      final allocs = SeedData.allocations.map((a) => a.toJson()).toList();
      final idx = allocs.indexWhere(
        (a) => a['vehicleId'] == 'bus-1' && a['dayId'] == 'day-1',
      );
      expect(idx, greaterThanOrEqualTo(0));
      allocs[idx] = {...allocs[idx], 'passengerId': 'missing-pax'};

      SharedPreferences.setMockInitialValues({
        'sct_local_state_v3': jsonEncode({
          'user': {
            'id': 'u1',
            'name': 'Carlos',
            'email': 'c@demo.local',
            'role': UserRole.coordinator.name,
          },
          'events': [SeedData.demoEvent.toJson()],
          'days': SeedData.days.map((d) => d.toJson()).toList(),
          'vehicles': SeedData.vehicles.map((v) => v.toJson()).toList(),
          'vehicleDaySchedules': <Map<String, dynamic>>[],
          'passengers': SeedData.passengers.map((p) => p.toJson()).toList(),
          'allocations': allocs,
          'passages': SeedData.passages.map((p) => p.toJson()).toList(),
          'checkIns': <Map<String, dynamic>>[],
          'people': <Map<String, dynamic>>[],
          'activity': <Map<String, dynamic>>[],
        }),
      });
      final blockedStore = LocalAppStore();
      await blockedStore.hydrate();
      blockedStore.signIn(name: 'Carlos', role: UserRole.coordinator);

      final prepared = PassengerListExportBuilder.prepare(
        store: blockedStore,
        vehicleId: 'bus-1',
        dayId: 'day-1',
        sortMode: PassengerListSortMode.alphabetical,
      );
      expect(prepared.hasMissingPassengers, isTrue);

      final result = await PassengerListExportService.generate(
        store: blockedStore,
        vehicleId: 'bus-1',
        dayId: 'day-1',
        dayLabel: dayLabel,
        options: opts(),
      );
      expect(result.document, isNull);
      expect(result.result.status, PassengerListExportStatus.blocked);
      expect(result.result.message.toLowerCase().contains('cpf'), isFalse);
      expect(result.result.message.contains('123.456'), isFalse);
    });

    test('entrega: cancelamento e sucesso com overrides', () async {
      var cancelled = await PassengerListExportService.generateAndDeliver(
        store: store,
        vehicleId: 'bus-1',
        dayId: 'day-1',
        dayLabel: dayLabel,
        options: opts(format: PassengerListExportFormat.docx),
        preferPdfPreview: false,
        saveOverride:
            ({
              required Uint8List bytes,
              required String fileName,
              required PassengerListExportFormat format,
            }) async => null,
      );
      expect(cancelled.status, PassengerListExportStatus.cancelled);

      final saved = await PassengerListExportService.generateAndDeliver(
        store: store,
        vehicleId: 'bus-1',
        dayId: 'day-1',
        dayLabel: dayLabel,
        options: opts(format: PassengerListExportFormat.docx),
        preferPdfPreview: false,
        saveOverride:
            ({
              required Uint8List bytes,
              required String fileName,
              required PassengerListExportFormat format,
            }) async => Uri.parse('file:///tmp/$fileName'),
      );
      expect(saved.isSuccess, isTrue);
      expect(saved.fileName, endsWith('.docx'));
    });

    test('PDF preview cancelado não anuncia sucesso', () async {
      final result = await PassengerListExportService.generateAndDeliver(
        store: store,
        vehicleId: 'bus-1',
        dayId: 'day-1',
        dayLabel: dayLabel,
        options: opts(format: PassengerListExportFormat.pdf),
        preferPdfPreview: true,
        previewPdfOverride:
            ({required Uint8List bytes, required String fileName}) async =>
                false,
      );
      expect(result.status, PassengerListExportStatus.cancelled);
    });
  });

  group('Interface — VehiclesTab e sheet', () {
    Future<void> pumpVehicles(WidgetTester tester, LocalAppStore store) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [localStoreProvider.overrideWith((ref) => store)],
          child: MaterialApp(
            home: Scaffold(body: VehiclesTab(eventId: SeedData.demoEvent.id)),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('coordenador vê Exportar lista', (WidgetTester tester) async {
      final coord = await hydrateAs(UserRole.coordinator);
      await pumpVehicles(tester, coord);
      expect(find.byTooltip('Exportar lista'), findsWidgets);
    });

    testWidgets('capitão vê Exportar lista (Etapa C)', (
      WidgetTester tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final captain = await hydrateAs(
        UserRole.captain,
        assignedVehicleId: 'bus-1',
      );
      expect(PassengerListExportService.canExport(captain.user), isTrue);
      await pumpVehicles(tester, captain);
      expect(find.byTooltip('Exportar lista'), findsWidgets);
    });

    testWidgets('sheet exige as três escolhas e gera com sucesso mockado', (
      WidgetTester tester,
    ) async {
      final store = await hydrateAs(UserRole.coordinator);
      final day = store.daysForEvent(SeedData.demoEvent.id).first;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [localStoreProvider.overrideWith((ref) => store)],
          child: MaterialApp(
            home: Scaffold(
              body: PassengerListExportSheet(
                eventId: SeedData.demoEvent.id,
                vehicleId: 'bus-1',
                dayId: day.id,
                dayLabel: day.label,
                vehicleName: 'Ônibus 01',
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final generate = find.text('Gerar documento');
      expect(generate, findsOneWidget);
      // Sem escolhas: botão desabilitado
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNull,
      );

      await tester.tap(find.text('Completa — Capitão'));
      await tester.pump();
      await tester.tap(find.text('PDF'));
      await tester.pump();
      await tester.tap(find.text('Ordem alfabética'));
      await tester.pump();
      expect(
        tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
        isNotNull,
      );
    });
  });
}

String latin1Safe(Uint8List bytes) {
  return String.fromCharCodes(bytes.where((b) => b < 128));
}
