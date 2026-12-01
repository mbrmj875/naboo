// خطة الاستيراد، المرحلة م: نتيجة ناقل المربع، وربط أعمدة ملفاته تلقائياً.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/import/column_mapper.dart';
import 'package:naboo/import/entity_schema.dart';
import 'package:naboo/import/morabaa/morabaa_export.dart';
import 'package:naboo/import/parties/party_mapper.dart';
import 'package:naboo/import/parties/party_schema.dart';
import 'package:naboo/import/raw_table.dart';
import 'package:naboo/import/sources/import_file_reader.dart';

void main() {
  test('النتيجة الناجحة: مسارات داخل المجلد فقط ومجاميع', () {
    final r = MorabaaExport.parse(
      jsonEncode({
        'ok': true,
        'database': 'MorabaaDB',
        'version': '20200501_Init',
        'files': {
          'products': 'products.csv',
          'customers': 'customers.csv',
          'suppliers': null,
          'other': r'..\..\evil.csv',
        },
        'totals': {
          'products': 1520,
          'stock_qty': 8430.5,
          'customers': 212,
          'customers_balance': 15250000,
          'suppliers': 0,
          'suppliers_balance': 0,
          'other': 3,
        },
        'other_types': 'صندوق',
        'warnings': [],
      }),
      r'C:\Temp\naboo_morabaa_1\out',
    );
    expect(r.ok, isTrue);
    expect(r.files, {
      'products': r'C:\Temp\naboo_morabaa_1\out\products.csv',
      'customers': r'C:\Temp\naboo_morabaa_1\out\customers.csv',
    });
    expect(r.totals.products, 1520);
    expect(r.totals.stockQty, 8430.5);
    expect(r.totals.customersBalance, 15250000);
    expect(r.otherTypes, ['صندوق'], reason: 'عنصر مفرد من ConvertTo-Json');
  });

  test('الفشل برسالة السكربت، والنتيجة التالفة برسالة عامة', () {
    final denied = MorabaaExport.parse(
      jsonEncode({
        'ok': false,
        'error': 'denied',
        'message': 'شغّل نابو كمسؤول',
      }),
      '/x',
    );
    expect(denied.ok, isFalse);
    expect(denied.error, 'denied');
    expect(denied.messageAr, 'شغّل نابو كمسؤول');
    expect(denied.details, isEmpty);
    final elsewhere = MorabaaExport.parse(
      jsonEncode({
        'ok': false,
        'error': 'server_elsewhere',
        'message': 'القاعدة على حاسبة الخادم',
        'details': r'app_dir=C:\Morabaa 7',
      }),
      '/x',
    );
    expect(elsewhere.error, 'server_elsewhere');
    expect(elsewhere.details, [
      r'app_dir=C:\Morabaa 7',
    ], reason: 'عنصر مفرد من ConvertTo-Json');
    final bad = MorabaaExport.parse('{not json', '/x');
    expect(bad.ok, isFalse);
    expect(bad.messageAr, contains('Excel'));
  });

  test('عناوين ملف المواد من الناقل تُربط كلها بثقة', () async {
    final csv =
        '\uFEFF"اسم المادة","الباركود","التصنيف","الماركة","سعر الشراء","سعر البيع","سعر الجملة","الكمية","حد النقص","تاريخ الانتهاء"\r\n'
        '"زيت توتال 5W-30 4 لتر","3425901027","زيوت","توتال","25000","32000","30000","12.5","2",""\r\n';
    final t = (await ImportFileReader.read(
      Uint8List.fromList(utf8.encode(csv)),
      fileName: 'products.csv',
    )).tables.single;
    final m = ColumnMapper.suggest(t);
    expect(m.columnOf(ProductField.name), 0);
    expect(m.columnOf(ProductField.barcode), 1);
    expect(m.columnOf(ProductField.category), 2);
    expect(m.columnOf(ProductField.buyPrice), 4);
    expect(m.columnOf(ProductField.sellPrice), 5);
    expect(m.columnOf(ProductField.qty), 7);
    expect(m.columnOf(ProductField.minQty), 8);
    expect(
      m.columnOf(ProductField.supplier),
      isNull,
      reason: 'الماركة ليست المورد',
    );
    for (final f in [
      ProductField.name,
      ProductField.sellPrice,
      ProductField.qty,
    ]) {
      expect(m.fields[f]!.needsReview, isFalse, reason: f.name);
    }
  });

  test('قالب المربع: أسماء أعمدة جداوله الإنكليزية', () {
    final t = RawTable.fromGrid('Items', [
      ['Name', 'ItemCode', 'BuyPrice', 'SalePrice1', 'Minimum', 'GroupName'],
      ['Filter', '123456', '1000', '1500', '3', 'فلاتر'],
    ]);
    final m = ColumnMapper.suggest(t);
    expect(m.columnOf(ProductField.name), 0);
    expect(m.columnOf(ProductField.barcode), 1);
    expect(m.columnOf(ProductField.buyPrice), 2);
    expect(m.columnOf(ProductField.sellPrice), 3);
    expect(m.columnOf(ProductField.minQty), 4);
    expect(m.columnOf(ProductField.category), 5);
  });

  test('عناوين ملف الزبائن من الناقل', () {
    final t = RawTable.fromGrid('customers', [
      ['الاسم', 'الهاتف', 'العنوان', 'ملاحظات', 'الرصيد', 'نوع الحساب'],
      ['علي', '07701234567', 'البصرة', '', '25000', 'زبائن'],
    ]);
    final m = PartyMapper.suggest(PartyKind.customer, t);
    expect(m.columnOf(PartyField.name), 0);
    expect(m.columnOf(PartyField.phone), 1);
    expect(m.columnOf(PartyField.address), 2);
    expect(m.columnOf(PartyField.notes), 3);
    expect(m.columnOf(PartyField.balance), 4);
  });

  test('السكربت للقراءة فقط: لا أوامر كتابة في SQL', () {
    final f = File('assets/migration/naboo_morabaa_export.ps1');
    expect(
      f.readAsBytesSync().take(3).toList(),
      [0xEF, 0xBB, 0xBF],
      reason: 'ويندوز PowerShell 5 يحتاج BOM للعربي',
    );
    final s = f.readAsStringSync();
    final upper = s.toUpperCase();
    for (final w in [
      'INSERT ',
      'UPDATE ',
      'DELETE ',
      'DROP ',
      'ALTER ',
      'TRUNCATE ',
      'EXEC ',
      'MERGE ',
    ]) {
      expect(upper.contains(w), isFalse, reason: w);
    }
    // التفاصيل تُكتب للدعم، فلا تحمل نص الاتصال الكامل (فيه كلمة السر).
    expect(s.contains(r"Note ($c.base"), isFalse);
    expect(s, contains(r"details = @($details)"));
  });
}
