// خطة الاستيراد، المرحلة 1: المنظفات والقراء وربط الأعمدة (بلا قاعدة بيانات).
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/import/column_mapper.dart';
import 'package:naboo/import/entity_schema.dart';
import 'package:naboo/import/normalizers/numbers.dart';
import 'package:naboo/import/normalizers/packs.dart';
import 'package:naboo/import/raw_table.dart';
import 'package:naboo/import/sources/csv_source.dart';
import 'package:naboo/import/sources/xlsx_source.dart';

/// ملف xlsx صغير مبني في الاختبار: نصوص مشتركة ونص داخلي وأرقام وخلايا ناقصة.
Uint8List buildXlsx(List<List<Object?>> rows, {String sheet = 'المواد'}) {
  final shared = <String>[];
  String esc(String s) => s
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;');
  String col(int c) {
    var n = c + 1;
    var s = '';
    while (n > 0) {
      final m = (n - 1) % 26;
      s = String.fromCharCode(65 + m) + s;
      n = (n - 1) ~/ 26;
    }
    return s;
  }

  final sheetXml = StringBuffer(
    '<?xml version="1.0" encoding="UTF-8"?>'
    '<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>',
  );
  for (var r = 0; r < rows.length; r++) {
    sheetXml.write('<row r="${r + 1}">');
    for (var c = 0; c < rows[r].length; c++) {
      final v = rows[r][c];
      if (v == null) continue;
      final ref = '${col(c)}${r + 1}';
      if (v is num) {
        sheetXml.write('<c r="$ref"><v>$v</v></c>');
      } else if (v is String && v.startsWith('inline:')) {
        sheetXml.write(
          '<c r="$ref" t="inlineStr"><is><t>${esc(v.substring(7))}</t></is></c>',
        );
      } else {
        var i = shared.indexOf(v.toString());
        if (i < 0) {
          shared.add(v.toString());
          i = shared.length - 1;
        }
        sheetXml.write('<c r="$ref" t="s"><v>$i</v></c>');
      }
    }
    sheetXml.write('</row>');
  }
  sheetXml.write('</sheetData></worksheet>');

  final sst = StringBuffer(
    '<?xml version="1.0" encoding="UTF-8"?>'
    '<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">',
  );
  for (final s in shared) {
    sst.write('<si><t>${esc(s)}</t></si>');
  }
  sst.write('</sst>');

  const workbook =
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" '
      'xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">'
      '<sheets><sheet name="SHEET" sheetId="1" r:id="rId1"/></sheets></workbook>';
  const rels =
      '<?xml version="1.0" encoding="UTF-8"?>'
      '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
      '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" '
      'Target="worksheets/sheet1.xml"/></Relationships>';

  final a = Archive();
  void add(String name, String text) {
    final b = utf8.encode(text);
    a.add(ArchiveFile(name, b.length, b));
  }

  add('xl/workbook.xml', workbook.replaceAll('SHEET', esc(sheet)));
  add('xl/_rels/workbook.xml.rels', rels);
  add('xl/sharedStrings.xml', sst.toString());
  add('xl/worksheets/sheet1.xml', sheetXml.toString());
  return Uint8List.fromList(ZipEncoder().encode(a));
}

