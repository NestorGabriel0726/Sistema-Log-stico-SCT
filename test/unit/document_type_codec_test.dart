import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/core/utils/document_type_codec.dart';
import 'package:transport_logistics/data/repositories/supabase_mappers.dart';
import 'package:transport_logistics/domain/models.dart';

void main() {
  group('DocumentTypeCodec', () {
    test('normaliza códigos canônicos e variações legadas', () {
      expect(DocumentTypeCodec.normalize('CPF'), DocumentTypeCodec.cpf);
      expect(DocumentTypeCodec.normalize('cpf'), DocumentTypeCodec.cpf);
      expect(DocumentTypeCodec.normalize(' RG '), DocumentTypeCodec.rg);
      expect(DocumentTypeCodec.normalize('rg'), DocumentTypeCodec.rg);

      expect(
        DocumentTypeCodec.normalize('CERTIDAO'),
        DocumentTypeCodec.certidao,
      );
      expect(
        DocumentTypeCodec.normalize('Certidão'),
        DocumentTypeCodec.certidao,
      );
      expect(
        DocumentTypeCodec.normalize('CERTIDÃO'),
        DocumentTypeCodec.certidao,
      );
      expect(
        DocumentTypeCodec.normalize('certidao'),
        DocumentTypeCodec.certidao,
      );

      expect(DocumentTypeCodec.normalize('OTHER'), DocumentTypeCodec.other);
      expect(DocumentTypeCodec.normalize('Outro'), DocumentTypeCodec.other);
      expect(DocumentTypeCodec.normalize('OUTRO'), DocumentTypeCodec.other);
      expect(DocumentTypeCodec.normalize('outro'), DocumentTypeCodec.other);
    });

    test('retorna null para vazio e OTHER para valor desconhecido', () {
      expect(DocumentTypeCodec.normalize(null), isNull);
      expect(DocumentTypeCodec.normalize(''), isNull);
      expect(DocumentTypeCodec.normalize('   '), isNull);

      expect(
        DocumentTypeCodec.normalize('Passaporte'),
        DocumentTypeCodec.other,
      );
      expect(DocumentTypeCodec.normalize('CNH'), DocumentTypeCodec.other);
    });

    test('normalizeOrDefault aplica fallback quando vazio', () {
      expect(DocumentTypeCodec.normalizeOrDefault(null), DocumentTypeCodec.cpf);
      expect(
        DocumentTypeCodec.normalizeOrDefault(
          '   ',
          fallback: DocumentTypeCodec.rg,
        ),
        DocumentTypeCodec.rg,
      );
      expect(
        DocumentTypeCodec.normalizeOrDefault('Certidão'),
        DocumentTypeCodec.certidao,
      );
    });

    test(
      'labelFor devolve rótulos amigáveis para códigos e valores legados',
      () {
        expect(DocumentTypeCodec.labelFor('CPF'), 'CPF');
        expect(DocumentTypeCodec.labelFor('RG'), 'RG');
        expect(DocumentTypeCodec.labelFor('CERTIDAO'), 'Certidão');
        expect(DocumentTypeCodec.labelFor('Certidão'), 'Certidão');
        expect(DocumentTypeCodec.labelFor('OTHER'), 'Outro');
        expect(DocumentTypeCodec.labelFor('Outro'), 'Outro');
        expect(DocumentTypeCodec.labelFor('Passaporte'), 'Outro');
        expect(DocumentTypeCodec.labelFor(null), '');
        expect(DocumentTypeCodec.labelFor('  '), '');
      },
    );
  });

  group('supabase_mappers document_type integration', () {
    test('passengerFromRow normaliza document_type_snapshot na leitura', () {
      Map<String, dynamic> buildRow(String? docType) => {
        'id': 'pax-1',
        'event_id': 'evt-1',
        'full_name_snapshot': 'Maria',
        'document_type_snapshot': docType,
        'document_number_snapshot': '123',
        'category': 'ADULT',
        'passenger_days': const [],
        'passage_passengers': const [
          {'passage_id': 'pass-1'},
        ],
      };

      expect(passengerFromRow(buildRow('Certidão')).documentType, 'CERTIDAO');
      expect(passengerFromRow(buildRow('CERTIDAO')).documentType, 'CERTIDAO');
      expect(passengerFromRow(buildRow('Outro')).documentType, 'OTHER');
      expect(passengerFromRow(buildRow('OTHER')).documentType, 'OTHER');
      expect(passengerFromRow(buildRow('CNH')).documentType, 'OTHER');
      expect(passengerFromRow(buildRow('   ')).documentType, isNull);
      expect(passengerFromRow(buildRow(null)).documentType, isNull);
    });

    test(
      'passengerDraftToRpc normaliza document_type para código SQL canônico',
      () {
        PassengerDraft draft(String? docType) => PassengerDraft(
          id: 'draft_1',
          name: 'João',
          documentType: docType,
          category: PassengerCategory.adult,
          dayIds: const ['day-1'],
        );

        expect(passengerDraftToRpc(draft('CPF'))['document_type'], 'CPF');
        expect(passengerDraftToRpc(draft('RG'))['document_type'], 'RG');
        expect(
          passengerDraftToRpc(draft('Certidão'))['document_type'],
          'CERTIDAO',
        );
        expect(
          passengerDraftToRpc(draft('CERTIDÃO'))['document_type'],
          'CERTIDAO',
        );
        expect(passengerDraftToRpc(draft('Outro'))['document_type'], 'OTHER');
        expect(passengerDraftToRpc(draft('OTHER'))['document_type'], 'OTHER');
        expect(
          passengerDraftToRpc(draft('Passaporte'))['document_type'],
          'OTHER',
        );
        expect(passengerDraftToRpc(draft('  '))['document_type'], isNull);
        expect(passengerDraftToRpc(draft(null))['document_type'], isNull);
      },
    );
  });
}
