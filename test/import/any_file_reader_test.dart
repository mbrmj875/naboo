// خطة «افتح أي ملف»: كل امتداد يصير جداول، والصيغ غير المقروءة برسالة.
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/import/raw_table.dart';
import 'package:naboo/import/sources/import_file_reader.dart';
import 'package:naboo/import/sources/text_decode.dart';

Uint8List _zip(Map<String, String> files) {
  final a = Archive();
  for (final e in files.entries) {
    final b = utf8.encode(e.value);
    a.add(ArchiveFile(e.key, b.length, b));
  }
  return Uint8List.fromList(ZipEncoder().encode(a));
}

Uint8List _zipBytes(Map<String, Uint8List> files) {
  final a = Archive();
  for (final e in files.entries) {
    a.add(ArchiveFile(e.key, e.value.length, e.value));
  }
  return Uint8List.fromList(ZipEncoder().encode(a));
}

Future<ImportFileContent> _read(List<int> bytes, String name) =>
    ImportFileReader.read(Uint8List.fromList(bytes), fileName: name);

void _expectOilTable(RawTable t) {
  expect(t.headers, ['اسم المادة', 'الباركود', 'سعر البيع']);
  expect(t.rows.map((r) => r.cells).toList(), [
    ['زيت موبيل 5W-30', '6281001', '32000'],
    ['فلتر هواء', null, '7500'],
  ]);
}

const _w =
    'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"';

String _wCell(String? v) =>
    '<w:tc><w:p>${v == null ? '' : '<w:r><w:t>$v</w:t></w:r>'}</w:p></w:tc>';

