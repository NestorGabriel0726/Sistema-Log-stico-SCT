// Geração de amostras PDF/DOCX para inspeção visual E5 (não faz parte da suíte CI).
// Executar:
//   flutter test tool/e5_generate_visual_samples_test.dart
//
// Os arquivos permanecem em build/visual-review/e5/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/features/event/export/passenger_list_colo_group_colors.dart';
import 'package:transport_logistics/features/event/export/passenger_list_docx_generator.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_models.dart';
import 'package:transport_logistics/features/event/export/passenger_list_pdf_generator.dart';
import 'package:transport_logistics/features/event/export/passenger_list_projection_models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('E5 gera amostras PDF/DOCX sintéticas para revisão visual', () async {
    final outDir = Directory('build/visual-review/e5');
    await outDir.create(recursive: true);

    final colors = PassengerListColoGroupColors.assign(const [
      'joao',
      'carlos',
    ]);
    final joaoColor = colors['joao']!;
    final carlosColor = colors['carlos']!;

    for (final mode in PassengerListSortMode.values) {
      final full = _fullSample(mode, joaoColor, carlosColor);
      final simple = _simpleSample(mode, joaoColor, carlosColor);
      final tag = mode == PassengerListSortMode.alphabetical
          ? 'alpha'
          : 'ponto';

      final fullPdf = await PassengerListPdfGenerator.generateFull(full);
      final simplePdf = await PassengerListPdfGenerator.generateSimple(simple);
      final fullDocx = await PassengerListDocxGenerator.generateFull(full);
      final simpleDocx = await PassengerListDocxGenerator.generateSimple(
        simple,
      );

      await File(
        '${outDir.path}/lista-completa-$tag.pdf',
      ).writeAsBytes(fullPdf);
      await File(
        '${outDir.path}/lista-simplificada-$tag.pdf',
      ).writeAsBytes(simplePdf);
      await File(
        '${outDir.path}/lista-completa-$tag.docx',
      ).writeAsBytes(fullDocx);
      await File(
        '${outDir.path}/lista-simplificada-$tag.docx',
      ).writeAsBytes(simpleDocx);

      expect(fullPdf.length, greaterThan(1000));
      expect(simplePdf.length, greaterThan(1000));
      expect(fullDocx.length, greaterThan(1000));
      expect(simpleDocx.length, greaterThan(1000));
    }

    // ignore: avoid_print
    print('OK ${outDir.absolute.path}');
    // ignore: avoid_print
    print(
      'Cores João=${PassengerListColoGroupColors.toDocxHex(joaoColor)} '
      'Carlos=${PassengerListColoGroupColors.toDocxHex(carlosColor)}',
    );
  });
}

PassengerListExportHeader _header(int count) {
  return PassengerListExportHeader(
    vehicleName: 'Ônibus Expresso São José',
    captainName: 'José Antônio da Silva',
    helperName: 'Maria Conceição Oliveira',
    stopNames: const [
      'Praça da Sé',
      'Terminal Norte',
      'Estação Central',
      'Parada Bairro Industrial Extenso',
      'Retorno Shopping Plaza',
    ],
    departureMinutes: 480,
    departureLabel: '08:00',
    passengerCount: count,
  );
}