void main() {
  group('الأرقام', () {
    double? n(String s, {NumberKind kind = NumberKind.money}) =>
        parseImportNumber(s, kind: kind).value;

    test('أرقام عربية وفواصل وعملة', () {
      expect(n('١٥٬٠٠٠ د.ع'), 15000);
      expect(n('15,000'), 15000);
      expect(n('15،000'), 15000);
      expect(n('1,250,000 دينار'), 1250000);
      expect(n('۲۵۰۰'), 2500);
      expect(n('  750  '), 750);
      expect(n('IQD 3000'), 3000);
    });

    test('ألف ومليون', () {
      expect(n('15 الف'), 15000);
      expect(n('15 ألف'), 15000);
      expect(n('15الف'), 15000);
      expect(n('2.5 الف'), 2500);
      expect(n('1 مليون'), 1000000);
      expect(n('٢٥ ألف دينار'), 25000);
    });

    test('«1.500» في السعر ألف وخمسمئة مع تنبيه، وفي الكمية واحد ونصف', () {
      final p = parseImportNumber('1.500');
      expect(p.value, 1500);
      expect(p.ambiguous, isTrue);
      final q = parseImportNumber('1.500', kind: NumberKind.quantity);
      expect(q.value, 1.5);
      expect(n('1.000.000'), 1000000);
      expect(n('1,234.5'), 1234.5);
      expect(n('1.234,5'), 1234.5);
      expect(n('2.5', kind: NumberKind.quantity), 2.5);
    });

    test('سالب، علمي، بقايا Excel', () {
      expect(n('-5'), -5);
      expect(n('(500)'), -500);
      expect(n('5-'), -5);
      expect(n('1.5E+4'), 15000);
      expect(n('14999.999999999998'), 15000);
    });

    test('ما لا يُقرأ لا يُخمَّن', () {
      expect(parseImportNumber('').isEmpty, isTrue);
      expect(parseImportNumber(null).isEmpty, isTrue);
      expect(parseImportNumber('غالي').value, isNull);
      expect(parseImportNumber('غالي').problem, isNotNull);
      expect(parseImportNumber(r'$5').problem, contains('دولار'));
      expect(parseImportNumber('12,34,5').value, isNull);
      expect(parseImportNumber('1.2.3').value, isNull);
    });

    test('الباركود', () {
      expect(normalizeBarcode('٦٢٨١٠٠١'), '6281001');
      expect(normalizeBarcode(' 628 1001 '), '6281001');
      expect(normalizeBarcode('6.281001000012E+12'), '6281001000012');
      expect(normalizeBarcode('6281001.0'), '6281001');
      expect(normalizeBarcode(null), '');
    });
  });

  group('العبوات', () {
    test('أشكال الكتابة', () {
      expect(parsePack('كارتون 24'), const ParsedPack('كارتون', 24));
      expect(parsePack('كرتونة × 12'), const ParsedPack('كارتون', 12));
      expect(parsePack('كارتون*6'), const ParsedPack('كارتون', 6));
      expect(parsePack('٢٤ حبة'), const ParsedPack('كارتون', 24));
      expect(parsePack('صندوق 20 قطعة'), const ParsedPack('صندوق', 20));
      expect(parsePack('درزن'), const ParsedPack('درزن', 12));
      expect(parsePack('ctn 48'), const ParsedPack('كارتون', 48));
    });

    test('ما ليس عبوة لا يُخمَّن', () {
      expect(parsePack('4 لتر'), isNull);
      expect(parsePack('كارتون'), isNull);
      expect(parsePack('علبة 1'), isNull);
      expect(parsePack(''), isNull);
    });
  });

  group('CSV والنص الملصوق', () {
    test('تنصيص وسطر داخل الخلية وفاصلة داخلها', () {
      final t = CsvSource.fromText(
        'الاسم,السعر,الملاحظة\n"زيت ""موبيل""",32000,"سطر1\nسطر2"\nفلتر,"6,000",\n',
      );
      expect(t.headers, ['الاسم', 'السعر', 'الملاحظة']);
      expect(t.rows, hasLength(2));
      expect(t.rows[0].cells, ['زيت "موبيل"', '32000', 'سطر1\nسطر2']);
      expect(t.rows[1].cells[1], '6,000');
      expect(t.rows[1].cells[2], isNull);
    });

    test(
      'ملصوق من Excel بـ Tab، وأسطر فارغة تُحذف، ورقم السطر الأصلي محفوظ',
      () {
        final t = CsvSource.fromText('اسم\tسعر\r\n\r\nأ\t100\r\nب\t200');
        expect(t.rows.map((r) => r.cells.first), ['أ', 'ب']);
        expect(t.rows.map((r) => r.sourceRow), [3, 4]);
      },
    );

    test('علامة BOM تُزال، والترميز القديم يُرفض برسالة', () {
      final withBom = Uint8List.fromList([
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode('اسم,سعر\nأ,1'),
      ]);
      expect(CsvSource.fromBytes(withBom).headers.first, 'اسم');
      // «اسم» بترميز ويندوز 1256 (برامج المحلات القديمة) يُقرأ صحيحاً.
      final cp1256 = Uint8List.fromList([
        0xC7, 0xD3, 0xE3, 0x2C, 0xD3, 0xDA, 0xD1, 0x0A, //
        0xDD, 0xE1, 0xCA, 0xD1, 0x2C, 0x31,
      ]);
      final t = CsvSource.fromBytes(cp1256);
      expect(t.headers, ['اسم', 'سعر']);
      expect(t.rows.single.cells, ['فلتر', '1']);
    });
  });

  group('Excel', () {
    test('نصوص مشتركة ونص داخلي وأرقام وخلايا ناقصة', () {
      final bytes = buildXlsx([
        ['اسم المادة', 'الباركود', 'سعر البيع', 'الكمية'],
        ['زيت موبيل', 6281001, 32000, 12],
        ['inline:فلتر هواء', null, 8000, null],
        [null, null, null, null],
        ['ماء راديتر', '6281006', 3000.5, 24],
      ]);
      final tables = XlsxSource.fromBytes(bytes);
      expect(tables, hasLength(1));
      final t = tables.single;
      expect(t.name, 'المواد');
      expect(t.headers, ['اسم المادة', 'الباركود', 'سعر البيع', 'الكمية']);
      expect(t.rows, hasLength(3));
      expect(t.rows[0].cells, ['زيت موبيل', '6281001', '32000', '12']);
      expect(t.rows[1].cells, ['فلتر هواء', null, '8000', null]);
      expect(t.rows[2].sourceRow, 5);
      expect(t.rows[2].cells[2], '3000.5');
    });

    test('ملف تالف يُرفض برسالة', () {
      expect(
        () => XlsxSource.fromBytes(Uint8List.fromList([1, 2, 3])),
        throwsA(isA<ImportFileException>()),
      );
    });
  });

  group('ربط الأعمدة', () {
    RawTable table(
      List<String> headers, [
      List<List<String?>> rows = const [],
    ]) => RawTable.fromGrid('t', [headers, ...rows]);

    test('عناوين عربية شائعة', () {
      final m = ColumnMapper.suggest(
        table([
          'ت',
          'اسم المادة',
          'الباركود',
          'سعر الشراء',
          'سعر البيع',
          'الرصيد',
          'القسم',
          'سعر الكارتون',
        ]),
      );
      expect(m.columnOf(ProductField.name), 1);
      expect(m.columnOf(ProductField.barcode), 2);
      expect(m.columnOf(ProductField.buyPrice), 3);
      expect(m.columnOf(ProductField.sellPrice), 4);
      expect(m.columnOf(ProductField.qty), 5);
      expect(m.columnOf(ProductField.category), 6);
      expect(m.columnOf(ProductField.packPrice), 7);
      expect(m.missingRequired, isEmpty);
    });

    test('«السعر» وحده سعر بيع، وعناوين إنكليزية', () {
      final ar = ColumnMapper.suggest(table(['المادة', 'السعر', 'العدد']));
      expect(ar.columnOf(ProductField.sellPrice), 1);
      expect(ar.columnOf(ProductField.qty), 2);
      final en = ColumnMapper.suggest(
        table(['Item Name', 'Barcode', 'Cost', 'Price', 'Qty']),
      );
      expect(en.columnOf(ProductField.name), 0);
      expect(en.columnOf(ProductField.barcode), 1);
      expect(en.columnOf(ProductField.buyPrice), 2);
      expect(en.columnOf(ProductField.sellPrice), 3);
      expect(en.columnOf(ProductField.qty), 4);
    });

    test('بلا عناوين مفهومة: من شكل القيم بثقة منخفضة', () {
      final m = ColumnMapper.suggest(
        table(
          ['a', 'b', 'c'],
          [
            ['6281001000012', 'زيت موبيل', '32000'],
            ['6281001000013', 'زيت كاسترول', '28000'],
            ['6281001000014', 'فلتر هواء', '8000'],
          ],
        ),
      );
      expect(m.columnOf(ProductField.barcode), 0);
      expect(m.columnOf(ProductField.name), 1);
      expect(m.columnOf(ProductField.sellPrice), 2);
      expect(m.fields[ProductField.name]!.needsReview, isTrue);
    });

    test('تعديل يدوي: عمود واحد لحقل واحد', () {
      var m = ColumnMapper.suggest(table(['الاسم', 'السعر', 'سعر الجملة']));
      m = m.withField(ProductField.sellPrice, 2);
      expect(m.columnOf(ProductField.sellPrice), 2);
      m = m.withField(ProductField.buyPrice, 2);
      expect(m.columnOf(ProductField.buyPrice), 2);
      expect(m.columnOf(ProductField.sellPrice), isNull);
      expect(m.missingRequired, [ProductField.sellPrice]);
    });
  });
}