void main() {
  test('Word: الجدول داخل المستند يصير ورقة', () async {
    final rows = [
      ['اسم المادة', 'الباركود', 'سعر البيع'],
      ['زيت موبيل 5W-30', '6281001', '32000'],
      ['فلتر هواء', null, '7500'],
    ];
    final doc =
        '<?xml version="1.0" encoding="UTF-8"?><w:document $_w><w:body>'
        '<w:p><w:r><w:t>قائمة أسعار المحل</w:t></w:r></w:p><w:tbl>'
        '${rows.map((r) => '<w:tr>${r.map(_wCell).join()}</w:tr>').join()}'
        '</w:tbl></w:body></w:document>';
    final c = await _read(_zip({'word/document.xml': doc}), 'أسعار.docx');
    expect(c.kind, ImportFileKind.docx);
    _expectOilTable(c.tables.single);
  });

  test('Word بلا جدول: الأسطر المفصولة بـ Tab أعمدة', () async {
    String p(String s) =>
        '<w:p><w:r>${s.split('\t').map((x) => '<w:t>$x</w:t>').join('<w:tab/>')}</w:r></w:p>';
    final doc =
        '<w:document $_w><w:body>${p('الاسم\tالهاتف')}'
        '${p('علي حسن\t07701234567')}</w:body></w:document>';
    final c = await _read(_zip({'word/document.xml': doc}), 'زبائن.docx');
    expect(c.tables.single.headers, ['الاسم', 'الهاتف']);
    expect(c.tables.single.rows.single.cells, ['علي حسن', '07701234567']);
  });

  test('LibreOffice .ods: أرقام ونصوص وخلايا مكررة', () async {
    const content =
        '<?xml version="1.0" encoding="UTF-8"?>'
        '<office:document-content xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0" '
        'xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0" '
        'xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0">'
        '<office:body><office:spreadsheet><table:table table:name="المواد">'
        '<table:table-row><table:table-cell><text:p>اسم المادة</text:p></table:table-cell>'
        '<table:table-cell><text:p>الباركود</text:p></table:table-cell>'
        '<table:table-cell><text:p>سعر البيع</text:p></table:table-cell></table:table-row>'
        '<table:table-row><table:table-cell><text:p>زيت موبيل 5W-30</text:p></table:table-cell>'
        '<table:table-cell office:value-type="float" office:value="6281001"><text:p>6,281,001</text:p></table:table-cell>'
        '<table:table-cell office:value-type="float" office:value="32000"><text:p>32,000</text:p></table:table-cell></table:table-row>'
        '<table:table-row><table:table-cell><text:p>فلتر هواء</text:p></table:table-cell>'
        '<table:table-cell/>'
        '<table:table-cell office:value-type="float" office:value="7500"><text:p>7,500</text:p></table:table-cell>'
        '<table:table-cell table:number-columns-repeated="16380"/></table:table-row>'
        '<table:table-row table:number-rows-repeated="1048570"><table:table-cell table:number-columns-repeated="16384"/></table:table-row>'
        '</table:table></office:spreadsheet></office:body></office:document-content>';
    final c = await _read(
      _zip({
        'mimetype': 'application/vnd.oasis.opendocument.spreadsheet',
        'content.xml': content,
      }),
      'مواد.ods',
    );
    expect(c.kind, ImportFileKind.ods);
    expect(c.tables.single.name, 'المواد');
    _expectOilTable(c.tables.single);
  });

  test('ملف «xls» هو صفحة HTML (تصدير برامج كثيرة)', () async {
    const html =
        '<html><head><meta charset="utf-8"><style>td{}</style></head><body>'
        '<table border=1><tr><th>اسم المادة</th><th>الباركود</th><th>سعر البيع</th></tr>'
        '<tr><td>زيت موبيل 5W-30</td><td>6281001</td><td>32000</td></tr>'
        '<tr><td>فلتر&nbsp;هواء</td><td></td><td><b>7500</b></td></tr>'
        '</table></body></html>';
    final c = await _read(utf8.encode(html), 'تصدير.xls');
    expect(c.kind, ImportFileKind.html);
    _expectOilTable(c.tables.single);
  });

  test('صفحة HTML بترميز ويندوز 1256', () async {
    // «اسم» و«سعر» و«فلتر» بالترميز القديم.
    final bytes = [
      ...ascii.encode('<table><tr><td>'),
      0xC7, 0xD3, 0xE3, //
      ...ascii.encode('</td><td>'),
      0xD3, 0xDA, 0xD1,
      ...ascii.encode('</td></tr><tr><td>'),
      0xDD, 0xE1, 0xCA, 0xD1,
      ...ascii.encode('</td><td>1</td></tr></table>'),
    ];
    final t = (await _read(bytes, 'قديم.htm')).tables.single;
    expect(t.headers, ['اسم', 'سعر']);
    expect(t.rows.single.cells, ['فلتر', '1']);
  });

  test('جدول بيانات XML 2003 من Excel', () async {
    const xml =
        '<?xml version="1.0"?><Workbook xmlns="urn:schemas-microsoft-com:office:spreadsheet" '
        'xmlns:ss="urn:schemas-microsoft-com:office:spreadsheet">'
        '<Worksheet ss:Name="المواد"><Table>'
        '<Row><Cell><Data ss:Type="String">اسم المادة</Data></Cell><Cell><Data ss:Type="String">الباركود</Data></Cell><Cell><Data ss:Type="String">سعر البيع</Data></Cell></Row>'
        '<Row><Cell><Data ss:Type="String">زيت موبيل 5W-30</Data></Cell><Cell><Data ss:Type="Number">6281001</Data></Cell><Cell><Data ss:Type="Number">32000</Data></Cell></Row>'
        '<Row><Cell><Data ss:Type="String">فلتر هواء</Data></Cell><Cell ss:Index="3"><Data ss:Type="Number">7500</Data></Cell></Row>'
        '</Table></Worksheet></Workbook>';
    final c = await _read(utf8.encode(xml), 'مواد.xml');
    expect(c.kind, ImportFileKind.xml);
    expect(c.tables.single.name, 'المواد');
    _expectOilTable(c.tables.single);
  });

  test('XML عادي: العنصر المتكرر سطر وأبناؤه أعمدة', () async {
    const xml =
        '<?xml version="1.0"?><shop><items>'
        '<item code="6281001"><name>زيت موبيل</name><price>32000</price></item>'
        '<item code="6281002"><name>فلتر</name><price>7500</price></item>'
        '</items></shop>';
    final t = (await _read(utf8.encode(xml), 'x.xml')).tables.single;
    expect(t.headers, ['code', 'name', 'price']);
    expect(t.rows.length, 2);
    expect(t.rows.last.cells, ['6281002', 'فلتر', '7500']);
  });

  test('JSON: قائمة كائنات داخل مفتاح، والحقول المتداخلة بنقطة', () async {
    final json = jsonEncode({
      'shop': 'محل',
      'items': [
        {
          'name': 'زيت موبيل',
          'price': {'sell': 32000.0, 'buy': 25000},
        },
        {
          'name': 'فلتر',
          'price': {'sell': 7500},
          'barcode': '6281002',
        },
      ],
    });
    final c = await _read(utf8.encode(json), 'export.json');
    expect(c.kind, ImportFileKind.json);
    final t = c.tables.single;
    expect(t.name, 'items');
    expect(t.headers, ['name', 'price.sell', 'price.buy', 'barcode']);
    expect(t.rows.first.cells, ['زيت موبيل', '32000', '25000', null]);
  });

  test('جهات اتصال الهاتف (.vcf) مع ترميز QUOTED-PRINTABLE', () async {
    // «علي» بـ QUOTED-PRINTABLE كما يصدّرها أندرويد.
    const vcf =
        'BEGIN:VCARD\r\nVERSION:2.1\r\n'
        'FN;CHARSET=UTF-8;ENCODING=QUOTED-PRINTABLE:=D8=B9=D9=84=D9=8A\r\n'
        'TEL;CELL:07701234567\r\nTEL;HOME:07801234567\r\nEND:VCARD\r\n'
        'BEGIN:VCARD\r\nVERSION:3.0\r\nN:حسن;محمد;;;\r\nFN:محمد حسن\r\n'
        'TEL;TYPE=CELL:+9647712345678\r\nNOTE:يأخذ زيت كاسترول\r\nEND:VCARD\r\n';
    final c = await _read(utf8.encode(vcf), 'contacts.vcf');
    expect(c.kind, ImportFileKind.vcard);
    final t = c.tables.single;
    expect(t.headers, ['الاسم', 'الهاتف', 'الهاتف 2', 'العنوان', 'ملاحظات']);
    expect(t.rows[0].cells, ['علي', '07701234567', '07801234567', null, null]);
    expect(t.rows[1].cells, [
      'محمد حسن',
      '+9647712345678',
      null,
      null,
      'يأخذ زيت كاسترول',
    ]);
  });

  test('ملف مضغوط فيه عدة ملفات: كل جدول باسم ملفه، والتالف يُتجاوز', () async {
    final zip = _zipBytes({
      'مواد.csv': Uint8List.fromList(
        utf8.encode('اسم المادة,سعر البيع\nزيت,1'),
      ),
      'زبائن.csv': Uint8List.fromList(utf8.encode('الاسم,الهاتف\nعلي,0770')),
      'صورة.png': Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 0, 0, 0, 0]),
    });
    final c = await _read(zip, 'نسخة.zip');
    expect(c.kind, ImportFileKind.archive);
    expect(c.tables.map((t) => t.name).toSet(), {'مواد', 'زبائن'});
  });

  test('نص حر بلا أعمدة: عمود واحد «النص»', () async {
    final c = await _read(
      utf8.encode('علي عليه 50 ألف\nحسن دفع 20 ألف'),
      'دفتر.txt',
    );
    expect(c.kind, ImportFileKind.text);
    expect(c.tables.single.headers, ['النص']);
    expect(c.tables.single.rows.length, 2);
  });

  test('الصور و PDF وAccess وRAR برسالة تقول ماذا يفعل', () async {
    Future<String> code(List<int> b, String n) async {
      try {
        await _read(b, n);
        return 'read';
      } on ImportFileException catch (e) {
        return e.code;
      }
    }

    expect(
      await code([0x25, 0x50, 0x44, 0x46, 0x2D, 0x31], 'a.pdf'),
      'needs_page_read',
    );
    expect(
      await code([0xFF, 0xD8, 0xFF, 0xE0, 0, 0], 'a.jpg'),
      'needs_page_read',
    );
    expect(
      await code([0, 1, 0, 0, ...ascii.encode('Standard Jet DB'), 0], 'a.mdb'),
      'access',
    );
    expect(await code([0x52, 0x61, 0x72, 0x21, 0x1A, 7, 0], 'a.rar'), 'rar');
    expect(
      await code([0x4D, 0x5A, 0x90, 0, 3, 0, 0, 0], 'a.dll'),
      'unsupported',
    );
  });

  test('ترميز 1256: جدول الحروف العربية', () {
    expect(
      ImportTextDecode.cp1256([0xC2, 0xE1, 0xC9, 0x20, 0xC8, 0xED, 0xDA]),
      'آلة بيع',
    );
  });
}
