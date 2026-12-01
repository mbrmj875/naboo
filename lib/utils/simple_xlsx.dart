import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';

/// كاتب xlsx صغير: ورقة واحدة، صف عناوين عريض، اتجاه من اليمين لليسار.
/// الأرقام تُكتب أرقاماً (تُجمع في Excel) والنصوص نصوصاً مضمّنة.
class SimpleXlsx {
  SimpleXlsx._();

  static Uint8List build({
    required String sheetName,
    required List<String> headers,
    required List<List<Object?>> rows,
    List<double>? columnWidths,
    bool rightToLeft = true,
  }) {
    final sheet = StringBuffer()
      ..write('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>')
      ..write('<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">')
      ..write('<sheetViews><sheetView workbookViewId="0"')
      ..write(rightToLeft ? ' rightToLeft="1"' : '')
      ..write('><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/>')
      ..write('</sheetView></sheetViews>');
    if (columnWidths != null && columnWidths.isNotEmpty) {
      sheet.write('<cols>');
      for (var i = 0; i < columnWidths.length; i++) {
        sheet.write('<col min="${i + 1}" max="${i + 1}" width="${columnWidths[i]}" customWidth="1"/>');
      }
      sheet.write('</cols>');
    }
    sheet.write('<sheetData>');
    void writeRow(int r, List<Object?> cells, {bool header = false}) {
      sheet.write('<row r="$r">');
      for (var c = 0; c < cells.length; c++) {
        final ref = '${_col(c)}$r';
        final v = cells[c];
        final style = header ? ' s="1"' : (v is num ? ' s="2"' : '');
        if (v == null) {
          sheet.write('<c r="$ref"$style/>');
        } else if (v is num) {
          sheet.write('<c r="$ref"$style><v>$v</v></c>');
        } else {
          sheet.write('<c r="$ref" t="inlineStr"$style><is><t xml:space="preserve">${_esc(v.toString())}</t></is></c>');
        }
      }
      sheet.write('</row>');
    }

    writeRow(1, headers, header: true);
    for (var i = 0; i < rows.length; i++) {
      writeRow(i + 2, rows[i]);
    }
    sheet.write('</sheetData></worksheet>');

    final name = _esc(sheetName.length > 31 ? sheetName.substring(0, 31) : sheetName);
    final files = <String, String>{
      '[Content_Types].xml':
          '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
          '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
          '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
          '<Default Extension="xml" ContentType="application/xml"/>'
          '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
          '<Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'
          '<Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>'
          '</Types>',
      '_rels/.rels':
          '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
          '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
          '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>'
          '</Relationships>',
      'xl/workbook.xml':
          '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
          '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
          'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
          '<sheets><sheet name="$name" sheetId="1" r:id="rId1"/></sheets></workbook>',
      'xl/_rels/workbook.xml.rels':
          '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
          '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
          '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>'
          '<Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>'
          '</Relationships>',
      'xl/styles.xml':
          '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
          '<styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">'
          '<numFmts count="1"><numFmt numFmtId="164" formatCode="#,##0"/></numFmts>'
          '<fonts count="2"><font><sz val="11"/><name val="Arial"/></font>'
          '<font><b/><sz val="11"/><name val="Arial"/></font></fonts>'
          '<fills count="3"><fill><patternFill patternType="none"/></fill>'
          '<fill><patternFill patternType="gray125"/></fill>'
          '<fill><patternFill patternType="solid"><fgColor rgb="FFF3E7B3"/></patternFill></fill></fills>'
          '<borders count="1"><border/></borders>'
          '<cellStyleXfs count="1"><xf/></cellStyleXfs>'
          '<cellXfs count="3"><xf/>'
          '<xf fontId="1" fillId="2" applyFont="1" applyFill="1"/>'
          '<xf numFmtId="164" applyNumberFormat="1"/></cellXfs>'
          '</styleSheet>',
      'xl/worksheets/sheet1.xml': sheet.toString(),
    };
    final archive = Archive();
    files.forEach((path, content) {
      final bytes = utf8.encode(content);
      archive.addFile(ArchiveFile(path, bytes.length, bytes));
    });
    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  static String _col(int i) {
    var n = i + 1;
    var s = '';
    while (n > 0) {
      final m = (n - 1) % 26;
      s = String.fromCharCode(65 + m) + s;
      n = (n - 1) ~/ 26;
    }
    return s;
  }

  static String _esc(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');
}
