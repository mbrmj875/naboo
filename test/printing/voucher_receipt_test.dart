import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:naboo/models/invoice.dart';
import 'package:naboo/models/print_settings_data.dart';
import 'package:naboo/printing/invoice_receipt_screen.dart';
import 'package:naboo/printing/printer_connection.dart';
import 'package:naboo/printing/receipt_builders.dart';
import 'package:naboo/printing/receipt_model.dart';
import 'package:naboo/printing/receipt_renderer.dart';

/// السندات المحفوظة كفواتير (دفع مورد، تحصيل دين، تسديد قسط) تُفتح بنظام
/// القوالب بعنوانها الصحيح، لا بـ«إيصال بيع» القديم بجدوله المقطوع.
///
/// لحفظ الصور: `RECEIPT_SHOTS_DIR=/path flutter test <file>`.
Invoice _voucher(
  InvoiceType type, {
  required String name,
  required double amount,
  required String meta,
  String? by,
}) => Invoice(
  id: 580,
  customerName: name,
  date: DateTime(2026, 12, 1, 14, 20),
  type: type,
  items: [
    InvoiceItem(
      productName: switch (type) {
        InvoiceType.supplierPayment => 'دفع ذمة مورد',
        InvoiceType.debtCollection => 'تحصيل دين آجل',
        _ => 'تسديد قسط — خطة #4',
      },
      quantity: 1,
      price: amount,
      total: amount,
    ),
  ],
  discount: 0,
  tax: 0,
  advancePayment: 0,
  total: amount,
  createdByUserName: by,
  deliveryAddress: meta,
);

final _supplier = _voucher(
  InvoiceType.supplierPayment,
  name: 'شركة الرافدين للزيوت',
  amount: 201000,
  meta: 'مورد #3 — ملاحظة: دفعة وصل 88',
  by: 'المالك',
);
final _debt = _voucher(
  InvoiceType.debtCollection,
  name: 'محمد علي',
  amount: 20000,
  meta: 'دين قبل التسديد: 23000 د.ع — متبقي بعد: 3000 د.ع',
  by: 'الكاشير',
);
final _installment = _voucher(
  InvoiceType.installmentCollection,
  name: 'حسين كاظم',
  amount: 50000,
  meta: 'خطة تقسيط #4 — فاتورة أصلية #312',
);

