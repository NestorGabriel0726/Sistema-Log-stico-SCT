import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'passenger_list_export_models.dart';
import 'passenger_list_projection_models.dart';

/// Geração de PDFs A4 a partir das projeções tipadas da M4 (somente bytes).
///
/// Não consulta store, check-in digital nem DTOs M3. Não reordena nem renumera.
abstract class PassengerListPdfGenerator {
  static const unsetLabel = 'Não informado';
  static const unresolvedStopLabel = 'Sem ponto identificado';
  static const missingResponsibleLabel = 'Responsável não informado';
  static const emptyListMessage = 'Nenhum passageiro na lista.';

  static const _margin = pw.EdgeInsets.all(11 * PdfPageFormat.mm);
  static const _tableFontSize = 8.5;
  static const _headerFontSize = 9.5;

  /// Fundo cinza muito suave do bloco de cabeçalho (M7.1).
  static final _headerBlockFill = PdfColor.fromInt(0xFFF0F0F0);

  /// Espaço entre o bloco cinza e a tabela de passageiros.
  static const _headerToTableGap = 14.0;

  /// Divisórias da tabela (M7.1.1): discretas, legíveis em P&B.
  static const tableDividerWidth = 0.55;

  static const tableDividerColor = PdfColors.grey600;

  /// Quantidade de divisórias verticais internas (entre colunas).
  static int verticalDividerCount(int columnCount) =>
      columnCount <= 1 ? 0 : columnCount - 1;

