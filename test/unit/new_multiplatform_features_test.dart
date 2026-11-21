import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:transport_logistics/core/formatters.dart';
import 'package:transport_logistics/core/services/receipt_storage_service.dart';
import 'package:transport_logistics/data/local_app_store.dart';
import 'package:transport_logistics/data/seed_data.dart';
import 'package:transport_logistics/domain/models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
  });

  LocalAppStore signedStore() {
    final store = LocalAppStore();
    store.signIn(name: 'Carlos', role: UserRole.coordinator);
    return store;
  }

  group('CentsInputFormatter e Conversões Monetárias', () {
    test('formata da direita para a esquerda com separador de milhar', () {
      const formatter = CentsInputFormatter();

      TextEditingValue apply(String text) {
        return formatter.formatEditUpdate(
          TextEditingValue.empty,
          TextEditingValue(
            text: text,
            selection: TextSelection.collapsed(offset: text.length),
          ),
        );
      }

      expect(apply('1').text, '0,01');
      expect(apply('15').text, '0,15');
      expect(apply('150').text, '1,50');
      expect(apply('3150').text, '31,50');
      expect(apply('125050').text, '1.250,50');
      expect(apply('123456789').text, '1.234.567,89');
    });

    test('parseCents e formatCents convertem com precisão', () {
      expect(CentsInputFormatter.parseCents('0,01'), 1);
      expect(CentsInputFormatter.parseCents('1,50'), 150);
      expect(CentsInputFormatter.parseCents('31,50'), 3150);
      expect(CentsInputFormatter.parseCents('1.250,50'), 125050);
      expect(CentsInputFormatter.parseCents('R\$ 1.250,50'), 125050);

      expect(CentsInputFormatter.formatCents(1), '0,01');
      expect(CentsInputFormatter.formatCents(150), '1,50');
      expect(CentsInputFormatter.formatCents(3150), '31,50');
      expect(CentsInputFormatter.formatCents(125050), '1.250,50');
      expect(CentsInputFormatter.formatCents(123456789), '1.234.567,89');
    });
  });

  group('DocumentInputFormatter (RG até 10 dígitos e CPF)', () {
    test('RG aceita até 10 caracteres sem truncar', () {
      const formatter = DocumentInputFormatter(documentType: 'RG');

      TextEditingValue apply(String text) {
        return formatter.formatEditUpdate(
          TextEditingValue.empty,
          TextEditingValue(
            text: text,
            selection: TextSelection.collapsed(offset: text.length),
          ),
        );
      }

      expect(apply('12345678').text, '12.345.678');
      expect(apply('123456789').text, '12.345.678-9');
      expect(apply('1234567890').text, '12.345.678-90');
      expect(apply('MG12345678').text, 'MG.123.456-78');
    });

    test('CPF formata progressivamente até 11 dígitos', () {
      const formatter = DocumentInputFormatter(documentType: 'CPF');

      TextEditingValue apply(String text) {
        return formatter.formatEditUpdate(
          TextEditingValue.empty,
          TextEditingValue(
            text: text,
            selection: TextSelection.collapsed(offset: text.length),
          ),
        );
      }

      expect(apply('12345678901').text, '123.456.789-01');
    });
  });

  group('Substituição de Passageiro e Integridade Financeira (Nestor e Creusa)', () {
    test('Substituição de Creusa por Carlos Eduardo preserva valor e quitação', () {
      final store = signedStore();
      final eventId = SeedData.eventId;
      final days = store.daysForEvent(eventId);
      final day1 = days.first;

      // 1. Nestor registra passagem para 2 pessoas: Nestor Gabriel e Creusa Silva
      final event = store.eventById(eventId)!;
      final expectedTotal = event.dailyFareCents * 2; // 2 pessoas x 1 dia

      final createRes = store.createPassage(
        eventId: eventId,
        buyerName: 'Nestor Gabriel',
        paidCents: expectedTotal, // 100% pago
        method: PaymentMethod.pix,
        confirmBypass: true,
        passengers: [
          PassengerDraft(
            name: 'Nestor Gabriel',
            category: PassengerCategory.adult,
            dayIds: [day1.id],
          ),
          PassengerDraft(
            name: 'Creusa Silva',
            category: PassengerCategory.adult,
            dayIds: [day1.id],
          ),
        ],
        paymentAllocations: [
          PaymentAllocationSpec(
            passengerDraftIndex: 0,
            dayId: day1.id,
            amountCents: event.dailyFareCents,
          ),
          PaymentAllocationSpec(
            passengerDraftIndex: 1,
            dayId: day1.id,
            amountCents: event.dailyFareCents,
          ),
        ],
      );
      expect(createRes.ok, isTrue);

      final passage = store
          .passagesForEvent(eventId)
          .firstWhere((p) => p.buyerName == 'Nestor Gabriel');
      expect(store.expectedCentsForPassage(passage), expectedTotal);
      expect(store.financialStatus(passage), FinancialStatus.paid);

      // Obter passageiros
      final creusa = store
          .passengersForEvent(eventId)
          .firstWhere((p) => p.name == 'Creusa Silva');

      // Configurar pontos de parada no veículo bus-1
      final veh = store.vehicleById('bus-1')!;
      const stop1 = VehicleStop(id: 'st-1', name: 'Ponto Central', sequence: 1);
      const stop2 = VehicleStop(
        id: 'st-2',
        name: 'Ponto Shopping',
        sequence: 2,
      );
      store.updateVehicle(veh.copyWith(stops: const [stop1, stop2]));

      final allocRes = store.allocate(
        vehicleId: veh.id,
        dayId: day1.id,
        passengerId: creusa.id,
        stopId: stop1.id,
      );
      expect(allocRes.ok, isTrue);

      // Encontrar alocação de Creusa
      final allocs = store.allocationsForVehicleDay(veh.id, day1.id);
      final creusaAlloc = allocs.firstWhere((a) => a.passengerId == creusa.id);

      // 2. Creusa desiste; Nestor (já quitado) assume a vaga com novo ponto.
      final desistRes = store.markDesisted(
        allocationId: creusaAlloc.id,
        substitute: PassengerDraft(
          name: 'Nestor Gabriel',
          category: PassengerCategory.adult,
          dayIds: [day1.id],
        ),
        substituteStopId: stop2.id,
      );
      expect(desistRes.ok, isTrue);

      // 3. Validação Financeira:
      final passageAfter = store.passageById(passage.id)!;
      final expectedAfter = store.expectedCentsForPassage(passageAfter);
      expect(
        expectedAfter,
        lessThanOrEqualTo(expectedTotal),
        reason: 'O valor esperado não deve aumentar com a substituição!',
      );
      expect(
        store.financialStatus(passageAfter),
        anyOf(FinancialStatus.paid, FinancialStatus.overpaid),
        reason:
            'A passagem quitada deve permanecer quitada após a substituição!',
      );

      // 4. Validação do Substituto e Ponto de Parada:
      final nestor = store
          .passengersForEvent(eventId)
          .firstWhere((p) => p.name == 'Nestor Gabriel');
      final allocsAfter = store.allocationsForVehicleDay(veh.id, day1.id);
      final nestorAlloc = allocsAfter.firstWhere(
        (a) => a.passengerId == nestor.id,
      );
      expect(
        nestorAlloc.stopId,
        stop2.id,
        reason: 'Nestor deve receber o ponto especificado',
      );

      // 5. Teste de Edição de Ponto de Parada Posterior (updateAllocationStop):
      final updateStopRes = store.updateAllocationStop(
        allocationId: nestorAlloc.id,
        stopId: stop1.id,
      );
      expect(updateStopRes.ok, isTrue);

      final allocsFinal = store.allocationsForVehicleDay(veh.id, day1.id);
      final nestorAllocUpdated = allocsFinal.firstWhere(
        (a) => a.id == nestorAlloc.id,
      );
      expect(nestorAllocUpdated.stopId, stop1.id);
    });
  });

  group('ReceiptStorageService - Validações e Formatações de Comprovante', () {
    test('formatação amigável de tamanho de arquivo', () {
      expect(ReceiptStorageService.formatFileSize(500), '500 B');
      expect(ReceiptStorageService.formatFileSize(2048), '2.0 KB');
      expect(ReceiptStorageService.formatFileSize(1024 * 1024 * 3), '3.0 MB');
    });

    test('validação de extensões permitidas e tamanho máximo', () {
      // Aceitas: JPG, JPEG, PNG, PDF <= 10MB
      expect(
        ReceiptStorageService.validateFile(
          fileName: 'comprovante_pix.pdf',
          byteLength: 1024 * 1024 * 2,
        ),
        isNull,
      );
      expect(
        ReceiptStorageService.validateFile(
          fileName: 'recibo.png',
          byteLength: 500000,
        ),
        isNull,
      );
      expect(
        ReceiptStorageService.validateFile(
          fileName: 'FOTO.JPG',
          byteLength: 1500000,
        ),
        isNull,
      );

      // Rejeitadas: extensão inválida
      expect(
        ReceiptStorageService.validateFile(
          fileName: 'malware.exe',
          byteLength: 500,
        ),
        contains('inválido'),
      );
      expect(
        ReceiptStorageService.validateFile(
          fileName: 'documento.docx',
          byteLength: 500,
        ),
        contains('inválido'),
      );

      // Rejeitada: excede 10MB
      expect(
        ReceiptStorageService.validateFile(
          fileName: 'video_comprovante.pdf',
          byteLength: 11 * 1024 * 1024,
        ),
        contains('excede o limite'),
      );
    });
  });
}
