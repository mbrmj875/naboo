import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:naboo/models/print_settings_data.dart';
import 'package:naboo/printing/car_sticker.dart';
import 'package:naboo/printing/car_sticker_printer.dart';
import 'package:naboo/printing/printer_connection.dart';
import 'package:naboo/printing/receipt_builders.dart';
import 'package:naboo/printing/receipt_model.dart';
import 'package:naboo/printing/receipt_printer.dart';
import 'package:naboo/printing/receipt_renderer.dart';

/// طابعتان حقيقيتان على الشبكة (وصل وملصقات) بأمر واحد، عبر كود الإرسال نفسه.
///
/// يحتاج طابعتين وهميتين تعملان (لا يعمل بدونهما):
///   dart run tool/virtual_printer.dart 9100 build/vp_receipt
///   dart run tool/virtual_printer.dart 9101 build/vp_sticker
///   VP_RECEIPT_PORT=9100 VP_STICKER_PORT=9101 flutter test test/printing/two_printers_tcp_test.dart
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

void main() {
  final receiptPort = int.tryParse(
    Platform.environment['VP_RECEIPT_PORT'] ?? '',
  );
  final stickerPort = int.tryParse(
    Platform.environment['VP_STICKER_PORT'] ?? '',
  );
  final skip = receiptPort == null || stickerPort == null
      ? 'يحتاج طابعتين وهميتين (VP_RECEIPT_PORT وVP_STICKER_PORT)'
      : null;

  setUpAll(() async {
    await initializeDateFormatting('en');
    await _loadFonts();
  });

  testWidgets('حفظ واحد: الوصل لطابعة الوصل والملصق لطابعة الملصقات', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final settings = PrintSettingsData.defaults().copyWith(
        storeTitleLine: 'مركز البصرة لتبديل الزيوت',
      );
      // لا رفع لصفحة الفاتورة في هذا الاختبار.
      ReceiptPrinter.publicLink =
          (doc, {required settings, required template, design}) async => doc;
      final receipt = ReceiptPrinter.printDocument(
        ReceiptBuilders.sample(ReceiptKind.oilChange),
        connection: PrinterConnection(
          type: PrinterType.lan,
          paper: ReceiptPaper.mm80,
          lanHost: '127.0.0.1',
          lanPort: receiptPort!,
        ),
        settings: settings,
      );
      const data = CarStickerData(
        url: CarStickerData.sampleUrl,
        storeName: 'مركز البصرة لتبديل الزيوت',
        plate: CarStickerData.samplePlate,
      );
      final stickers = [
        for (final lang in PrinterLanguage.values)
          CarStickerPrinter.print(
            data,
            const CarStickerDesign(),
            LabelPrinterConnection(
              type: PrinterType.lan,
              language: lang,
              lanHost: '127.0.0.1',
              lanPort: stickerPort!,
            ),
          ),
      ];
      final results = await Future.wait([receipt, ...stickers]);
      for (final r in results) {
        expect(r.ok, isTrue, reason: r.message);
      }
    });
  }, skip: skip != null);
}