  /// PDF completo (capitão) — A4 paisagem.
  static Future<Uint8List> generateFull(
    FullPassengerListExportData data,
  ) async {
    final doc = pw.Document(
      title: 'Lista completa de passageiros',
      author: 'SCT',
      subject: 'Lista operacional - capitao',
      creator: 'SCT',
      compress: false,
    );

    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4.landscape,
        margin: _margin,
        header: (context) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            _documentHeader(data.header),
            pw.SizedBox(height: _headerToTableGap),
            _fullColumnHeader(),
          ],
        ),
        footer: (context) => _pageFooter(context),
        build: (context) {
          if (data.rows.isEmpty) {
            return [
              pw.Padding(
                padding: const pw.EdgeInsets.only(top: 12),
                child: pw.Text(
                  emptyListMessage,
                  style: pw.TextStyle(
                    fontSize: _tableFontSize,
                    fontStyle: pw.FontStyle.italic,
                    color: PdfColors.grey700,
                  ),
                ),
              ),
            ];
          }
          return [
            for (final row in data.rows)
              pw.Inseparable(child: _fullDataRow(row)),
          ];
        },
      ),
    );

    return doc.save();
  }

  /// PDF simplificado (passageiros) — A4 retrato.
  ///
  /// Aceita exclusivamente [SimplePassengerListExportData].
  static Future<Uint8List> generateSimple(
    SimplePassengerListExportData data,
  ) async {
    final doc = pw.Document(
      title: 'Lista simplificada de passageiros',
      author: 'SCT',
      subject: 'Lista operacional - passageiros',
      creator: 'SCT',
      compress: false,
    );

    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: _margin,
        header: (context) => pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.stretch,
          children: [
            _documentHeader(data.header),
            pw.SizedBox(height: _headerToTableGap),
            _simpleColumnHeader(),
          ],
        ),
        footer: (context) => _pageFooter(context),
        build: (context) {
          if (data.rows.isEmpty) {
            return [
              pw.Padding(
                padding: const pw.EdgeInsets.only(top: 12),
                child: pw.Text(
                  emptyListMessage,
                  style: pw.TextStyle(
                    fontSize: _tableFontSize,
                    fontStyle: pw.FontStyle.italic,
                    color: PdfColors.grey700,
                  ),
                ),
              ),
            ];
          }
          return [
            for (final row in data.rows)
              pw.Inseparable(child: _simpleDataRow(row)),
          ];
        },
      ),
    );

    return doc.save();
  }

  // ── Cabeçalho (6 campos — bloco cinza compacto em colunas) ───────────────

  /// Bloco cinza contínuo com grade interna 3×2 (sem bordas de tabela).
  static pw.Widget _documentHeader(PassengerListExportHeader header) {
    final stops = header.stopNames.isEmpty
        ? unsetLabel
        : header.stopNames.join(' / ');
    final departure = header.departureLabel?.trim().isNotEmpty == true
        ? header.departureLabel!.trim()
        : unsetLabel;

    final fields = <(String, String)>[
      (
        'Veículo',
        header.vehicleName.trim().isEmpty
            ? unsetLabel
            : header.vehicleName.trim(),
      ),
      ('Capitão', _orUnset(header.captainName)),
      ('Ajudante', _orUnset(header.helperName)),
      ('Pontos de parada', stops),
      ('Horário de saída', departure),
      ('Quantidade de passageiros', header.passengerQuantityLabel),
    ];

    return pw.Container(
      width: double.infinity,
      padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: pw.BoxDecoration(
        color: _headerBlockFill,
        borderRadius: const pw.BorderRadius.all(pw.Radius.circular(4)),
      ),
      child: pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          for (var row = 0; row < 2; row++) ...[
            if (row > 0) pw.SizedBox(height: 4),
            pw.Row(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                for (var col = 0; col < 3; col++) ...[
                  if (col > 0) pw.SizedBox(width: 8),
                  pw.Expanded(
                    child: _headerField(
                      fields[row * 3 + col].$1,
                      fields[row * 3 + col].$2,
                    ),
                  ),
                ],
              ],
            ),
          ],
        ],
      ),
    );
  }

  static pw.Widget _headerField(String label, String value) {
    return pw.RichText(
      text: pw.TextSpan(
        children: [
          pw.TextSpan(
            text: '$label: ',
            style: pw.TextStyle(
              fontSize: _headerFontSize,
              fontWeight: pw.FontWeight.bold,
              color: PdfColors.grey900,
            ),
          ),
          pw.TextSpan(
            text: value,
            style: const pw.TextStyle(
              fontSize: _headerFontSize,
              color: PdfColors.grey800,
            ),
          ),
        ],
      ),
    );
  }

  static pw.Widget _pageFooter(pw.Context context) {
    return pw.Container(
      alignment: pw.Alignment.centerRight,
      margin: const pw.EdgeInsets.only(top: 4),
      child: pw.Text(
        '${context.pageNumber} / ${context.pagesCount}',
        style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600),
      ),
    );
  }

  // ── Tabela completa ──────────────────────────────────────────────────────

  static const _fullFlex = [1, 5, 4, 3, 4, 1, 1];

  static pw.Widget _fullColumnHeader() {
    return _rowShell(
      flexes: _fullFlex,
      cells: const [
        'Nº',
        'Passageiro',
        'Documento',
        'Ponto de embarque',
        'Observações',
        'IDA',
        'VOLTA',
      ],
      isHeader: true,
      alignments: const [
        pw.Alignment.center,
        pw.Alignment.centerLeft,
        pw.Alignment.centerLeft,
        pw.Alignment.centerLeft,
        pw.Alignment.centerLeft,
        pw.Alignment.center,
        pw.Alignment.center,
      ],
    );
  }

  static pw.Widget _fullDataRow(FullPassengerListExportRow row) {
    return _rowShell(
      flexes: _fullFlex,
      cells: [
        row.sequenceNumber.toString().padLeft(2, '0'),
        _orUnset(row.fullName),
        formatDocument(row.documentType, row.documentNumber),
        formatStop(row.stopName, row.hasUnresolvedStop),
        formatObservations(
          isMinor: row.isMinor,
          isStudent: row.isStudent,
          needsResponsible: row.needsResponsible,
          responsibleName: row.responsibleName,
          isColo: row.isColo,
          linkedColoNames: row.linkedColoNames,
        ),
        null, // IDA checkbox
        null, // VOLTA checkbox
      ],
      isHeader: false,
      checkboxSlots: const {5, 6},
      alignments: const [
        pw.Alignment.center,
        pw.Alignment.centerLeft,
        pw.Alignment.centerLeft,
        pw.Alignment.centerLeft,
        pw.Alignment.centerLeft,
        pw.Alignment.center,
        pw.Alignment.center,
      ],
      rowFillArgb: row.groupFillArgb,
    );
  }

  // ── Tabela simplificada ──────────────────────────────────────────────────

  static const _simpleFlex = [1, 5, 4, 5];

  static pw.Widget _simpleColumnHeader() {
    return _rowShell(
      flexes: _simpleFlex,
      cells: const ['Nº', 'Passageiro', 'Ponto de embarque', 'Observações'],
      isHeader: true,
      alignments: const [
        pw.Alignment.center,
        pw.Alignment.centerLeft,
        pw.Alignment.centerLeft,
        pw.Alignment.centerLeft,
      ],
    );
  }

  static pw.Widget _simpleDataRow(SimplePassengerListExportRow row) {
    return _rowShell(
      flexes: _simpleFlex,
      cells: [
        row.sequenceNumber.toString().padLeft(2, '0'),
        _orUnset(row.fullName),
        formatStop(row.stopName, row.hasUnresolvedStop),
        formatObservations(
          isMinor: row.isMinor,
          isStudent: row.isStudent,
          needsResponsible: row.needsResponsible,
          responsibleName: row.responsibleName,
          isColo: row.isColo,
          linkedColoNames: row.linkedColoNames,
        ),
      ],
      isHeader: false,
      alignments: const [
        pw.Alignment.center,
        pw.Alignment.centerLeft,
        pw.Alignment.centerLeft,
        pw.Alignment.centerLeft,
      ],
      rowFillArgb: row.groupFillArgb,
    );
  }

  // ── Layout de linha ──────────────────────────────────────────────────────

  static pw.Widget _rowShell({
    required List<int> flexes,
    required List<String?> cells,
    required bool isHeader,
    required List<pw.Alignment> alignments,
    Set<int> checkboxSlots = const {},
    int? rowFillArgb,
  }) {
    assert(flexes.length == cells.length);
    assert(alignments.length == cells.length);

    // TableBorder.verticalInside desenha divisórias em toda a altura da linha
    // (Row + stretch falhava com altura infinita no MultiPage).
    final side = pw.BorderSide(
      width: tableDividerWidth,
      color: tableDividerColor,
    );

    final pw.BoxDecoration? decoration;
    if (isHeader) {
      decoration = const pw.BoxDecoration(color: PdfColors.grey300);
    } else if (rowFillArgb != null) {
      decoration = pw.BoxDecoration(color: PdfColor.fromInt(rowFillArgb));
    } else {
      decoration = null;
    }

    return pw.Table(
      border: pw.TableBorder(
        top: side,
        bottom: side,
        left: side,
        right: side,
        verticalInside: side,
      ),
      defaultVerticalAlignment: pw.TableCellVerticalAlignment.middle,
      columnWidths: {
        for (var i = 0; i < flexes.length; i++)
          i: pw.FlexColumnWidth(flexes[i].toDouble()),
      },
      children: [
        pw.TableRow(
          decoration: decoration,
          children: [
            for (var i = 0; i < cells.length; i++)
              pw.Padding(
                padding: const pw.EdgeInsets.symmetric(
                  vertical: 4,
                  horizontal: 3,
                ),
                child: pw.Align(
                  alignment: alignments[i],
                  child: checkboxSlots.contains(i)
                      ? _emptyCheckbox()
                      : pw.Text(
                          cells[i] ?? '',
                          style: pw.TextStyle(
                            fontSize: _tableFontSize,
                            fontWeight: isHeader
                                ? pw.FontWeight.bold
                                : pw.FontWeight.normal,
                            color: PdfColors.grey900,
                          ),
                        ),
                ),
              ),
          ],
        ),
      ],
    );
  }

  static pw.Widget _emptyCheckbox() {
    return pw.Container(
      width: 11,
      height: 11,
      decoration: pw.BoxDecoration(
        border: pw.Border.all(width: 0.9, color: PdfColors.grey800),
      ),
    );
  }

  // ── Formatação compartilhada (testável) ──────────────────────────────────

  static String _orUnset(String? value) {
    final trimmed = value?.trim();
    if (trimmed == null || trimmed.isEmpty) return unsetLabel;
    return trimmed;
  }

  static String formatDocument(String? type, String? number) {
    final t = type?.trim();
    final n = number?.trim();
    final hasType = t != null && t.isNotEmpty;
    final hasNumber = n != null && n.isNotEmpty;
    if (!hasType && !hasNumber) return unsetLabel;
    if (!hasType) return n!;
    if (!hasNumber) return '$t - $unsetLabel';
    return '$t $n';
  }

  static String formatStop(String? stopName, bool hasUnresolvedStop) {
    if (hasUnresolvedStop) return unresolvedStopLabel;
    return _orUnset(stopName);
  }

  static String formatObservations({
    required bool isMinor,
    required bool isStudent,
    required bool needsResponsible,
    required String? responsibleName,
    bool isColo = false,
    List<String> linkedColoNames = const [],
  }) {
    final parts = <String>[];
    if (isColo) {
      parts.add('Colo');
      final resp = responsibleName?.trim();
      if (resp == null || resp.isEmpty) {
        parts.add(missingResponsibleLabel);
      } else {
        parts.add('Responsável: $resp');
      }
    } else {
      if (isMinor) parts.add('Menor');
      if (isStudent) parts.add('Estudante');
      if (needsResponsible) {
        final resp = responsibleName?.trim();
        if (resp == null || resp.isEmpty) {
          parts.add(missingResponsibleLabel);
        } else {
          parts.add('Responsável: $resp');
        }
      }
      final linked = linkedColoNames
          .map((n) => n.trim())
          .where((n) => n.isNotEmpty)
          .toList();
      if (linked.isNotEmpty) {
        parts.add('Responsável pelos Colos: ${linked.join(', ')}');
      }
    }
    return parts.isEmpty ? '' : parts.join(' | ');
  }
}