Future<void> _loadFonts() async {
  for (final (family, files) in [
    (
      'Tajawal',
      ['assets/fonts/Tajawal-Regular.ttf', 'assets/fonts/Tajawal-Bold.ttf'],
    ),
    (
      'Cairo',
      [
        'assets/fonts/restaurant/Cairo-Regular.ttf',
        'assets/fonts/restaurant/Cairo-Bold.ttf',
      ],
    ),
    (
      'NotoNaskhArabic',
      [
        'assets/fonts/NotoNaskhArabic-Regular.ttf',
        'assets/fonts/NotoNaskhArabic-Bold.ttf',
      ],
    ),
  ]) {
    final loader = FontLoader(family);
    for (final f in files) {
      loader.addFont(
        Future.value(ByteData.sublistView(File(f).readAsBytesSync())),
      );
    }
    await loader.load();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await initializeDateFormatting('en');
    await _loadFonts();
  });

  group('بناء السند من الفاتورة', () {
    test('البيع العادي ليس سنداً', () {
      final sale = _voucher(
        InvoiceType.cash,
        name: 'زبون',
        amount: 1000,
        meta: '',
      );
      expect(ReceiptBuilders.isVoucher(sale), isFalse);
      expect(ReceiptBuilders.voucher(sale), isNull);
      expect(ReceiptBuilders.fromInvoice(sale).title, 'إيصال بيع');
    });

    test('دفع مورد ← «سند دفع مورد» بلا جدول مواد', () {
      expect(ReceiptBuilders.isVoucher(_supplier), isTrue);
      final doc = ReceiptBuilders.fromInvoice(_supplier);
      expect(doc.title, 'سند دفع مورد');
      expect(doc.kind, ReceiptKind.expense);
      expect(doc.number, '580');
      expect(doc.lines, isEmpty);
      final fields = {for (final f in doc.fields) f.label: f.value};
      expect(fields['المورد'], 'شركة الرافدين للزيوت');
      expect(fields['البيان'], 'دفعة وصل 88');
      expect(fields['المنفّذ'], 'المالك');
      final total = doc.totals.single;
      expect(total.label, 'المبلغ المدفوع');
      expect(total.fils, 201000 * 1000);
      expect(doc.qrData, isNotNull);
    });

    test('تحصيل دين ← «سند تحصيل دين» بالدين قبل وبعد', () {
      final doc = ReceiptBuilders.fromInvoice(_debt);
      expect(doc.title, 'سند تحصيل دين');
      expect(doc.kind, ReceiptKind.debtPayment);
      expect(doc.lines, isEmpty);
      expect(
        {for (final t in doc.totals) t.label: t.fils},
        {
          'الدين قبل التسديد': 23000 * 1000,
          'المبلغ المسدَّد': 20000 * 1000,
          'الدين المتبقي': 3000 * 1000,
        },
      );
      expect(doc.highlights, isEmpty);
    });

    test('تحصيل الدين كله يُظهر «تم تسديد الدين بالكامل»', () {
      final doc = ReceiptBuilders.fromInvoice(
        _voucher(
          InvoiceType.debtCollection,
          name: 'محمد',
          amount: 5000,
          meta: 'دين قبل التسديد: 5000 د.ع — متبقي بعد: 0 د.ع — ملاحظة: نقداً',
        ),
      );
      expect(doc.highlights.single.value, 'تم تسديد الدين بالكامل');
      expect(doc.fields.map((f) => f.value), contains('نقداً'));
    });

    test('تسديد قسط ← «سند تسديد قسط» بالخطة والفاتورة الأصلية', () {
      final doc = ReceiptBuilders.fromInvoice(_installment);
      expect(doc.title, 'سند تسديد قسط');
      expect(doc.kind, ReceiptKind.debtPayment);
      expect(doc.lines, isEmpty);
      final fields = {for (final f in doc.fields) f.label: f.value};
      expect(fields['خطة التقسيط'], '#4');
      expect(fields['الفاتورة الأصلية'], '#312');
      expect(doc.totals.single.fils, 50000 * 1000);
    });
  });

  group('شاشة إيصال السند', () {
    for (final (name, inv, title) in [
      ('دفع مورد', _supplier, 'سند دفع مورد'),
      ('تحصيل دين', _debt, 'سند تحصيل دين'),
      ('تسديد قسط', _installment, 'سند تسديد قسط'),
    ]) {
      testWidgets('$name: العنوان «$title» لا «إيصال بيع»', (tester) async {
        await tester.pumpWidget(
          MaterialApp(
            home: InvoiceReceiptScreen(
              document: ReceiptBuilders.fromInvoice(inv),
              onOpenDetails: (_) {},
              loadSetup: () async => (
                PrintSettingsData.defaults(),
                const PrinterConnection(paper: ReceiptPaper.mm80),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.text(title), findsOneWidget);
        expect(find.text('إيصال بيع'), findsNothing);
        expect(
          find.byKey(const ValueKey('invoice-receipt-print')),
          findsOneWidget,
        );
      });
    }
  });

  test('السندات الثلاثة تُرسم على 58 و80 مم والورق الكبير', () async {
    for (final (name, inv) in [
      ('supplier', _supplier),
      ('debt', _debt),
      ('installment', _installment),
    ]) {
      final doc = ReceiptBuilders.fromInvoice(inv);
      for (final paper in ReceiptPaper.values) {
        final r = await ReceiptRenderer.render(
          doc,
          settings: PrintSettingsData.defaults(),
          template: ReceiptTemplate.defaultsFor(doc.kind),
          paper: paper,
          monochrome: paper.isRoll,
        );
        expect(r.width, paper.dots, reason: '$name ${paper.name}');
        expect(r.height, greaterThan(200), reason: '$name ${paper.name}');
        final dir = Platform.environment['RECEIPT_SHOTS_DIR'];
        if (dir != null) {
          File('$dir/voucher_${name}_${paper.name}.png')
            ..createSync(recursive: true)
            ..writeAsBytesSync(await r.pngBytes());
        }
        r.dispose();
      }
    }
  });
}
