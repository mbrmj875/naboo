import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:naboo/models/invoice.dart';
import 'package:naboo/models/print_settings_data.dart';
import 'package:naboo/printing/receipt_builders.dart';
import 'package:naboo/printing/receipt_model.dart';
import 'package:naboo/printing/receipt_people.dart';
import 'package:naboo/printing/receipt_renderer.dart';
import 'package:naboo/services/service_order_kinds.dart';

/// اسم الكاشير الحقيقي بدل بريد Gmail، والهاتف بصيغة 07.
///
/// لحفظ صور المراجعة: `RECEIPT_SHOTS_DIR=/path flutter test <file>`.
Future<void> _loadFonts() async {
  final loader = FontLoader('Tajawal');
  for (final f in ['Tajawal-Regular.ttf', 'Tajawal-Bold.ttf']) {
    loader.addFont(
      Future.value(
        ByteData.sublistView(File('assets/fonts/$f').readAsBytesSync()),
      ),
    );
  }
  await loader.load();
}

const _ownerEmail = 'owner.shop@gmail.com';

final _settings = PrintSettingsData.defaults().copyWith(
  storeTitleLine: 'مركز البصرة لتبديل الزيوت',
  storeAddress: 'البصرة — الجزائر',
  storePhones: ['+9647800000000'],
);

Invoice _invoice(int id, {required String customer, required int total}) =>
    Invoice(
      id: id,
      customerName: customer,
      date: DateTime(2026, 11, 30, 10, 15),
      type: InvoiceType.cash,
      items: [
        InvoiceItem(
          productName: 'زيت محرك 5W30 فل سنثتك',
          quantity: 4,
          price: total / 4,
          total: total.toDouble(),
        ),
      ],
      discount: 0,
      tax: 0,
      total: total.toDouble(),
      advancePayment: total.toDouble(),
      createdByUserName: _ownerEmail,
    );

final _docs = <String, ReceiptDocument Function()>{
  'oil': () => ReceiptBuilders.fromInvoice(
    _invoice(2048, customer: 'أحمد علي', total: 36000),
    order: {
      'orderKind': ServiceOrderKinds.oilChange,
      'deviceSerial': 'بصرة 12345',
      'carModel': 'تويوتا كامري 2018',
      'odometerCurrent': '120500',
      'odometerNext': '125500',
      'customerPhone': '+9647701234567',
    },
  ),
  'direct': () => ReceiptBuilders.fromInvoice(
    _invoice(2049, customer: 'محمد', total: 36000),
  ),
};

void main() {
  setUpAll(() async {
    await initializeDateFormatting('ar');
    await _loadFonts();
    ReceiptPeople.clearCache();
    ReceiptPeople.loadNames = () async => {_ownerEmail: 'محمد الحسيني'};
  });

  for (final e in _docs.entries) {
    test('${e.key}: real name and 07 phone, no email', () async {
      final doc = await ReceiptPeople.resolve(e.value());
      final cashier = doc.fields.where((f) => f.label == 'الكاشير');
      expect(cashier.single.value, 'محمد الحسيني');
      for (final f in doc.fields) {
        expect(f.value, isNot(contains('@')));
        expect(f.value, isNot(contains('964')));
      }
      expect(_settings.receiptStoreContactLines, contains('0780\u00A0000\u00A00000'));

      final dir = Platform.environment['RECEIPT_SHOTS_DIR'];
      if (dir == null) return;
      for (final paper in [ReceiptPaper.mm58, ReceiptPaper.mm80, ReceiptPaper.a5]) {
        final r = await ReceiptRenderer.render(
          doc,
          settings: _settings,
          template: ReceiptTemplate.defaultsFor(doc.kind),
          paper: paper,
          monochrome: paper != ReceiptPaper.a5,
        );
        File('$dir/${e.key}_${paper.name}.png')
          ..createSync(recursive: true)
          ..writeAsBytesSync(await r.pngBytes());
        r.dispose();
      }
    });
  }
}
