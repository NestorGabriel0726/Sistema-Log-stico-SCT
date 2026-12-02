import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

import 'passenger_list_colo_group_colors.dart';
import 'passenger_list_export_models.dart';
import 'passenger_list_projection_models.dart';

/// Geração de DOCX (OOXML) A4 a partir das projeções tipadas da M4.
///
/// Empacota XML UTF-8 em ZIP via [archive]. Não consulta store, check-in
/// digital nem DTOs M3. Não reordena nem renumera.
abstract class PassengerListDocxGenerator {
  static const unsetLabel = 'Não informado';
  static const unresolvedStopLabel = 'Sem ponto identificado';
  static const missingResponsibleLabel = 'Responsável não informado';
  static const emptyListMessage = 'Nenhum passageiro na lista.';

  /// Margem ~11 mm em twips (1 mm ≈ 56,7 twips).
  static const _marginTwips = 624;

  /// A4 em twips: 210 mm × 297 mm.
  static const _a4ShortTwips = 11906;
  static const _a4LongTwips = 16838;

  static const _fullUsableTwips = _a4LongTwips - (2 * _marginTwips);
  static const _simpleUsableTwips = _a4ShortTwips - (2 * _marginTwips);

  /// Proporções alinhadas ao PDF M5.
  static const _fullFlex = [1, 5, 4, 3, 4, 1, 1];
  static const _simpleFlex = [1, 5, 4, 5];

  /// Lado do quadrículo IDA/VOLTA (~11 pt ≈ 220 twips).
  static const _checkboxTwips = 220;

  /// Fundo cinza suave do bloco de cabeçalho (M7.1) — OOXML hex.
  static const _headerBlockFill = 'F0F0F0';

  /// DOCX completo (capitão) — A4 paisagem.
  static Future<Uint8List> generateFull(
    FullPassengerListExportData data,
  ) async {
    final colWidths = _distributeWidths(_fullUsableTwips, _fullFlex);
    final headerXml = _buildSectionHeaderXml(data.header);
    final tableXml = _buildFullTableXml(data.rows, colWidths);
    final body = '$tableXml${_sectPrXml(landscape: true)}';
    return _encodePackage(headerXml: headerXml, documentBody: body);
  }

  /// DOCX simplificado (passageiros) — A4 retrato.
  ///
  /// Aceita exclusivamente [SimplePassengerListExportData].
  static Future<Uint8List> generateSimple(
    SimplePassengerListExportData data,
  ) async {
    final colWidths = _distributeWidths(_simpleUsableTwips, _simpleFlex);
    final headerXml = _buildSectionHeaderXml(data.header);
    final tableXml = _buildSimpleTableXml(data.rows, colWidths);
    final body = '$tableXml${_sectPrXml(landscape: false)}';
    return _encodePackage(headerXml: headerXml, documentBody: body);
  }

  // ── Empacotamento OOXML ──────────────────────────────────────────────────

  static Uint8List _encodePackage({
    required String headerXml,
    required String documentBody,
  }) {
    final archive = Archive();
    void add(String path, String xml) {
      archive.addFile(ArchiveFile.bytes(path, utf8.encode(xml)));
    }

    add('[Content_Types].xml', _contentTypesXml);
    add('_rels/.rels', _packageRelsXml);
    add('docProps/core.xml', _corePropsXml);
    add('docProps/app.xml', _appPropsXml);
    add('word/document.xml', _documentXml(documentBody));
    add('word/styles.xml', _stylesXml);
    add('word/settings.xml', _settingsXml);
    add('word/header1.xml', headerXml);
    add('word/_rels/document.xml.rels', _documentRelsXml);

    return ZipEncoder().encodeBytes(archive);
  }

  static const _contentTypesXml =
      '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
  <Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>
  <Override PartName="/word/settings.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.settings+xml"/>
  <Override PartName="/word/header1.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.header+xml"/>
  <Override PartName="/docProps/core.xml" ContentType="application/vnd.openxmlformats-package.core-properties+xml"/>
  <Override PartName="/docProps/app.xml" ContentType="application/vnd.openxmlformats-officedocument.extended-properties+xml"/>
</Types>''';

  static const _packageRelsXml =
      '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/package/2006/relationships/metadata/core-properties" Target="docProps/core.xml"/>
  <Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/extended-properties" Target="docProps/app.xml"/>
</Relationships>''';

