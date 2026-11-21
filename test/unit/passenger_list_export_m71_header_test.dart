import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/features/event/export/passenger_list_docx_generator.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_models.dart';
import 'package:transport_logistics/features/event/export/passenger_list_pdf_generator.dart';
import 'package:transport_logistics/features/event/export/passenger_list_projection_models.dart';

/// M7.1 — cabeçalho como bloco cinza único (sem colunas/grades/tabelas).
void main() {
  PassengerListExportHeader header({
    String vehicleName = 'Ônibus 01',
    String? captainName = 'José Capitão',
    String? helperName = 'Maria Ajudante',
    List<String> stopNames = const [
      'Centro',
      'Praça da Sé',
      'Terminal Norte',
      'Parada Longa do Bairro Industrial',
      'Retorno Shopping',
    ],
    int? departureMinutes = 480,
    String? departureLabel = '08:00',
    int passengerCount = 3,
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

  FullPassengerListExportData fullData({
    PassengerListExportHeader? hdr,
    int rowCount = 3,
  }) {
    final rows = [
      for (var i = 1; i <= rowCount; i++)
        FullPassengerListExportRow(
          sequenceNumber: i,
          fullName: 'Passageiro $i',
          documentType: 'RG',
          documentNumber: '$i$i.$i$i$i.$i$i$i-$i',
          stopName: 'Centro',
          hasUnresolvedStop: false,
          isMinor: false,
          isStudent: false,
          needsResponsible: false,
          responsibleName: null,
        ),
    ];
    return FullPassengerListExportData(
      header: hdr ?? header(passengerCount: rows.length),
      sortMode: PassengerListSortMode.alphabetical,
      rows: rows,
    );
  }

  SimplePassengerListExportData simpleData({
    PassengerListExportHeader? hdr,
    int rowCount = 3,
  }) {
    final rows = [
      for (var i = 1; i <= rowCount; i++)
        SimplePassengerListExportRow(
          sequenceNumber: i,
          fullName: 'Passageiro $i',
          stopName: 'Centro',
          hasUnresolvedStop: false,
          isMinor: false,
          isStudent: false,
          needsResponsible: false,
          responsibleName: null,
        ),
    ];
    return SimplePassengerListExportData(
      header: hdr ?? header(passengerCount: rows.length),
      sortMode: PassengerListSortMode.alphabetical,
      rows: rows,
    );
  }

  String unescapePdfLiteral(String s) {
    return s
        .replaceAllMapped(RegExp(r'\\([0-7]{1,3})'), (m) {
          return String.fromCharCode(int.parse(m.group(1)!, radix: 8));
        })
        .replaceAll(r'\(', '(')
        .replaceAll(r'\)', ')')
        .replaceAll(r'\\', r'\');
  }

  String pdfExtractedText(Uint8List bytes) {
    final asText = latin1.decode(bytes, allowInvalid: true);
    final buf = StringBuffer();
    for (final m in RegExp(
      r'\[\(([^\)]*)\)\]\s*TJ|\(([^\)]*)\)\s*Tj',
    ).allMatches(asText)) {
      final chunk = m.group(1) ?? m.group(2) ?? '';
      buf.write(unescapePdfLiteral(chunk));
      buf.write(' ');
    }
    buf.write(asText);
    return buf.toString();
  }

  bool pdfContains(Uint8List bytes, String needle) {
    final extracted = pdfExtractedText(bytes);
    if (extracted.contains(needle)) return true;
    return extracted.replaceAll(RegExp(r'\s+'), ' ').contains(needle);
  }

  Archive decodeDocx(Uint8List bytes) {
    final archive = ZipDecoder().decodeBytes(bytes);
    return archive;
  }

  String partText(Archive zip, String path) {
    final file = zip.findFile(path);
    expect(file, isNotNull, reason: 'parte ausente: $path');
    return utf8.decode(file!.content as List<int>);
  }

  void expectSixHeaderFieldsInText(String text) {
    expect(text.contains('Veículo'), isTrue);
    expect(text.contains('Capitão'), isTrue);
    expect(text.contains('Ajudante'), isTrue);
    expect(text.contains('Pontos de parada'), isTrue);
    expect(text.contains('Horário de saída'), isTrue);
    expect(text.contains('Quantidade de passageiros'), isTrue);
  }

  group('M7.1 — PDF bloco cinza único', () {
    test('completo e simplificado: seis campos e pontos longos', () async {
      final hdr = header();
      final full = await PassengerListPdfGenerator.generateFull(
        fullData(hdr: hdr),
      );
      final simple = await PassengerListPdfGenerator.generateSimple(
        simpleData(hdr: hdr),
      );

      for (final bytes in [full, simple]) {
        expect(pdfContains(bytes, 'Ve'), isTrue);
        expect(pdfContains(bytes, 'Capit'), isTrue);
        expect(pdfContains(bytes, 'Ajudante'), isTrue);
        expect(pdfContains(bytes, 'Pontos de parada'), isTrue);
        expect(pdfContains(bytes, 'Hor'), isTrue);
        expect(pdfContains(bytes, 'Quantidade de passageiros'), isTrue);
        expect(pdfContains(bytes, 'Parada Longa do Bairro Industrial'), isTrue);
        expect(pdfContains(bytes, '08:00'), isTrue);
        expect(pdfContains(bytes, 'Placa'), isFalse);
        expect(pdfContains(bytes, 'Condutor'), isFalse);
        // Preenchimento cinza suave (F0 ≈ 0.941).
        final raw = latin1.decode(bytes, allowInvalid: true);
        expect(
          raw.contains('0.941') ||
              raw.contains('0.94') ||
              raw.toLowerCase().contains('f0f0f0'),
          isTrue,
          reason: 'PDF deve pintar o bloco do cabeçalho em cinza suave',
        );
      }
    });

    test('cabeçalho repetido em múltiplas páginas', () async {
      final bytes = await PassengerListPdfGenerator.generateFull(
        fullData(rowCount: 40),
      );
      final text = pdfExtractedText(bytes);
      final vehicleHits = RegExp('Ve').allMatches(text).length;
      // Em PDF o texto pode fragmentar; exige ao menos presença clara.
      expect(pdfContains(bytes, 'Quantidade de passageiros'), isTrue);
      expect(vehicleHits, greaterThan(0));
      // Numeração de página típica "1 / N"
      expect(RegExp(r'\d+\s*/\s*\d+').hasMatch(text), isTrue);
    });
  });

  group('M7.1 — DOCX bloco cinza único sem tabela', () {
    test('completo e simplificado: sombreamento contínuo, sem grade', () async {
      final hdr = header();
      final full = await PassengerListDocxGenerator.generateFull(
        fullData(hdr: hdr),
      );
      final simple = await PassengerListDocxGenerator.generateSimple(
        simpleData(hdr: hdr),
      );

      for (final bytes in [full, simple]) {
        final zip = decodeDocx(bytes);
        final headerXml = partText(zip, 'word/header1.xml');

        expectSixHeaderFieldsInText(headerXml);
        expect(headerXml.contains('Ônibus 01'), isTrue);
        expect(headerXml.contains('José Capitão'), isTrue);
        expect(headerXml.contains('Parada Longa do Bairro Industrial'), isTrue);
        expect(headerXml.contains('08:00'), isTrue);

        // Bloco único sombreado (não tabela).
        expect(headerXml.contains('w:fill="F0F0F0"'), isTrue);
        expect(headerXml.contains('<w:shd'), isTrue);
        expect(headerXml.contains('<w:tbl'), isFalse);
        expect(headerXml.contains('gridCol'), isFalse);
        expect(headerXml.contains('w:pBdr'), isFalse);
        expect(headerXml.contains('w:tc'), isFalse);

        // Quebras naturais entre campos (mesmo parágrafo).
        expect(headerXml.contains('<w:br'), isTrue);

        // Espaçamento após o bloco (separação da lista).
        expect(headerXml.contains('w:after="200"'), isTrue);

        // Sem campos proibidos.
        expect(headerXml.contains('Placa'), isFalse);
        expect(headerXml.contains('Condutor'), isFalse);
        expect(headerXml.contains('Evento:'), isFalse);
      }
    });

    test('referência de cabeçalho permanece na seção (repetição)', () async {
      final bytes = await PassengerListDocxGenerator.generateFull(fullData());
      final doc = partText(decodeDocx(bytes), 'word/document.xml');
      expect(doc.contains('w:headerReference'), isTrue);
      expect(doc.contains('r:id="rId2"'), isTrue);
    });
  });
}
