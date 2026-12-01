// خطة «افتح أي ملف»، المرحلة ب: كل ملف وهمي يُفهم إلى وجهته الصحيحة.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/import/file_understanding.dart';
import 'package:naboo/import/raw_table.dart';
import 'package:naboo/import/sources/import_file_reader.dart';

Future<List<SheetPlan>> _plans(String file) async {
  final c = await ImportFileReader.read(
    File('test/fixtures/import/$file').readAsBytesSync(),
    fileName: file,
  );
  return FileUnderstanding.of(c);
}

SheetPlan _grid(List<List<String?>> g, {String name = 'ورقة'}) =>
    FileUnderstanding.sheet(RawTable.fromGrid(name, g));

void main() {
  test('ملفات المجموعة الوهمية تذهب كلها لوجهتها', () async {
    final files =
        Directory('test/fixtures/import')
            .listSync()
            .whereType<File>()
            .map((f) => f.uri.pathSegments.last)
            .where((n) => RegExp(r'^[pcsv]\d\d_|^oil_shop').hasMatch(n))
            .toList()
          ..sort();
    expect(files.length, greaterThanOrEqualTo(15));
    for (final f in files) {
      final want = switch (f[0]) {
        'p' || 'o' => SheetDestination.products,
        'c' => SheetDestination.customers,
        's' => SheetDestination.suppliers,
        _ => SheetDestination.vehicles,
      };
      final plans = await _plans(f);
      final main = plans.reduce((a, b) => a.rowCount >= b.rowCount ? a : b);
      expect(main.destination, want, reason: '$f: ${main.reasonAr}');
      expect(main.fieldsAr, isNotEmpty, reason: f);
    }
  });

  test('الملاحظات والتقارير والنص الحر لا تفيد نابو، والسبب مذكور', () {
    final notes = _grid([
      ['التاريخ', 'الملاحظة'],
      ['2026-11-01', 'تم تنظيف المحل'],
    ]);
    expect(notes.destination, SheetDestination.none);
    expect(notes.reasonAr, isNotEmpty);
    final free = FileUnderstanding.sheet(
      RawTable(
        name: 'دفتر',
        headers: const ['النص'],
        rows: const [
          RawRow(1, ['علي عليه 50 ألف']),
        ],
      ),
    );
    expect(free.destination, SheetDestination.none);
    expect(free.reasonAr, contains('صفحات الدفتر'));
    expect(
      _grid([
        ['اسم المادة'],
      ]).destination,
      SheetDestination.none,
      reason: 'فارغة',
    );
  });

  test('الرصيد: مع اسم زبون وهاتف دين، ومع اسم مادة وسعر مخزون', () {
    final debts = _grid([
      ['الاسم', 'الهاتف', 'الرصيد'],
      ['علي حسن', '07701234567', '50000'],
    ]);
    expect(debts.destination, SheetDestination.customers);
    expect(debts.reasonAr, contains('ديون'));
    final stock = _grid([
      ['اسم المادة', 'سعر البيع', 'الرصيد'],
      ['زيت', '32000', '12'],
    ]);
    expect(stock.destination, SheetDestination.products);
  });

  test('الموردون من اسم الورقة، وجهات الاتصال زبائن', () async {
    final s = _grid([
      ['الاسم', 'الهاتف'],
      ['شركة النور', '07701234567'],
    ], name: 'الموردين');
    expect(s.destination, SheetDestination.suppliers);
    final c = await ImportFileReader.read(
      Uint8List.fromList(
        utf8.encode('BEGIN:VCARD\nFN:علي\nTEL:0770\nEND:VCARD\n'),
      ),
      fileName: 'c.vcf',
    );
    expect(
      FileUnderstanding.of(c).single.destination,
      SheetDestination.customers,
    );
  });

  test('عدد الأسطر بقواعد العدد', () {
    expect(rowsAr(1), 'سطر واحد');
    expect(rowsAr(2), 'سطران');
    expect(rowsAr(5), '5 أسطر');
    expect(rowsAr(11), '11 سطراً');
    expect(rowsAr(100), '100 سطر');
    expect(rowsAr(1205), '1,205 أسطر');
    expect(rowsAr(1520), '1,520 سطراً');
  });
}