  static const _documentRelsXml =
      '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/header" Target="header1.xml"/>
  <Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/settings" Target="settings.xml"/>
</Relationships>''';

  /// Metadados genéricos sem dados pessoais ou documentais.
  static const _corePropsXml =
      '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties"
 xmlns:dc="http://purl.org/dc/elements/1.1/"
 xmlns:dcterms="http://purl.org/dc/terms/"
 xmlns:dcmitype="http://purl.org/dc/dcmitype/"
 xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
  <dc:title>Lista de passageiros</dc:title>
  <dc:creator>SCT</dc:creator>
  <cp:lastModifiedBy>SCT</cp:lastModifiedBy>
</cp:coreProperties>''';

  static const _appPropsXml =
      '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Properties xmlns="http://schemas.openxmlformats.org/officeDocument/2006/extended-properties"
 xmlns:vt="http://schemas.openxmlformats.org/officeDocument/2006/docPropsVTypes">
  <Application>SCT</Application>
</Properties>''';

  static const _settingsXml =
      '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:settings xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:zoom w:percent="100"/>
</w:settings>''';

  static const _stylesXml =
      '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:docDefaults>
    <w:rPrDefault>
      <w:rPr>
        <w:rFonts w:ascii="Calibri" w:hAnsi="Calibri" w:cs="Calibri"/>
        <w:sz w:val="17"/>
        <w:szCs w:val="17"/>
        <w:color w:val="1A1A1A"/>
      </w:rPr>
    </w:rPrDefault>
    <w:pPrDefault>
      <w:pPr>
        <w:spacing w:after="40" w:line="240" w:lineRule="auto"/>
      </w:pPr>
    </w:pPrDefault>
  </w:docDefaults>
  <w:style w:type="paragraph" w:default="1" w:styleId="Normal">
    <w:name w:val="Normal"/>
    <w:qFormat/>
  </w:style>
  <w:style w:type="paragraph" w:styleId="Header">
    <w:name w:val="header"/>
    <w:basedOn w:val="Normal"/>
  </w:style>
</w:styles>''';

  static String _documentXml(String bodyInner) {
    return '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"
 xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
  <w:body>
$bodyInner
  </w:body>
</w:document>''';
  }

  static String _sectPrXml({required bool landscape}) {
    final w = landscape ? _a4LongTwips : _a4ShortTwips;
    final h = landscape ? _a4ShortTwips : _a4LongTwips;
    final orient = landscape ? ' w:orient="landscape"' : '';
    return '''
    <w:sectPr>
      <w:headerReference w:type="default" r:id="rId2"/>
      <w:pgSz w:w="$w" w:h="$h"$orient/>
      <w:pgMar w:top="$_marginTwips" w:right="$_marginTwips" w:bottom="$_marginTwips" w:left="$_marginTwips" w:header="426" w:footer="426"/>
    </w:sectPr>''';
  }

  // ── Cabeçalho de seção (6 campos — bloco cinza compacto 3×2) ─────────────

  /// Tabela 3×2 sombreada sem bordas (bloco visual único).
  static String _buildSectionHeaderXml(PassengerListExportHeader header) {
    final stops = header.stopNames.isEmpty
        ? unsetLabel
        : header.stopNames.join(' / ');
    final departure = header.departureLabel?.trim().isNotEmpty == true
        ? header.departureLabel!.trim()
        : unsetLabel;
    final vehicle = header.vehicleName.trim().isEmpty
        ? unsetLabel
        : header.vehicleName.trim();

    final fields = <(String, String)>[
      ('Veículo', vehicle),
      ('Capitão', _orUnset(header.captainName)),
      ('Ajudante', _orUnset(header.helperName)),
      ('Pontos de parada', stops),
      ('Horário de saída', departure),
      ('Quantidade de passageiros', header.passengerQuantityLabel),
    ];

    final rows = StringBuffer();
    for (var row = 0; row < 2; row++) {
      rows.write('<w:tr>');
      for (var col = 0; col < 3; col++) {
        final (label, value) = fields[row * 3 + col];
        rows.write('''
    <w:tc>
      <w:tcPr>
        <w:tcW w:w="3120" w:type="dxa"/>
        <w:shd w:val="clear" w:color="auto" w:fill="$_headerBlockFill"/>
        <w:tcBorders>
          <w:top w:val="nil"/><w:left w:val="nil"/>
          <w:bottom w:val="nil"/><w:right w:val="nil"/>
        </w:tcBorders>
      </w:tcPr>
      <w:p>
        <w:pPr>
          <w:spacing w:before="60" w:after="60"/>
          <w:ind w:left="80" w:right="80"/>
        </w:pPr>
        ${_headerFieldRunsXml(label, value)}
      </w:p>
    </w:tc>''');
      }
      rows.write('</w:tr>');
    }

    return '''<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<w:hdr xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
  <w:tbl>
    <w:tblPr>
      <w:tblW w:w="9360" w:type="dxa"/>
      <w:tblBorders>
        <w:top w:val="nil"/><w:left w:val="nil"/>
        <w:bottom w:val="nil"/><w:right w:val="nil"/>
        <w:insideH w:val="nil"/><w:insideV w:val="nil"/>
      </w:tblBorders>
      <w:shd w:val="clear" w:color="auto" w:fill="$_headerBlockFill"/>
    </w:tblPr>
$rows
  </w:tbl>
  <w:p>
    <w:pPr>
      <w:spacing w:before="0" w:after="200"/>
    </w:pPr>
  </w:p>
</w:hdr>''';
  }

  static String _headerFieldRunsXml(String label, String value) {
    return '''
    <w:r>
      <w:rPr><w:b/><w:sz w:val="19"/><w:szCs w:val="19"/><w:color w:val="1A1A1A"/></w:rPr>
      <w:t xml:space="preserve">${escapeXml('$label: ')}</w:t>
    </w:r>
    <w:r>
      <w:rPr><w:sz w:val="19"/><w:szCs w:val="19"/><w:color w:val="333333"/></w:rPr>
      <w:t xml:space="preserve">${escapeXml(value)}</w:t>
    </w:r>''';
  }

  // ── Tabelas ──────────────────────────────────────────────────────────────

  static String _buildFullTableXml(
    List<FullPassengerListExportRow> rows,
    List<int> colWidths,
  ) {
    final buf = StringBuffer()
      ..write(_tableOpen(colWidths))
      ..write(
        _headerRowXml(
          const [
            'Nº',
            'Passageiro',
            'Documento',
            'Ponto de embarque',
            'Observações',
            'IDA',
            'VOLTA',
          ],
          colWidths,
          centerIndexes: const {0, 5, 6},
        ),
      );

    if (rows.isEmpty) {
      buf.write(_emptyListRowXml(colWidths, emptyListMessage));
    } else {
      for (final row in rows) {
        final shade = _groupShading(row.groupFillArgb);
        buf.write(
          _dataRowXml([
            _textCell(
              row.sequenceNumber.toString().padLeft(2, '0'),
              colWidths[0],
              center: true,
              shading: shade,
            ),
            _textCell(_orUnset(row.fullName), colWidths[1], shading: shade),
            _textCell(
              formatDocument(row.documentType, row.documentNumber),
              colWidths[2],
              shading: shade,
            ),
            _textCell(
              formatStop(row.stopName, row.hasUnresolvedStop),
              colWidths[3],
              shading: shade,
            ),
            _textCell(
              formatObservations(
                isMinor: row.isMinor,
                isStudent: row.isStudent,
                needsResponsible: row.needsResponsible,
                responsibleName: row.responsibleName,
                isColo: row.isColo,
                linkedColoNames: row.linkedColoNames,
              ),
              colWidths[4],
              shading: shade,
            ),
            _checkboxCell(colWidths[5], shading: shade),
            _checkboxCell(colWidths[6], shading: shade),
          ]),
        );
      }
    }
    buf.write('</w:tbl>');
    return buf.toString();
  }

  static String _buildSimpleTableXml(
    List<SimplePassengerListExportRow> rows,
    List<int> colWidths,
  ) {
    final buf = StringBuffer()
      ..write(_tableOpen(colWidths))
      ..write(
        _headerRowXml(
          const ['Nº', 'Passageiro', 'Ponto de embarque', 'Observações'],
          colWidths,
          centerIndexes: const {0},
        ),
      );

    if (rows.isEmpty) {
      buf.write(_emptyListRowXml(colWidths, emptyListMessage));
    } else {
      for (final row in rows) {
        final shade = _groupShading(row.groupFillArgb);
        buf.write(
          _dataRowXml([
            _textCell(
              row.sequenceNumber.toString().padLeft(2, '0'),
              colWidths[0],
              center: true,
              shading: shade,
            ),
            _textCell(_orUnset(row.fullName), colWidths[1], shading: shade),
            _textCell(
              formatStop(row.stopName, row.hasUnresolvedStop),
              colWidths[2],
              shading: shade,
            ),
            _textCell(
              formatObservations(
                isMinor: row.isMinor,
                isStudent: row.isStudent,
                needsResponsible: row.needsResponsible,
                responsibleName: row.responsibleName,
                isColo: row.isColo,
                linkedColoNames: row.linkedColoNames,
              ),
              colWidths[3],
              shading: shade,
            ),
          ]),
        );
      }
    }
    buf.write('</w:tbl>');
    return buf.toString();
  }

  static String _tableOpen(List<int> colWidths) {
    final grid = colWidths.map((w) => '<w:gridCol w:w="$w"/>').join();
    final total = colWidths.fold<int>(0, (a, b) => a + b);
    return '''
    <w:tbl>
      <w:tblPr>
        <w:tblW w:w="$total" w:type="dxa"/>
        <w:tblLayout w:type="fixed"/>
        <w:tblBorders>
          <w:top w:val="single" w:sz="4" w:space="0" w:color="888888"/>
          <w:left w:val="single" w:sz="4" w:space="0" w:color="888888"/>
          <w:bottom w:val="single" w:sz="4" w:space="0" w:color="888888"/>
          <w:right w:val="single" w:sz="4" w:space="0" w:color="888888"/>
          <w:insideH w:val="single" w:sz="4" w:space="0" w:color="888888"/>
          <w:insideV w:val="single" w:sz="4" w:space="0" w:color="888888"/>
        </w:tblBorders>
      </w:tblPr>
      <w:tblGrid>$grid</w:tblGrid>''';
  }

  static String _headerRowXml(
    List<String> labels,
    List<int> colWidths, {
    Set<int> centerIndexes = const {},
  }) {
    final cells = StringBuffer();
    for (var i = 0; i < labels.length; i++) {
      cells.write(
        _textCell(
          labels[i],
          colWidths[i],
          bold: true,
          center: centerIndexes.contains(i),
          shading: 'D9D9D9',
        ),
      );
    }
    return '''
      <w:tr>
        <w:trPr>
          <w:tblHeader/>
          <w:cantSplit/>
        </w:trPr>
$cells
      </w:tr>''';
  }

  static String _dataRowXml(List<String> cells) {
    return '''
      <w:tr>
        <w:trPr>
          <w:cantSplit/>
        </w:trPr>
${cells.join()}
      </w:tr>''';
  }

  static String _emptyListRowXml(List<int> colWidths, String message) {
    final total = colWidths.fold<int>(0, (a, b) => a + b);
    final span = colWidths.length;
    return '''
      <w:tr>
        <w:trPr><w:cantSplit/></w:trPr>
        <w:tc>
          <w:tcPr>
            <w:tcW w:w="$total" w:type="dxa"/>
            <w:gridSpan w:val="$span"/>
          </w:tcPr>
          <w:p>
            <w:pPr>
              <w:spacing w:before="60" w:after="60"/>
            </w:pPr>
            <w:r>
              <w:rPr><w:i/><w:color w:val="555555"/><w:sz w:val="17"/></w:rPr>
              <w:t xml:space="preserve">${escapeXml(message)}</w:t>
            </w:r>
          </w:p>
        </w:tc>
      </w:tr>''';
  }

  static String _textCell(
    String text,
    int width, {
    bool bold = false,
    bool center = false,
    String? shading,
  }) {
    final boldXml = bold ? '<w:b/>' : '';
    final jc = center ? '<w:jc w:val="center"/>' : '<w:jc w:val="left"/>';
    final shade = shading == null
        ? ''
        : '<w:shd w:val="clear" w:color="auto" w:fill="$shading"/>';
    final content = text.isEmpty
        ? '<w:r><w:rPr>$boldXml<w:sz w:val="17"/><w:szCs w:val="17"/></w:rPr></w:r>'
        : '''<w:r>
          <w:rPr>$boldXml<w:sz w:val="17"/><w:szCs w:val="17"/></w:rPr>
          <w:t xml:space="preserve">${escapeXml(text)}</w:t>
        </w:r>''';
    return '''
        <w:tc>
          <w:tcPr>
            <w:tcW w:w="$width" w:type="dxa"/>
            $shade
            <w:vAlign w:val="center"/>
          </w:tcPr>
          <w:p>
            <w:pPr>
              $jc
              <w:spacing w:before="40" w:after="40"/>
            </w:pPr>
            $content
          </w:p>
        </w:tc>''';
  }

  static String? _groupShading(int? argb) {
    if (argb == null) return null;
    return PassengerListColoGroupColors.toDocxHex(argb);
  }

  /// Quadrículo vazio via tabela 1×1 com bordas (não depende de glifo).
  static String _checkboxCell(int width, {String? shading}) {
    final shade = shading == null
        ? ''
        : '<w:shd w:val="clear" w:color="auto" w:fill="$shading"/>';
    return '''
        <w:tc>
          <w:tcPr>
            <w:tcW w:w="$width" w:type="dxa"/>
            $shade
            <w:vAlign w:val="center"/>
          </w:tcPr>
          <w:tbl>
            <w:tblPr>
              <w:tblW w:w="$_checkboxTwips" w:type="dxa"/>
              <w:jc w:val="center"/>
              <w:tblBorders>
                <w:top w:val="single" w:sz="12" w:space="0" w:color="333333"/>
                <w:left w:val="single" w:sz="12" w:space="0" w:color="333333"/>
                <w:bottom w:val="single" w:sz="12" w:space="0" w:color="333333"/>
                <w:right w:val="single" w:sz="12" w:space="0" w:color="333333"/>
              </w:tblBorders>
            </w:tblPr>
            <w:tblGrid>
              <w:gridCol w:w="$_checkboxTwips"/>
            </w:tblGrid>
            <w:tr>
              <w:trPr>
                <w:trHeight w:val="$_checkboxTwips" w:hRule="exact"/>
              </w:trPr>
              <w:tc>
                <w:tcPr>
                  <w:tcW w:w="$_checkboxTwips" w:type="dxa"/>
                  <w:tcMar>
                    <w:top w:w="0" w:type="dxa"/>
                    <w:left w:w="0" w:type="dxa"/>
                    <w:bottom w:w="0" w:type="dxa"/>
                    <w:right w:w="0" w:type="dxa"/>
                  </w:tcMar>
                </w:tcPr>
                <w:p>
                  <w:pPr>
                    <w:spacing w:before="0" w:after="0"/>
                  </w:pPr>
                </w:p>
              </w:tc>
            </w:tr>
          </w:tbl>
          <w:p>
            <w:pPr>
              <w:spacing w:before="0" w:after="0"/>
            </w:pPr>
          </w:p>
        </w:tc>''';
  }

  // ── Utilitários ──────────────────────────────────────────────────────────

  static List<int> _distributeWidths(int usable, List<int> flex) {
    final totalFlex = flex.fold<int>(0, (a, b) => a + b);
    final widths = <int>[];
    var allocated = 0;
    for (var i = 0; i < flex.length; i++) {
      if (i == flex.length - 1) {
        widths.add(usable - allocated);
      } else {
        final w = (usable * flex[i] / totalFlex).floor();
        widths.add(w);
        allocated += w;
      }
    }
    return widths;
  }

  static String escapeXml(String value) {
    return value
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;')
        .replaceAll('"', '&quot;')
        .replaceAll("'", '&apos;');
  }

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
