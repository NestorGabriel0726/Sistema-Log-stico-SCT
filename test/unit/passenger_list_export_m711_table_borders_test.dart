import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/features/event/export/passenger_list_docx_generator.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_models.dart';
import 'package:transport_logistics/features/event/export/passenger_list_pdf_generator.dart';
import 'package:transport_logistics/features/event/export/passenger_list_projection_models.dart';

/// M7.1.1 — divisórias verticais/horizontais das tabelas PDF (DOCX só inspeção).
void main() {
  PassengerListExportHeader header({int passengerCount = 3}) {
    return PassengerListExportHeader(
      vehicleName: 'Ônibus 01',
      captainName: 'José Capitão',
      helperName: 'Maria Ajudante',
      stopNames: const ['Centro', 'Praça da Sé', 'Terminal Norte'],
      departureMinutes: 480,
      departureLabel: '08:00',
      passengerCount: passengerCount,
    );
  }

  FullPassengerListExportData fullData({int rowCount = 3}) {
    final rows = [
      for (var i = 1; i <= rowCount; i++)
        FullPassengerListExportRow(
          sequenceNumber: i,
          fullName: 'Passageiro $i',
          documentType: 'RG',
          documentNumber: '12.345.678-$i',
          stopName: i.isOdd ? 'Centro' : 'Praça da Sé',
          hasUnresolvedStop: false,
          isMinor: false,
          isStudent: false,
          needsResponsible: false,
          responsibleName: null,
        ),
    ];
    return FullPassengerListExportData(
      header: header(passengerCount: rows.length),
      sortMode: PassengerListSortMode.alphabetical,
      rows: rows,
    );
  }

  SimplePassengerListExportData simpleData({int rowCount = 3}) {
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
      header: header(passengerCount: rows.length),
      sortMode: PassengerListSortMode.alphabetical,
      rows: rows,
    );
  }

  String pdfRaw(Uint8List bytes) => latin1.decode(bytes, allowInvalid: true);

  /// Conta retângulos de traço típicos de borda no stream (operador `re` + `S`).
  int countStrokedRects(Uint8List bytes) {
    final raw = pdfRaw(bytes);
    return RegExp(r'\bre\b').allMatches(raw).length;
  }

  String partText(Archive zip, String path) {
    final file = zip.findFile(path);
    expect(file, isNotNull);
    return utf8.decode(file!.content as List<int>);
  }

  group('M7.1.1 — configuração estrutural PDF', () {
    test('completa: 7 colunas ⇒ 6 divisórias verticais internas', () {
      expect(PassengerListPdfGenerator.verticalDividerCount(7), 6);
      expect(PassengerListPdfGenerator.tableDividerWidth, greaterThan(0.4));
      expect(PassengerListPdfGenerator.tableDividerWidth, lessThan(1.2));
    });

    test('simplificada: 4 colunas ⇒ 3 divisórias verticais internas', () {
      expect(PassengerListPdfGenerator.verticalDividerCount(4), 3);
    });
  });

  group('M7.1.1 — PDF completo e simplificado', () {
    test(
      'gera PDF com mais traços de borda que só o contorno da linha',
      () async {
        final full = await PassengerListPdfGenerator.generateFull(fullData());
        final simple = await PassengerListPdfGenerator.generateSimple(
          simpleData(),
        );

        // Com divisórias internas, o número de `re` sobe vs. apenas borda externa.
        // 3 linhas de dados + cabeçalho: várias células com borda esquerda.
        expect(countStrokedRects(full), greaterThan(20));
        expect(countStrokedRects(simple), greaterThan(12));

        final fullText = pdfRaw(full);
        final simpleText = pdfRaw(simple);
        expect(fullText.contains('IDA'), isTrue);
        expect(fullText.contains('VOLTA'), isTrue);
        expect(simpleText.contains('IDA'), isFalse);
        expect(simpleText.contains('VOLTA'), isFalse);
      },
    );

    test('quadrículos IDA/VOLTA e lista longa preservados', () async {
      final bytes = await PassengerListPdfGenerator.generateFull(
        fullData(rowCount: 35),
      );
      final raw = pdfRaw(bytes);
      expect(raw.contains('IDA'), isTrue);
      expect(raw.contains('VOLTA'), isTrue);
      // Checkbox ~11×11 + divisórias internas geram muitos retângulos.
      expect(countStrokedRects(bytes), greaterThan(40));
      // Lista longa deve gerar documento substancial (paginação coberta em M5).
      expect(bytes.length, greaterThan(5000));
      expect(RegExp(r'/Type\s*/Page\b').allMatches(raw).length, greaterThan(1));
    });

    test(
      'amostras temporárias para inspeção visual (apagadas ao fim)',
      () async {
        final dir = await Directory.systemTemp.createTemp('sct_m711_');
        addTearDown(() async {
          if (await dir.exists()) await dir.delete(recursive: true);
        });

        final fullPath =
            '${dir.path}${Platform.pathSeparator}lista_completa.pdf';
        final simplePath =
            '${dir.path}${Platform.pathSeparator}lista_simplificada.pdf';

        await File(fullPath).writeAsBytes(
          await PassengerListPdfGenerator.generateFull(fullData(rowCount: 5)),
        );
        await File(simplePath).writeAsBytes(
          await PassengerListPdfGenerator.generateSimple(
            simpleData(rowCount: 5),
          ),
        );

        expect(await File(fullPath).exists(), isTrue);
        expect(await File(simplePath).exists(), isTrue);
        expect(await File(fullPath).length(), greaterThan(500));
        expect(await File(simplePath).length(), greaterThan(500));
      },
    );
  });

  group('M7.1.1 — DOCX (inspeção; sem alteração se já correto)', () {
    test('tabela com insideV/insideH e bordas externas', () async {
      final bytes = await PassengerListDocxGenerator.generateFull(fullData());
      final doc = partText(
        ZipDecoder().decodeBytes(bytes),
        'word/document.xml',
      );

      expect(doc.contains('<w:tblBorders>'), isTrue);
      expect(doc.contains('<w:insideV'), isTrue);
      expect(doc.contains('<w:insideH'), isTrue);
      expect(doc.contains('<w:top '), isTrue);
      expect(doc.contains('<w:left '), isTrue);
      expect(doc.contains('<w:bottom '), isTrue);
      expect(doc.contains('<w:right '), isTrue);
      expect(doc.contains('w:color="888888"'), isTrue);
      // Cabeçalho compacto: bloco cinza; grade interna sem bordas visíveis.
      final hdr = partText(ZipDecoder().decodeBytes(bytes), 'word/header1.xml');
      expect(hdr.contains('w:fill="F0F0F0"'), isTrue);
      expect(hdr.contains('w:val="nil"'), isTrue);
      expect(hdr.contains('Quantidade de passageiros'), isTrue);
    });
  });

  group('M7.1.1 — cabeçalho M7.1 preservado no PDF', () {
    test('bloco cinza e seis campos intactos', () async {
      final bytes = await PassengerListPdfGenerator.generateFull(fullData());
      final raw = pdfRaw(bytes);
      expect(
        raw.contains('0.941') || raw.contains('0.94'),
        isTrue,
        reason: 'preenchimento #F0F0F0 do cabeçalho',
      );
      expect(
        raw.contains('Quantidade de passageiros') || raw.contains('Quantidade'),
        isTrue,
      );
    });
  });
}
