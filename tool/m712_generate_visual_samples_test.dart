// Geração de amostras PDF para inspeção visual M7.1.2 (não faz parte da suíte CI).
// Executar:
//   flutter test tool/m712_generate_visual_samples_test.dart
//
// Os arquivos permanecem em build/visual-review/m711/.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:transport_logistics/features/event/export/passenger_list_export_models.dart';
import 'package:transport_logistics/features/event/export/passenger_list_pdf_generator.dart';
import 'package:transport_logistics/features/event/export/passenger_list_projection_models.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('M7.1.2 gera amostras PDF sintéticas para revisão visual', () async {
    final outDir = Directory('build/visual-review/m711');
    await outDir.create(recursive: true);

    final fullBytes = await PassengerListPdfGenerator.generateFull(
      _fullSample(),
    );
    final simpleBytes = await PassengerListPdfGenerator.generateSimple(
      _simpleSample(),
    );

    final fullPath = File('${outDir.path}/lista-completa.pdf');
    final simplePath = File('${outDir.path}/lista-simplificada.pdf');
    await fullPath.writeAsBytes(fullBytes);
    await simplePath.writeAsBytes(simpleBytes);

    expect(await fullPath.exists(), isTrue);
    expect(await simplePath.exists(), isTrue);
    expect(fullBytes.length, greaterThan(1000));
    expect(simpleBytes.length, greaterThan(1000));

    // ignore: avoid_print
    print('OK ${fullPath.absolute.path}');
    // ignore: avoid_print
    print('OK ${simplePath.absolute.path}');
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

const _stops = [
  'Praça da Sé',
  'Terminal Norte',
  'Estação Central',
  'Parada Bairro Industrial Extenso',
  'Retorno Shopping Plaza',
];

const _first = [
  'Ana',
  'Bruno',
  'Carla',
  'Diego',
  'Érica',
  'Fábio',
  'Gabriela',
  'Henrique',
  'Íris',
  'João',
  'Karina',
  'Lucas',
  'Márcia',
  'Nélson',
  'Olívia',
];

const _last = [
  'Silva',
  'Souza',
  'Oliveira',
  'Santos',
  'Ferreira',
  'Almeida',
  'Pereira',
  'Rodrigues',
  'Nascimento',
  'Costa',
];

FullPassengerListExportData _fullSample() {
  const n = 45;
  final rows = <FullPassengerListExportRow>[
    for (var i = 1; i <= n; i++)
      FullPassengerListExportRow(
        sequenceNumber: i,
        fullName: _syntheticName(i, long: i % 7 == 0),
        documentType: i % 3 == 0 ? 'CPF' : 'RG',
        documentNumber: i % 3 == 0
            ? '${100 + i}.${200 + i}.${300 + i}-${i % 10}'
            : '${10 + i}.${100 + i}.${200 + i}-${i % 9}',
        stopName: _stops[(i - 1) % _stops.length],
        hasUnresolvedStop: false,
        isMinor: i % 11 == 0,
        isStudent: i % 5 == 0,
        needsResponsible: i % 11 == 0 || i % 13 == 0,
        responsibleName: (i % 11 == 0 || i % 13 == 0)
            ? 'Responsável ${_first[i % _first.length]} ${_last[i % _last.length]}'
            : null,
      ),
  ];
  return FullPassengerListExportData(
    header: _header(n),
    sortMode: PassengerListSortMode.alphabetical,
    rows: rows,
  );
}

SimplePassengerListExportData _simpleSample() {
  const n = 60;
  final rows = <SimplePassengerListExportRow>[
    for (var i = 1; i <= n; i++)
      SimplePassengerListExportRow(
        sequenceNumber: i,
        fullName: _syntheticName(i, long: i % 6 == 0),
        stopName: _stops[(i - 1) % _stops.length],
        hasUnresolvedStop: false,
        isMinor: i % 10 == 0,
        isStudent: i % 4 == 0,
        needsResponsible: i % 10 == 0,
        responsibleName: i % 10 == 0
            ? 'Responsável ${_first[i % _first.length]}'
            : null,
      ),
  ];
  return SimplePassengerListExportData(
    header: _header(n),
    sortMode: PassengerListSortMode.byStop,
    rows: rows,
  );
}

String _syntheticName(int i, {required bool long}) {
  final a = _first[(i - 1) % _first.length];
  final b = _last[(i - 1) % _last.length];
  if (!long) return '$a $b';
  return '$a $b da Conceição ${_last[(i + 3) % _last.length]}';
}
