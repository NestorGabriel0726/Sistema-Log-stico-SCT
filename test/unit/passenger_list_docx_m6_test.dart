import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/features/event/export/passenger_list_docx_generator.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_models.dart';
import 'package:transport_logistics/features/event/export/passenger_list_projection_models.dart';

void main() {
  const privateDocType = 'DOC-TESTE-PRIVADO';
  const privateDocNumber = '999888777';

  PassengerListExportHeader header({
    String vehicleName = 'Ônibus 01',
    String? captainName = 'José Capitão',
    String? helperName = 'Maria Ajudante',
    List<String> stopNames = const ['Centro', 'Praça da Sé', 'Terminal Norte'],
    int? departureMinutes = 480,
    String? departureLabel = '08:00',
    int passengerCount = 2,
  }) {
    return PassengerListExportHeader(
      vehicleName: vehicleName,
      captainName: captainName,
      helperName: helperName,
      stopNames: stopNames,
      departureMinutes: departureMinutes,
      departureLabel: departureLabel,
      passengerCount: passengerCount,
    );
  }

  FullPassengerListExportRow fullRow({
    required int sequence,
    String? name = 'Ana Silva',
    String? documentType = 'RG',
    String? documentNumber = '12.345.678-9',
    String? stopName = 'Centro',
    bool hasUnresolvedStop = false,
    bool isMinor = false,
    bool isStudent = false,
    bool needsResponsible = false,
    String? responsibleName,
  }) {
    return FullPassengerListExportRow(
      sequenceNumber: sequence,
      fullName: name,
      documentType: documentType,
      documentNumber: documentNumber,
      stopName: stopName,
      hasUnresolvedStop: hasUnresolvedStop,
      isMinor: isMinor,
      isStudent: isStudent,
      needsResponsible: needsResponsible,
      responsibleName: responsibleName,
    );
  }

  SimplePassengerListExportRow simpleRow({
    required int sequence,
    String? name = 'Ana Silva',
    String? stopName = 'Centro',
    bool hasUnresolvedStop = false,
    bool isMinor = false,
    bool isStudent = false,
    bool needsResponsible = false,
    String? responsibleName,
  }) {
    return SimplePassengerListExportRow(
      sequenceNumber: sequence,
      fullName: name,
      stopName: stopName,
      hasUnresolvedStop: hasUnresolvedStop,
      isMinor: isMinor,
      isStudent: isStudent,
      needsResponsible: needsResponsible,
      responsibleName: responsibleName,
    );
  }

  FullPassengerListExportData fullData({
    PassengerListExportHeader? hdr,
    List<FullPassengerListExportRow>? rows,
  }) {
    final r =
        rows ??
        [
          fullRow(
            sequence: 1,
            name: 'Ana Silva',
            documentType: privateDocType,
            documentNumber: privateDocNumber,
          ),
          fullRow(
            sequence: 2,
            name: 'Bruno Costa',
            documentType: 'CPF',
            documentNumber: '111.222.333-44',
            stopName: 'Praça da Sé',
            isStudent: true,
            needsResponsible: true,
            responsibleName: 'Maria Costa',
          ),
        ];
    return FullPassengerListExportData(
      header: hdr ?? header(passengerCount: r.length),
      sortMode: PassengerListSortMode.alphabetical,
      rows: r,
    );
  }

  SimplePassengerListExportData simpleData({
    PassengerListExportHeader? hdr,
    List<SimplePassengerListExportRow>? rows,
  }) {
    final r =
        rows ??
        [
          simpleRow(sequence: 1, name: 'Ana Silva'),
          simpleRow(
            sequence: 2,
            name: 'Bruno Costa',
            stopName: 'Praça da Sé',
            isStudent: true,
            needsResponsible: true,
            responsibleName: 'Maria Costa',
          ),
        ];
    return SimplePassengerListExportData(
      header: hdr ?? header(passengerCount: r.length),
      sortMode: PassengerListSortMode.alphabetical,
      rows: r,
    );
  }

  Archive decodeDocx(Uint8List bytes) {
    expect(bytes.length, greaterThan(100));
    // ZIP local file header signature PK\x03\x04
    expect(bytes[0], 0x50);
    expect(bytes[1], 0x4B);
    return ZipDecoder().decodeBytes(bytes);
  }

  String partText(Archive archive, String name) {
    final file = archive.findFile(name);
    expect(file, isNotNull, reason: 'parte ausente: $name');
    return utf8.decode(file!.content as List<int>);
  }

  String allXml(Archive archive) {
    final buf = StringBuffer();
    for (final f in archive.files) {
      if (f.isFile && (f.name.endsWith('.xml') || f.name.endsWith('.rels'))) {
        buf.write(utf8.decode(f.content as List<int>));
        buf.write('\n');
      }
    }
    return buf.toString();
  }

  group('PassengerListDocxGenerator — formatação', () {
    test('formatDocument / formatStop / observações', () {
      expect(PassengerListDocxGenerator.formatDocument('RG', '123'), 'RG 123');
      expect(
        PassengerListDocxGenerator.formatDocument(null, null),
        PassengerListDocxGenerator.unsetLabel,
      );
      expect(
        PassengerListDocxGenerator.formatStop(null, true),
        PassengerListDocxGenerator.unresolvedStopLabel,
      );
      expect(
        PassengerListDocxGenerator.formatObservations(
          isMinor: true,
          isStudent: true,
          needsResponsible: true,
          responsibleName: null,
        ),
        'Menor | Estudante | ${PassengerListDocxGenerator.missingResponsibleLabel}',
      );
    });

    test('escapeXml escapa caracteres especiais', () {
      expect(
        PassengerListDocxGenerator.escapeXml('A & B <C> "x"'),
        'A &amp; B &lt;C&gt; &quot;x&quot;',
      );
    });
  });

  group('PassengerListDocxGenerator — pacote OOXML', () {
    test('completo é ZIP válido com partes obrigatórias', () async {
      final bytes = await PassengerListDocxGenerator.generateFull(fullData());
      final zip = decodeDocx(bytes);
      expect(zip.findFile('[Content_Types].xml'), isNotNull);
      expect(zip.findFile('_rels/.rels'), isNotNull);
      expect(zip.findFile('word/document.xml'), isNotNull);
      expect(zip.findFile('word/styles.xml'), isNotNull);
      expect(zip.findFile('word/settings.xml'), isNotNull);
      expect(zip.findFile('word/header1.xml'), isNotNull);
      expect(zip.findFile('word/_rels/document.xml.rels'), isNotNull);
      expect(zip.findFile('docProps/core.xml'), isNotNull);

      final contentTypes = partText(zip, '[Content_Types].xml');
      expect(
        contentTypes.contains('wordprocessingml.document.main+xml'),
        isTrue,
      );
      expect(contentTypes.contains('header+xml'), isTrue);

      // XML bem formado o suficiente para parse UTF-8
      expect(
        () => utf8.decode(
          zip.findFile('word/document.xml')!.content as List<int>,
        ),
        returnsNormally,
      );
    });

    test('simplificado é ZIP válido com partes obrigatórias', () async {
      final bytes = await PassengerListDocxGenerator.generateSimple(
        simpleData(),
      );
      final zip = decodeDocx(bytes);
      expect(zip.findFile('word/document.xml'), isNotNull);
      expect(zip.findFile('word/header1.xml'), isNotNull);
    });
  });

  group('PassengerListDocxGenerator — página e cabeçalho', () {
    test('completo A4 paisagem; simplificado A4 retrato; margens', () async {
      final full = await PassengerListDocxGenerator.generateFull(fullData());
      final simple = await PassengerListDocxGenerator.generateSimple(
        simpleData(),
      );
      final fullDoc = partText(decodeDocx(full), 'word/document.xml');
      final simpleDoc = partText(decodeDocx(simple), 'word/document.xml');

      expect(fullDoc.contains('w:orient="landscape"'), isTrue);
      expect(fullDoc.contains('w:w="16838"'), isTrue);
      expect(fullDoc.contains('w:h="11906"'), isTrue);

      expect(simpleDoc.contains('w:orient="landscape"'), isFalse);
      expect(simpleDoc.contains('w:w="11906"'), isTrue);
      expect(simpleDoc.contains('w:h="16838"'), isTrue);

      expect(fullDoc.contains('w:top="624"'), isTrue);
      expect(simpleDoc.contains('w:left="624"'), isTrue);
      expect(fullDoc.contains('w:headerReference'), isTrue);
    });

    test('cabeçalho com seis campos e valores corretos', () async {
      final bytes = await PassengerListDocxGenerator.generateFull(fullData());
      final hdr = partText(decodeDocx(bytes), 'word/header1.xml');
      expect(hdr.contains('Veículo:'), isTrue);
      expect(hdr.contains('Capitão:'), isTrue);
      expect(hdr.contains('Ajudante:'), isTrue);
      expect(hdr.contains('Pontos de parada:'), isTrue);
      expect(hdr.contains('Horário de saída:'), isTrue);
      expect(hdr.contains('Quantidade de passageiros:'), isTrue);
      expect(hdr.contains('Ônibus 01'), isTrue);
      expect(hdr.contains('José Capitão'), isTrue);
      expect(hdr.contains('Centro / Praça da Sé / Terminal Norte'), isTrue);
      expect(hdr.contains('08:00'), isTrue);
      expect(hdr.contains('Placa'), isFalse);
      expect(hdr.contains('Condutor'), isFalse);
      expect(hdr.contains('Evento:'), isFalse);
    });

    test('valores ausentes no cabeçalho', () async {
      final bytes = await PassengerListDocxGenerator.generateFull(
        fullData(
          hdr: header(
            captainName: null,
            helperName: null,
            stopNames: const [],
            departureLabel: null,
            departureMinutes: null,
            passengerCount: 0,
          ),
          rows: const [],
        ),
      );
      final hdr = partText(decodeDocx(bytes), 'word/header1.xml');
      expect(hdr.contains(PassengerListDocxGenerator.unsetLabel), isTrue);
      expect(hdr.contains('Quantidade de passageiros:'), isTrue);
      expect(hdr.contains('>0<') || hdr.contains('>0</w:t>'), isTrue);
    });
  });

  group('PassengerListDocxGenerator — conteúdo completo', () {
    test('colunas, numeração, documentos, observações, IDA/VOLTA', () async {
      final data = fullData(
        rows: [
          fullRow(
            sequence: 1,
            name: 'Carlos Eduardo Souza',
            documentType: 'RG',
            documentNumber: '55.666.777-8',
            stopName: 'Terminal Norte',
            isMinor: true,
            isStudent: true,
            needsResponsible: true,
            responsibleName: 'Ana Souza',
          ),
          fullRow(
            sequence: 2,
            name: 'Débora',
            documentType: null,
            documentNumber: null,
            hasUnresolvedStop: true,
            needsResponsible: true,
            responsibleName: null,
          ),
        ],
      );
      final zip = decodeDocx(
        await PassengerListDocxGenerator.generateFull(data),
      );
      final doc = partText(zip, 'word/document.xml');
      expect(doc.contains('Documento'), isTrue);
      expect(doc.contains('IDA'), isTrue);
      expect(doc.contains('VOLTA'), isTrue);
      expect(doc.contains('01'), isTrue);
      expect(doc.contains('02'), isTrue);
      expect(doc.contains('Carlos Eduardo Souza'), isTrue);
      expect(doc.contains('RG 55.666.777-8'), isTrue);
      expect(doc.contains('Terminal Norte'), isTrue);
      expect(doc.contains('Menor'), isTrue);
      expect(doc.contains('Estudante'), isTrue);
      expect(doc.contains('Ana Souza'), isTrue);
      expect(
        doc.contains(PassengerListDocxGenerator.unresolvedStopLabel),
        isTrue,
      );
      expect(
        doc.contains(PassengerListDocxGenerator.missingResponsibleLabel),
        isTrue,
      );
      expect(doc.contains('w:tblHeader'), isTrue);
      expect(doc.contains('w:cantSplit'), isTrue);
      // Quadrículos: tabela aninhada com bordas (não checkbox Word)
      expect(doc.contains('w:trHeight'), isTrue);
      expect(doc.contains('CheckIn'), isFalse);
      expect(doc.contains('w:sdt'), isFalse); // sem content controls
    });

    test('preserva documentos privados da projeção completa', () async {
      final xml = allXml(
        decodeDocx(await PassengerListDocxGenerator.generateFull(fullData())),
      );
      expect(xml.contains(privateDocType), isTrue);
      expect(xml.contains(privateDocNumber), isTrue);
    });

    test('lista vazia válida', () async {
      final zip = decodeDocx(
        await PassengerListDocxGenerator.generateFull(
          fullData(hdr: header(passengerCount: 0), rows: const []),
        ),
      );
      final doc = partText(zip, 'word/document.xml');
      expect(doc.contains(PassengerListDocxGenerator.emptyListMessage), isTrue);
      expect(doc.contains('Ana Silva'), isFalse);
    });
  });

  group('PassengerListDocxGenerator — simplificado e privacidade', () {
    test('colunas autorizadas sem Documento/IDA/VOLTA', () async {
      final doc = partText(
        decodeDocx(
          await PassengerListDocxGenerator.generateSimple(
            simpleData(
              rows: [
                simpleRow(
                  sequence: 1,
                  name: 'Ana Célia',
                  isMinor: true,
                  isStudent: true,
                  needsResponsible: true,
                  responsibleName: 'Pedro',
                ),
              ],
            ),
          ),
        ),
        'word/document.xml',
      );
      expect(doc.contains('Passageiro'), isTrue);
      expect(doc.contains('Ponto de embarque'), isTrue);
      expect(doc.contains('Observações'), isTrue);
      expect(doc.contains('Ana Célia'), isTrue);
      expect(doc.contains('Menor'), isTrue);
      expect(doc.contains('Estudante'), isTrue);
      expect(doc.contains('Pedro'), isTrue);
      expect(doc.contains('Documento'), isFalse);
      expect(doc.contains('IDA'), isFalse);
      expect(doc.contains('VOLTA'), isFalse);
    });

    test(
      'privacidade estrutural e ausência de marcadores documentais',
      () async {
        const row = SimplePassengerListExportRow(
          sequenceNumber: 1,
          fullName: 'Ana',
          stopName: 'Centro',
          hasUnresolvedStop: false,
          isMinor: false,
          isStudent: false,
          needsResponsible: false,
          responsibleName: null,
        );
        final data = SimplePassengerListExportData(
          header: header(passengerCount: 1),
          sortMode: PassengerListSortMode.alphabetical,
          rows: const [row],
        );
        final audit = data.privacyAuditValues().map((e) => '$e').join('|');
        expect(audit.contains(privateDocType), isFalse);

        final xml = allXml(
          decodeDocx(await PassengerListDocxGenerator.generateSimple(data)),
        );
        expect(xml.contains(privateDocType), isFalse);
        expect(xml.contains(privateDocNumber), isFalse);
        // Metadados genéricos (SCT / título operacional) sem documentos.
        expect(xml.contains('Lista de passageiros'), isTrue);
        expect(xml.toLowerCase().contains('w:comment'), isFalse);
      },
    );

    test('API tipada distinta; bloqueados não são dados válidos', () {
      expect(PassengerListDocxGenerator.generateFull, isA<Function>());
      expect(PassengerListDocxGenerator.generateSimple, isA<Function>());
      const blocked = FullPassengerListProjectionBlocked([]);
      expect(blocked, isNot(isA<FullPassengerListExportData>()));
      const simpleBlocked = SimplePassengerListProjectionBlocked([]);
      expect(simpleBlocked, isNot(isA<SimplePassengerListExportData>()));
    });
  });

  group(
    'PassengerListDocxGenerator — paginação, caracteres, editabilidade',
    () {
      test(
        'lista extensa: tabela real, cantSplit, numeração contínua',
        () async {
          final rows = List.generate(
            40,
            (i) => fullRow(
              sequence: i + 1,
              name:
                  'Passageiro Número ${i + 1} com sobrenome longo para quebra',
              documentType: 'RG',
              documentNumber: 'DOC-EXT-${i + 1}-ABCDEFGHIJKLMNOP',
              stopName: 'Estação Ferroviária Central ${(i % 3) + 1}',
              isMinor: i % 5 == 0,
              isStudent: i.isEven,
              needsResponsible: i % 5 == 0,
              responsibleName: i % 5 == 0 ? 'Responsável Extenso $i' : null,
            ),
          );
          final doc = partText(
            decodeDocx(
              await PassengerListDocxGenerator.generateFull(
                fullData(
                  hdr: header(passengerCount: rows.length),
                  rows: rows,
                ),
              ),
            ),
            'word/document.xml',
          );
          expect(doc.contains('<w:tbl>'), isTrue);
          expect(doc.contains('w:tblHeader'), isTrue);
          expect(doc.contains('w:cantSplit'), isTrue);
          expect(doc.contains('01'), isTrue);
          expect(doc.contains('40'), isTrue);
          expect(doc.contains('drawing'), isFalse);
          expect(doc.contains('w:blip'), isFalse);
          expect(doc.contains('image/'), isFalse);
        },
      );

      test('caracteres portugueses e nomes longos', () async {
        final doc = partText(
          decodeDocx(
            await PassengerListDocxGenerator.generateFull(
              fullData(
                rows: [
                  fullRow(
                    sequence: 1,
                    name: 'João da Conceição Ângela Gonçalves',
                    documentType: 'Passaporte',
                    documentNumber: 'AB123456789',
                    stopName: 'Praça da Sé',
                  ),
                ],
              ),
            ),
          ),
          'word/document.xml',
        );
        expect(doc.contains('João da Conceição Ângela Gonçalves'), isTrue);
        expect(doc.contains('Praça da Sé'), isTrue);
        expect(doc.contains('Passaporte'), isTrue);
      });

      test('preserva ordem e contagem; sem LocalAppStore', () async {
        final rows = [
          fullRow(sequence: 1, name: 'Zelda'),
          fullRow(sequence: 2, name: 'Ana'),
          fullRow(sequence: 3, name: 'Bruno'),
        ];
        final xml = allXml(
          decodeDocx(
            await PassengerListDocxGenerator.generateFull(
              fullData(hdr: header(passengerCount: 3), rows: rows),
            ),
          ),
        );
        expect(xml.contains('Quantidade de passageiros:'), isTrue);
        expect(xml.contains('>3<') || xml.contains('>3</w:t>'), isTrue);
        final z = xml.indexOf('Zelda');
        final a = xml.indexOf('Ana');
        final b = xml.indexOf('Bruno');
        expect(z, greaterThan(-1));
        expect(a, greaterThan(z));
        expect(b, greaterThan(a));
      });
    },
  );
}
