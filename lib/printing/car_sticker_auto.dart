import 'package:flutter/foundation.dart';

import '../models/print_settings_data.dart';
import '../utils/app_logger.dart';
import 'car_sticker.dart';
import 'car_sticker_printer.dart';
import 'public_car.dart';
import 'receipt_model.dart';
import 'receipt_printer.dart' show PrintOutcome, PrintResult;

/// ما يطبعه المحل على ملصق سيارة بعينها.
abstract final class CarStickerJob {
  /// للاختبارات.
  @visibleForTesting
  static Future<PrintResult> Function(
    CarStickerData data,
    CarStickerDesign design,
    LabelPrinterConnection conn,
  )
  printer = CarStickerPrinter.print;

  @visibleForTesting
  static Future<LabelPrinterConnection> Function() connection =
      LabelPrinterConnection.load;

  /// يجهّز الرمز ويرفع السجل ويطبع على طابعة الملصقات. لا يرمي أبداً.
  static Future<PrintResult> print({
    required String vehicleGid,
    required String plate,
    required PrintSettingsData settings,
    LabelPrinterConnection? conn,
  }) async {
    try {
      final c = conn ?? await connection();
      if (!c.isConfigured) {
        return const PrintResult(
          PrintOutcome.notConfigured,
          'لم تُربط طابعة ملصقات بهذا الجهاز.',
        );
      }
      await CarPublicLinks.ensureToken(vehicleGid);
      await CarPublicLinks.publishNow(vehicleGid);
      final token =
          await CarPublicLinks.tokenFor(vehicleGid) ??
          await CarPublicLinks.ensureToken(vehicleGid);
      final design = ReceiptTemplates(settings.receiptTemplates).stickerDesign;
      final r = await printer(
        CarStickerData(
          url: PublicCarLink.url(token),
          storeName: settings.storeTitleLine.trim(),
          plate: plate,
          logoBytes: settings.storeLogoBytes,
        ),
        design,
        c,
      );
      if (r.ok) await CarPublicLinks.markPrinted(token);
      return r;
    } catch (e, st) {
      AppLogger.error('CarStickerJob', 'print', e, st);
      return PrintResult(PrintOutcome.failed, 'تعذّرت طباعة الملصق: $e');
    }
  }
}

/// بعد حفظ بطاقة غيار: طباعة الملصق تلقائياً، أو السؤال، أو لا شيء
/// ([CarStickerRule]). لا يؤخر الحفظ ولا الوصل ولا الواتساب.
abstract final class CarStickerAfterSave {
  static Future<void> run({
    required int orderId,
    required bool newSale,
    required bool openedFromSticker,
    required String plate,
    required PrintSettingsData settings,
    required Future<bool> Function() ask,
    required void Function(String message) notify,
  }) async {
    try {
      final record = ReceiptTemplates(settings.receiptTemplates).carRecord;
      if (!record.enabled || !newSale || orderId <= 0) return;
      final conn = await CarStickerJob.connection();
      if (!conn.isConfigured) return;
      final gid = await CarPublicLinks.vehicleOfOrder(orderId);
      if (gid == null) return;
      final action = CarStickerRule.decide(
        settings: (
          enabled: record.enabled,
          autoFirstVisit: record.autoFirstVisit,
        ),
        printerReady: true,
        newSale: newSale,
        openedFromSticker: openedFromSticker,
        state: await CarPublicLinks.stickerState(gid),
        earlierVisits: await CarPublicLinks.earlierVisits(gid, orderId),
      );
      if (action == CarStickerAction.none) return;
      if (action == CarStickerAction.ask && !await ask()) return;
      final r = await CarStickerJob.print(
        vehicleGid: gid,
        plate: plate,
        settings: settings,
        conn: conn,
      );
      if (r.outcome == PrintOutcome.failed) {
        notify('حُفظت البطاقة، لكن طباعة ملصق السيارة فشلت: ${r.message}');
      }
    } catch (e, st) {
      AppLogger.error('CarStickerAfterSave', 'run', e, st);
    }
  }
}