List<_SamplePax> _people(int joaoColor, int carlosColor) {
  return [
    _SamplePax(
      name: 'Ana COLO da Conceição',
      stop: 'Estação Central',
      stopSeq: 3,
      isColo: true,
      responsibleName: 'João Responsável',
      fill: joaoColor,
      docType: 'Certidão',
      docNumber: 'COLO-ANA-SYN',
    ),
    _SamplePax(
      name: 'Bruno Passageiro',
      stop: 'Praça da Sé',
      stopSeq: 1,
      docType: 'CPF',
      docNumber: '100.200.300-40',
    ),
    _SamplePax(
      name: 'Carlos Tutor',
      stop: 'Terminal Norte',
      stopSeq: 2,
      linked: const ['Maria COLO'],
      fill: carlosColor,
      docType: 'RG',
      docNumber: '11.222.333-4',
    ),
    _SamplePax(
      name: 'Érica Sem Vínculo Extenso da Silva',
      stop: 'Retorno Shopping Plaza',
      stopSeq: 5,
      docType: 'CPF',
      docNumber: '555.666.777-88',
    ),
    _SamplePax(
      name: 'João Responsável',
      stop: 'Praça da Sé',
      stopSeq: 1,
      linked: const ['Ana COLO da Conceição', 'Pedro COLO'],
      fill: joaoColor,
      docType: 'CPF',
      docNumber: '123.456.789-00',
    ),
    _SamplePax(
      name: 'Maria COLO',
      stop: 'Parada Bairro Industrial Extenso',
      stopSeq: 4,
      isColo: true,
      responsibleName: 'Carlos Tutor',
      fill: carlosColor,
      docType: 'Certidão',
      docNumber: 'COLO-MARIA-SYN',
    ),
    _SamplePax(
      name: 'Miguel Menor',
      stop: 'Terminal Norte',
      stopSeq: 2,
      isMinor: true,
      needsResponsible: true,
      responsibleName: 'Tutor Menor',
      docType: 'Certidão',
      docNumber: 'MENOR-SYN-1',
    ),
    _SamplePax(
      name: 'Pedro COLO',
      stop: 'Retorno Shopping Plaza',
      stopSeq: 5,
      isColo: true,
      responsibleName: 'João Responsável',
      fill: joaoColor,
      docType: 'Certidão',
      docNumber: 'COLO-PEDRO-SYN',
    ),
    for (var i = 1; i <= 40; i++)
      _SamplePax(
        name: 'Passageiro Extra ${i.toString().padLeft(2, '0')} Avila',
        stop: const [
          'Praca da Se',
          'Terminal Norte',
          'Estacao Central',
          'Parada Bairro Industrial Extenso',
          'Retorno Shopping Plaza',
        ][i % 5],
        stopSeq: (i % 5) + 1,
        isStudent: i % 4 == 0,
        docType: i % 2 == 0 ? 'CPF' : 'RG',
        docNumber: 'XTRA-$i',
      ),
  ];
}

FullPassengerListExportData _fullSample(
  PassengerListSortMode mode,
  int joaoColor,
  int carlosColor,
) {
  final ordered = _order(_people(joaoColor, carlosColor), mode);
  return FullPassengerListExportData(
    header: _header(ordered.length),
    sortMode: mode,
    rows: [
      for (var i = 0; i < ordered.length; i++)
        FullPassengerListExportRow(
          sequenceNumber: i + 1,
          fullName: ordered[i].name,
          documentType: ordered[i].docType,
          documentNumber: ordered[i].docNumber,
          stopName: ordered[i].stop,
          hasUnresolvedStop: false,
          isMinor: ordered[i].isMinor,
          isStudent: ordered[i].isStudent,
          needsResponsible: ordered[i].needsResponsible || ordered[i].isColo,
          responsibleName: ordered[i].responsibleName,
          isColo: ordered[i].isColo,
          linkedColoNames: ordered[i].linked,
          groupFillArgb: ordered[i].fill,
        ),
    ],
  );
}

SimplePassengerListExportData _simpleSample(
  PassengerListSortMode mode,
  int joaoColor,
  int carlosColor,
) {
  final ordered = _order(_people(joaoColor, carlosColor), mode);
  return SimplePassengerListExportData(
    header: _header(ordered.length),
    sortMode: mode,
    rows: [
      for (var i = 0; i < ordered.length; i++)
        SimplePassengerListExportRow(
          sequenceNumber: i + 1,
          fullName: ordered[i].name,
          stopName: ordered[i].stop,
          hasUnresolvedStop: false,
          isMinor: ordered[i].isMinor,
          isStudent: ordered[i].isStudent,
          needsResponsible: ordered[i].needsResponsible || ordered[i].isColo,
          responsibleName: ordered[i].responsibleName,
          isColo: ordered[i].isColo,
          linkedColoNames: ordered[i].linked,
          groupFillArgb: ordered[i].fill,
        ),
    ],
  );
}

List<_SamplePax> _order(List<_SamplePax> people, PassengerListSortMode mode) {
  final copy = [...people];
  if (mode == PassengerListSortMode.alphabetical) {
    copy.sort((a, b) => a.name.compareTo(b.name));
  } else {
    copy.sort((a, b) {
      final c = a.stopSeq.compareTo(b.stopSeq);
      return c != 0 ? c : a.name.compareTo(b.name);
    });
  }
  return copy;
}

class _SamplePax {
  final String name;
  final String stop;
  final int stopSeq;
  final bool isColo;
  final bool isMinor;
  final bool isStudent;
  final bool needsResponsible;
  final String? responsibleName;
  final List<String> linked;
  final int? fill;
  final String docType;
  final String docNumber;

  const _SamplePax({
    required this.name,
    required this.stop,
    required this.stopSeq,
    this.isColo = false,
    this.isMinor = false,
    this.isStudent = false,
    this.needsResponsible = false,
    this.responsibleName,
    this.linked = const [],
    this.fill,
    required this.docType,
    required this.docNumber,
  });
}
