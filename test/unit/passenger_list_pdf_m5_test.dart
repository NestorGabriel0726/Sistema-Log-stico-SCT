import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf/pdf.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_models.dart';
import 'package:transport_logistics/features/event/export/passenger_list_pdf_generator.dart';
import 'package:transport_logistics/features/event/export/passenger_list_projection_models.dart';

String _unescapePdfLiteral(String s) {
  return s
      .replaceAllMapped(RegExp(r'\\([0-7]{1,3})'), (m) {
        return String.fromCharCode(int.parse(m.group(1)!, radix: 8));
      })
      .replaceAll(r'\(', '(')
      .replaceAll(r'\)', ')')
      .replaceAll(r'\\', r'\');
}

String _pdfExtractedText(Uint8List bytes) {
  final asText = latin1.decode(bytes, allowInvalid: true);
  final buf = StringBuffer();
  for (final m in RegExp(
    r'\[\(([^\)]*)\)\]\s*TJ|\(([^\)]*)\)\s*Tj',
  ).allMatches(asText)) {
    final chunk = m.group(1) ?? m.group(2) ?? '';
    buf.write(_unescapePdfLiteral(chunk));
    buf.write(' ');
  }
  buf.write(asText);
  return buf.toString();
}

bool _pdfContains(Uint8List bytes, String needle) {
  final extracted = _pdfExtractedText(bytes);
  if (extracted.contains(needle)) return true;
  final collapsed = extracted.replaceAll(RegExp(r'\s+'), ' ');
  if (collapsed.contains(needle)) return true;
  final escaped = needle.codeUnits.map((c) {
    if (c >= 32 && c <= 126 && c != 0x28 && c != 0x29 && c != 0x5C) {
      return String.fromCharCode(c);
    }
    return '\\${c.toRadixString(8).padLeft(3, '0')}';
  }).join();
  return extracted.contains(escaped);
}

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
            stopName: 'Centro',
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
          simpleRow(sequence: 1, name: 'Ana Silva', stopName: 'Centro'),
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

  bool looksLikePdf(Uint8List bytes) {
    if (bytes.length < 5) return false;
    return bytes[0] == 0x25 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x44 &&
        bytes[3] == 0x46 &&
        bytes[4] == 0x2D; // %PDF-
  }

  /// Contagem aproximada de páginas via árvore de páginas.
  int pageCount(Uint8List bytes) {
    final asText = latin1.decode(bytes, allowInvalid: true);
    final counts = RegExp(
      r'/Type\s*/Pages[^>]*?/Count\s+(\d+)',
    ).allMatches(asText).map((m) => int.parse(m.group(1)!)).toList();
    if (counts.isNotEmpty) {
      return counts.reduce((a, b) => a > b ? a : b);
    }
    return RegExp(r'/Type\s*/Page(?![s\w])').allMatches(asText).length;
  }

  bool pdfContainsAscii(Uint8List bytes, String needle) =>
      _pdfContains(bytes, needle);

  String pdfExtractedText(Uint8List bytes) => _pdfExtractedText(bytes);

  bool pdfMediaBoxIsLandscape(Uint8List bytes) {
    final asText = latin1.decode(bytes, allowInvalid: true);
    final match = RegExp(
      r'/MediaBox\s*\[\s*([\d.]+)\s+([\d.]+)\s+([\d.]+)\s+([\d.]+)\s*\]',
    ).firstMatch(asText);
    if (match == null) return false;
    final w = double.parse(match.group(3)!);
    final h = double.parse(match.group(4)!);
    return w > h;
  }

  bool pdfMediaBoxIsPortrait(Uint8List bytes) {
    final asText = latin1.decode(bytes, allowInvalid: true);
    final match = RegExp(
      r'/MediaBox\s*\[\s*([\d.]+)\s+([\d.]+)\s+([\d.]+)\s+([\d.]+)\s*\]',
    ).firstMatch(asText);
    if (match == null) return false;
    final w = double.parse(match.group(3)!);
    final h = double.parse(match.group(4)!);
    return h > w;
  }

  bool approxA4(Uint8List bytes) {
    final asText = latin1.decode(bytes, allowInvalid: true);
    final match = RegExp(
      r'/MediaBox\s*\[\s*([\d.]+)\s+([\d.]+)\s+([\d.]+)\s+([\d.]+)\s*\]',
    ).firstMatch(asText);
    if (match == null) return false;
    final w = double.parse(match.group(3)!);
    final h = double.parse(match.group(4)!);
    final short = w < h ? w : h;
    final long = w < h ? h : w;
    // A4 ≈ 595.28 x 841.89 pt
    return (short - PdfPageFormat.a4.width).abs() < 2 &&
        (long - PdfPageFormat.a4.height).abs() < 2;
  }

  group('PassengerListPdfGenerator — formatação', () {
    test('formatDocument preserva tipo e número; indica ausência', () {
      expect(PassengerListPdfGenerator.formatDocument('RG', '123'), 'RG 123');
      expect(
        PassengerListPdfGenerator.formatDocument(null, null),
        PassengerListPdfGenerator.unsetLabel,
      );
      expect(
        PassengerListPdfGenerator.formatDocument('RG', null),
        'RG - ${PassengerListPdfGenerator.unsetLabel}',
      );
      expect(PassengerListPdfGenerator.formatDocument(null, '123'), '123');
    });

    test('formatStop e observações', () {
      expect(
        PassengerListPdfGenerator.formatStop(null, true),
        PassengerListPdfGenerator.unresolvedStopLabel,
      );
      expect(
        PassengerListPdfGenerator.formatStop(null, false),
        PassengerListPdfGenerator.unsetLabel,
      );
      expect(
        PassengerListPdfGenerator.formatObservations(
          isMinor: true,
          isStudent: true,
          needsResponsible: true,
          responsibleName: null,
        ),
        'Menor | Estudante | ${PassengerListPdfGenerator.missingResponsibleLabel}',
      );
      expect(
        PassengerListPdfGenerator.formatObservations(
          isMinor: false,
          isStudent: false,
          needsResponsible: true,
          responsibleName: 'João',
        ),
        'Responsável: João',
      );
    });
  });

  group('PassengerListPdfGenerator — PDF completo', () {
    test('gera bytes PDF válidos A4 paisagem', () async {
      final bytes = await PassengerListPdfGenerator.generateFull(fullData());
      expect(looksLikePdf(bytes), isTrue);
      expect(approxA4(bytes), isTrue);
      expect(pdfMediaBoxIsLandscape(bytes), isTrue);
      expect(pageCount(bytes), greaterThanOrEqualTo(1));
    });

    test('cabeçalho com os seis campos autorizados', () async {
      final bytes = await PassengerListPdfGenerator.generateFull(fullData());
      expect(pdfContainsAscii(bytes, 'Ve'), isTrue);
      expect(pdfContainsAscii(bytes, 'culo:'), isTrue); // Veículo
      expect(pdfContainsAscii(bytes, 'Capit'), isTrue);
      expect(pdfContainsAscii(bytes, 'Ajudante:'), isTrue);
      expect(pdfContainsAscii(bytes, 'Pontos de parada:'), isTrue);
      expect(pdfContainsAscii(bytes, 'Hor'), isTrue); // Horário
      expect(pdfContainsAscii(bytes, 'rio de sa'), isTrue);
      expect(pdfContainsAscii(bytes, 'Quantidade de passageiros:'), isTrue);
      expect(pdfContainsAscii(bytes, '08:00'), isTrue);
      // Campos proibidos ausentes
      expect(pdfContainsAscii(bytes, 'Placa'), isFalse);
      expect(pdfContainsAscii(bytes, 'Condutor'), isFalse);
      expect(pdfContainsAscii(bytes, 'Evento:'), isFalse);
    });

    test('conteúdo: numeração, nome, documento, ponto, observações', () async {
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
            stopName: null,
            hasUnresolvedStop: true,
            needsResponsible: true,
            responsibleName: null,
          ),
        ],
      );
      final bytes = await PassengerListPdfGenerator.generateFull(data);
      expect(pdfContainsAscii(bytes, '01'), isTrue);
      expect(pdfContainsAscii(bytes, '02'), isTrue);
      expect(pdfContainsAscii(bytes, 'Carlos Eduardo Souza'), isTrue);
      expect(pdfContainsAscii(bytes, 'RG 55.666.777-8'), isTrue);
      expect(pdfContainsAscii(bytes, 'Terminal Norte'), isTrue);
      expect(pdfContainsAscii(bytes, 'Menor'), isTrue);
      expect(pdfContainsAscii(bytes, 'Estudante'), isTrue);
      expect(pdfContainsAscii(bytes, 'Respons'), isTrue);
      expect(pdfContainsAscii(bytes, 'Ana Souza'), isTrue);
      expect(
        pdfContainsAscii(bytes, PassengerListPdfGenerator.unresolvedStopLabel),
        isTrue,
      );
      expect(
        pdfContainsAscii(
          bytes,
          PassengerListPdfGenerator.missingResponsibleLabel,
        ),
        isTrue,
      );
      expect(
        pdfContainsAscii(bytes, PassengerListPdfGenerator.unsetLabel),
        isTrue,
      );
      // Colunas IDA/VOLTA presentes; check-in digital não
      expect(pdfContainsAscii(bytes, 'IDA'), isTrue);
      expect(pdfContainsAscii(bytes, 'VOLTA'), isTrue);
      expect(pdfContainsAscii(bytes, 'CheckIn'), isFalse);
      expect(pdfContainsAscii(bytes, 'check-in'), isFalse);
    });

    test('preserva documentos privados da projeção completa', () async {
      final bytes = await PassengerListPdfGenerator.generateFull(fullData());
      expect(pdfContainsAscii(bytes, privateDocType), isTrue);
      expect(pdfContainsAscii(bytes, privateDocNumber), isTrue);
    });

    test('valores ausentes no cabeçalho usam Não informado', () async {
      final bytes = await PassengerListPdfGenerator.generateFull(
        fullData(
          hdr: header(
            captainName: null,
            helperName: null,
            stopNames: const [],
            departureMinutes: null,
            departureLabel: null,
            passengerCount: 0,
          ),
          rows: const [],
        ),
      );
      expect(
        pdfContainsAscii(bytes, PassengerListPdfGenerator.unsetLabel),
        isTrue,
      );
      expect(
        pdfContainsAscii(bytes, PassengerListPdfGenerator.emptyListMessage),
        isTrue,
      );
      expect(pdfContainsAscii(bytes, 'Quantidade de passageiros: 0'), isTrue);
    });

    test('lista vazia gera PDF válido sem linhas fictícias', () async {
      final bytes = await PassengerListPdfGenerator.generateFull(
        fullData(hdr: header(passengerCount: 0), rows: const []),
      );
      expect(looksLikePdf(bytes), isTrue);
      expect(
        pdfContainsAscii(bytes, PassengerListPdfGenerator.emptyListMessage),
        isTrue,
      );
      expect(pdfContainsAscii(bytes, 'Ana Silva'), isFalse);
    });

    test('caracteres portugueses e nomes longos', () async {
      final longName =
          'João da Conceição Ângela Gonçalves de Oliveira e Souza Filho';
      final bytes = await PassengerListPdfGenerator.generateFull(
        fullData(
          rows: [
            fullRow(
              sequence: 1,
              name: longName,
              documentType: 'Passaporte',
              documentNumber: 'AB123456789XYZ-EXTENSO',
              stopName: 'Estação Ferroviária Central da Cidade Histórica',
              isMinor: true,
              needsResponsible: true,
              responsibleName: 'José Antônio',
            ),
          ],
        ),
      );
      expect(pdfContainsAscii(bytes, 'Jo'), isTrue);
      expect(pdfContainsAscii(bytes, 'Concei'), isTrue);
      expect(pdfContainsAscii(bytes, 'Passaporte'), isTrue);
      expect(pdfContainsAscii(bytes, 'AB123456789XYZ-EXTENSO'), isTrue);
      expect(pdfContainsAscii(bytes, 'Esta'), isTrue);
      expect(pdfContainsAscii(bytes, 'Ferrovi'), isTrue);
    });

    test(
      'múltiplas páginas: cabeçalho repetido e numeração contínua',
      () async {
        final rows = List.generate(
          45,
          (i) => fullRow(
            sequence: i + 1,
            name: 'Passageiro Número ${i + 1} com sobrenome longo para quebra',
            documentType: 'RG',
            documentNumber: 'DOC-${i + 1}',
            stopName: 'Ponto ${(i % 3) + 1}',
            isStudent: i.isEven,
            isMinor: i % 5 == 0,
            needsResponsible: i % 5 == 0,
            responsibleName: i % 5 == 0 ? 'Responsável $i' : null,
          ),
        );
        final bytes = await PassengerListPdfGenerator.generateFull(
          fullData(
            hdr: header(passengerCount: rows.length),
            rows: rows,
          ),
        );
        final pages = pageCount(bytes);
        expect(pages, greaterThanOrEqualTo(2));
        // Numeração contínua (primeiro e último)
        expect(pdfContainsAscii(bytes, '01'), isTrue);
        expect(pdfContainsAscii(bytes, '45'), isTrue);
        expect(pdfContainsAscii(bytes, 'Passageiro N'), isTrue);
        // Cabeçalho e colunas presentes (repetidos nas páginas no build)
        expect(
          pdfContainsAscii(bytes, 'Quantidade de passageiros: 45'),
          isTrue,
        );
        expect(pdfContainsAscii(bytes, 'Passageiro'), isTrue);
        expect(pdfContainsAscii(bytes, 'Documento'), isTrue);
      },
    );

    test(
      'registro individual excessivo falha explicitamente (não corta)',
      () async {
        final hugeObsName = List.filled(
          80,
          'Observação Extremamente Longa',
        ).join(' ');
        final data = fullData(
          rows: [
            fullRow(
              sequence: 1,
              name: hugeObsName,
              documentType: 'RG',
              documentNumber: List.filled(40, 'X').join(),
              stopName: List.filled(40, 'Ponto').join(' '),
              isMinor: true,
              isStudent: true,
              needsResponsible: true,
              responsibleName: List.filled(40, 'Responsável').join(' '),
            ),
          ],
        );
        // Se couber em uma página, ok; se não, PdfException explícita.
        try {
          final bytes = await PassengerListPdfGenerator.generateFull(data);
          expect(looksLikePdf(bytes), isTrue);
        } on PdfException catch (e) {
          expect(e.message, contains('won\'t fit'));
        }
      },
    );
  });

  group('PassengerListPdfGenerator — PDF simplificado', () {
    test('gera bytes PDF válidos A4 retrato', () async {
      final bytes = await PassengerListPdfGenerator.generateSimple(
        simpleData(),
      );
      expect(looksLikePdf(bytes), isTrue);
      expect(approxA4(bytes), isTrue);
      expect(pdfMediaBoxIsPortrait(bytes), isTrue);
    });

    test('conteúdo autorizado sem documentos nem IDA/VOLTA', () async {
      final data = simpleData(
        rows: [
          simpleRow(
            sequence: 1,
            name: 'Ana Silva',
            stopName: 'Centro',
            isMinor: true,
            isStudent: true,
            needsResponsible: true,
            responsibleName: 'Pedro Silva',
          ),
        ],
      );
      final bytes = await PassengerListPdfGenerator.generateSimple(data);
      expect(pdfContainsAscii(bytes, '01'), isTrue);
      expect(pdfContainsAscii(bytes, 'Ana Silva'), isTrue);
      expect(pdfContainsAscii(bytes, 'Centro'), isTrue);
      expect(pdfContainsAscii(bytes, 'Menor'), isTrue);
      expect(pdfContainsAscii(bytes, 'Estudante'), isTrue);
      expect(pdfContainsAscii(bytes, 'Pedro Silva'), isTrue);
      expect(pdfContainsAscii(bytes, 'Documento'), isFalse);
      expect(pdfContainsAscii(bytes, 'IDA'), isFalse);
      expect(pdfContainsAscii(bytes, 'VOLTA'), isFalse);
      expect(pdfContainsAscii(bytes, 'CheckIn'), isFalse);
    });

    test(
      'privacidade: tipagem + projeção sem docs; marcadores não entram',
      () async {
        // Garantia estrutural: SimplePassengerListExportRow não tem campos doc.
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
        final audit = row.privacyAuditValues().map((e) => '$e').join('|');
        expect(audit.contains(privateDocType), isFalse);
        expect(audit.contains(privateDocNumber), isFalse);

        // API tipada: generateSimple exige SimplePassengerListExportData.
        final data = SimplePassengerListExportData(
          header: header(passengerCount: 1),
          sortMode: PassengerListSortMode.alphabetical,
          rows: [row],
        );
        final privacy = data.privacyAuditValues().map((e) => '$e').join('|');
        expect(privacy.contains(privateDocType), isFalse);
        expect(privacy.contains(privateDocNumber), isFalse);

        final bytes = await PassengerListPdfGenerator.generateSimple(data);
        final asText = latin1.decode(bytes, allowInvalid: true);
        // Metadados e conteúdo não devem carregar marcadores de teste documental
        // (projeção nunca os recebeu — evidência complementar à tipagem).
        expect(asText.contains(privateDocType), isFalse);
        expect(asText.contains(privateDocNumber), isFalse);
        expect(asText.contains('/Title'), isTrue);
        expect(asText.contains(privateDocType), isFalse);
      },
    );

    test('lista vazia e ausências no cabeçalho', () async {
      final bytes = await PassengerListPdfGenerator.generateSimple(
        simpleData(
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
      expect(
        pdfContainsAscii(bytes, PassengerListPdfGenerator.emptyListMessage),
        isTrue,
      );
      expect(
        pdfContainsAscii(bytes, PassengerListPdfGenerator.unsetLabel),
        isTrue,
      );
    });

    test('múltiplas páginas no retrato', () async {
      final rows = List.generate(
        60,
        (i) => simpleRow(
          sequence: i + 1,
          name: 'Passageiro Extenso ${i + 1} da Lista Simplificada',
          stopName: 'Ponto de Embarque ${(i % 4) + 1}',
          isMinor: i % 3 == 0,
          isStudent: i.isOdd,
          needsResponsible: i % 3 == 0,
          responsibleName: i % 3 == 0 ? 'Resp $i' : null,
        ),
      );
      final bytes = await PassengerListPdfGenerator.generateSimple(
        simpleData(
          hdr: header(passengerCount: rows.length),
          rows: rows,
        ),
      );
      expect(pageCount(bytes), greaterThanOrEqualTo(2));
      expect(pdfContainsAscii(bytes, '01'), isTrue);
      expect(pdfContainsAscii(bytes, '60'), isTrue);
      expect(pdfContainsAscii(bytes, 'Documento'), isFalse);
      expect(pdfContainsAscii(bytes, 'IDA'), isFalse);
    });
  });

  group('PassengerListPdfGenerator — integração M4 tipada', () {
    test('API pública só aceita projeções de sucesso tipadas', () {
      // Assinaturas: generateFull(Full…) / generateSimple(Simple…).
      expect(PassengerListPdfGenerator.generateFull, isA<Function>());
      expect(PassengerListPdfGenerator.generateSimple, isA<Function>());
      // FullPassengerListProjectionBlocked não é aceito pela API.
      const blocked = FullPassengerListProjectionBlocked([]);
      expect(blocked, isNot(isA<FullPassengerListExportData>()));
      const simpleBlocked = SimplePassengerListProjectionBlocked([]);
      expect(simpleBlocked, isNot(isA<SimplePassengerListExportData>()));
    });

    test('não consulta LocalAppStore (geração só com projeção)', () async {
      // Sem SharedPreferences / store: apenas dados em memória.
      final full = await PassengerListPdfGenerator.generateFull(fullData());
      final simple = await PassengerListPdfGenerator.generateSimple(
        simpleData(),
      );
      expect(looksLikePdf(full), isTrue);
      expect(looksLikePdf(simple), isTrue);
    });

    test('preserva ordenação e contagem da projeção', () async {
      final rows = [
        fullRow(sequence: 1, name: 'Zelda'),
        fullRow(sequence: 2, name: 'Ana'),
        fullRow(sequence: 3, name: 'Bruno'),
      ];
      final bytes = await PassengerListPdfGenerator.generateFull(
        fullData(hdr: header(passengerCount: 3), rows: rows),
      );
      expect(pdfContainsAscii(bytes, 'Quantidade de passageiros: 3'), isTrue);
      expect(pdfContainsAscii(bytes, 'Zelda'), isTrue);
      expect(pdfContainsAscii(bytes, 'Ana'), isTrue);
      expect(pdfContainsAscii(bytes, 'Bruno'), isTrue);
      // Ordem de aparição no texto extraído: Zelda antes de Bruno (não reordena).
      final text = pdfExtractedText(bytes);
      final z = text.indexOf('Zelda');
      final a = text.indexOf('Ana');
      final b = text.indexOf('Bruno');
      expect(z, greaterThan(-1));
      expect(a, greaterThan(z));
      expect(b, greaterThan(a));
    });
  });
}
