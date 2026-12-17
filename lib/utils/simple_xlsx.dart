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
    List<List<Object?>> titleRows = const [],
    List<List<Object?>> footerRows = const [],
    XlsxImage? image,
  }) {
    // صفوف العنوان (اسم المحل، التاريخ) فوق العناوين، والعناوين تُثبَّت.
    final headRow = titleRows.length + 1;
    final sheet = StringBuffer()
      ..write('<?xml version="1.0" encoding="UTF-8" standalone="yes"?>')
      ..write(
        '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
        'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">',
      )
      ..write('<sheetViews><sheetView workbookViewId="0"')
      ..write(rightToLeft ? ' rightToLeft="1"' : '')
      ..write(
        '><pane ySplit="$headRow" topLeftCell="A${headRow + 1}" activePane="bottomLeft" state="frozen"/>',
      )
      ..write('</sheetView></sheetViews>');
    if (columnWidths != null && columnWidths.isNotEmpty) {
      sheet.write('<cols>');
      for (var i = 0; i < columnWidths.length; i++) {
        sheet.write(
          '<col min="${i + 1}" max="${i + 1}" width="${columnWidths[i]}" customWidth="1"/>',
        );
      }
      sheet.write('</cols>');
    }
    sheet.write('<sheetData>');
    void writeRow(
      int r,
      List<Object?> cells, {
      bool header = false,
      bool bold = false,
      double? height,
    }) {
      sheet.write(
        height == null
            ? '<row r="$r">'
            : '<row r="$r" ht="$height" customHeight="1">',
      );
      for (var c = 0; c < cells.length; c++) {
        final ref = '${_col(c)}$r';
        final v = cells[c];
        final style = header
            ? ' s="1"'
            : bold
            ? (v is num ? ' s="4"' : ' s="3"')
            : (v is num ? ' s="2"' : '');
        if (v == null) {
          sheet.write('<c r="$ref"$style/>');
        } else if (v is num) {
          sheet.write('<c r="$ref"$style><v>$v</v></c>');
        } else {
          sheet.write(
            '<c r="$ref" t="inlineStr"$style><is><t xml:space="preserve">${_esc(v.toString())}</t></is></c>',
          );
        }
      }
      sheet.write('</row>');
    }

    for (var i = 0; i < titleRows.length; i++) {
      // الصف الأول أعلى ليتسع للشعار.
      writeRow(
        i + 1,
        titleRows[i],
        bold: true,
        height: i == 0 && image != null ? image.heightPt + 6 : null,
      );
    }
    writeRow(headRow, headers, header: true);
    for (var i = 0; i < rows.length; i++) {
      writeRow(headRow + 1 + i, rows[i]);
    }
    for (var i = 0; i < footerRows.length; i++) {
      writeRow(headRow + 1 + rows.length + i, footerRows[i], bold: true);
    }
    sheet.write('</sheetData>');
    if (image != null) sheet.write('<drawing r:id="rId1"/>');
    sheet.write('</worksheet>');

    final name = _esc(
      sheetName.length > 31 ? sheetName.substring(0, 31) : sheetName,
    );
    final files = <String, String>{
      '[Content_Types].xml':
          '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
          '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
          '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
          '<Default Extension="xml" ContentType="application/xml"/>'
          '${image == null ? '' : '<Default Extension="${image.ext}" ContentType="image/${image.ext}"/>'}'
          '${image == null ? '' : '<Override PartName="/xl/drawings/drawing1.xml" ContentType="application/vnd.openxmlformats-officedocument.drawing+xml"/>'}'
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
          '<cellXfs count="5"><xf/>'
          '<xf fontId="1" fillId="2" applyFont="1" applyFill="1"/>'
          '<xf numFmtId="164" applyNumberFormat="1"/>'
          '<xf fontId="1" applyFont="1"/>'
          '<xf numFmtId="164" fontId="1" applyNumberFormat="1" applyFont="1"/></cellXfs>'
          '</styleSheet>',
      'xl/worksheets/sheet1.xml': sheet.toString(),
      if (image != null) ..._drawingParts(image),
    };
    final archive = Archive();
    files.forEach((path, content) {
      final bytes = utf8.encode(content);
      archive.addFile(ArchiveFile(path, bytes.length, bytes));
    });
    if (image != null) {
      archive.addFile(
        ArchiveFile(
          'xl/media/image1.${image.ext}',
          image.bytes.length,
          image.bytes,
        ),
      );
    }
    return Uint8List.fromList(ZipEncoder().encode(archive));
  }

  /// صورة (الشعار) مثبتة في الخلية A1 بحجمها بالنقاط.
  static Map<String, String> _drawingParts(XlsxImage img) {
    const emuPerPt = 12700;
    final cx = (img.widthPt * emuPerPt).round();
    final cy = (img.heightPt * emuPerPt).round();
    const rel =
        'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
    return {
      'xl/worksheets/_rels/sheet1.xml.rels':
          '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
          '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
          '<Relationship Id="rId1" Type="$rel/drawing" Target="../drawings/drawing1.xml"/>'
          '</Relationships>',
      'xl/drawings/_rels/drawing1.xml.rels':
          '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
          '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
          '<Relationship Id="rId1" Type="$rel/image" Target="../media/image1.${img.ext}"/>'
          '</Relationships>',
      'xl/drawings/drawing1.xml':
          '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
          '<xdr:wsDr xmlns:xdr="http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing" '
          'xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="$rel">'
          '<xdr:oneCellAnchor><xdr:from><xdr:col>0</xdr:col><xdr:colOff>38100</xdr:colOff>'
          '<xdr:row>0</xdr:row><xdr:rowOff>38100</xdr:rowOff></xdr:from>'
          '<xdr:ext cx="$cx" cy="$cy"/>'
          '<xdr:pic><xdr:nvPicPr><xdr:cNvPr id="2" name="Logo"/>'
          '<xdr:cNvPicPr><a:picLocks noChangeAspect="1"/></xdr:cNvPicPr></xdr:nvPicPr>'
          '<xdr:blipFill><a:blip r:embed="rId1"/><a:stretch><a:fillRect/></a:stretch></xdr:blipFill>'
          '<xdr:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="$cx" cy="$cy"/></a:xfrm>'
          '<a:prstGeom prst="rect"><a:avLst/></a:prstGeom></xdr:spPr></xdr:pic>'
          '<xdr:clientData/></xdr:oneCellAnchor></xdr:wsDr>',
    };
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

/// صورة PNG أو JPEG تُضمَّن في الورقة بحجم [widthPt]×[heightPt] نقطة.
class XlsxImage {
  const XlsxImage({
    required this.bytes,
    required this.ext,
    required this.widthPt,
    required this.heightPt,
  });

  final Uint8List bytes;

  /// `png` أو `jpeg`.
  final String ext;
  final double widthPt;
  final double heightPt;
}
