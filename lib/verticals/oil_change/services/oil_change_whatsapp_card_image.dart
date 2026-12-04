import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../models/print_settings_data.dart';
import '../../../printing/printer_connection.dart';
import '../../../services/print_settings_repository.dart';
import '../../../printing/receipt_builders.dart';
import '../../../printing/receipt_printer.dart';
import '../../../utils/app_logger.dart';
import 'oil_card_whatsapp_settings.dart';

/// وضع الصورة لبطاقة الغيار على واتساب الرسمي — المرحلة 3 من
/// docs/specs/oil_card_whatsapp_shape_plan_ar.md.
///
/// يرسم إيصال الفاتورة بتصميم المحل (نفس صورة «مشاركة الإيصال»)، ويرفعه إلى
/// مخزن خاص، ويعيد مساره ليُرسل مع البطاقة في `image_path`. البوابة تختار
/// قالب الصورة إن كان معتمداً، وإلا ترسل الأسطر. أي فشل أو بطء هنا يعيد
/// `null` فتُرسل البطاقة نصاً فوراً: الصورة لا تؤخر البطاقة ولا تُسقطها.
class OilChangeWhatsappCardImageService {
  OilChangeWhatsappCardImageService._();

  static final OilChangeWhatsappCardImageService instance =
      OilChangeWhatsappCardImageService._();

  static const bucket = 'whatsapp-oil-card-images';
  static const templateParamKey = 'image_path';

  static const defaultTimeout = Duration(seconds: 10);

  /// أقصى انتظار للرسم والرفع قبل الإرسال نصاً.
  @visibleForTesting
  Duration timeout = defaultTimeout;

  /// البوابة ترفض أكبر من 4 ميغابايت؛ نترك هامشاً.
  static const maxBytes = 3500 * 1024;

  static const _modeTtl = Duration(minutes: 10);
  String? _cachedMode;
  DateTime? _cachedAt;
  String? _cachedFor;

  @visibleForTesting
  Future<String> Function(String userId) loadMode = _loadModeFromServer;

  @visibleForTesting
  Future<Uint8List?> Function(int invoiceId, PrintSettingsData? settings)
  renderPng = _renderReceiptPng;

  @visibleForTesting
  Future<void> Function(String path, Uint8List bytes) upload = _uploadToBucket;

  @visibleForTesting
  void resetForTest() {
    _cachedMode = null;
    _cachedAt = null;
    _cachedFor = null;
    timeout = defaultTimeout;
    loadMode = _loadModeFromServer;
    renderPng = _renderReceiptPng;
    upload = _uploadToBucket;
  }

  /// يحضّر صورة البطاقة ويعيد مسارها في المخزن، أو `null` (وضع النص، لا
  /// فاتورة، فشل، أو تجاوز [timeout]).
  Future<String?> prepare({
    required String userId,
    required int? invoiceId,
    int? orderId,
    PrintSettingsData? printSettings,
    DateTime? now,
  }) async {
    if (userId.isEmpty || invoiceId == null || invoiceId <= 0) return null;
    try {
      return await _prepare(
        userId: userId,
        invoiceId: invoiceId,
        orderId: orderId,
        printSettings: printSettings,
        now: now ?? DateTime.now(),
      ).timeout(timeout);
    } on TimeoutException {
      AppLogger.warn('oil_change_wa_image', 'timeout → text card');
      return null;
    } catch (e, st) {
      AppLogger.error('oil_change_wa_image', 'prepare', e, st);
      return null;
    }
  }

  Future<String?> _prepare({
    required String userId,
    required int invoiceId,
    required int? orderId,
    required PrintSettingsData? printSettings,
    required DateTime now,
  }) async {
    if (await _mode(userId) != 'image') return null;
    final png = await renderPng(invoiceId, printSettings);
    if (png == null || png.isEmpty || png.length > maxBytes) return null;
    final path = objectPath(
      userId: userId,
      ref: orderId != null && orderId > 0 ? 'o$orderId' : 'i$invoiceId',
      now: now,
    );
    await upload(path, png);
    return path;
  }

  /// `{userId}/{ref}_{millis}.png` — اسم جديد لكل إرسال (تصحيح الرقم يعيد
  /// الإرسال)، ويطابق ما تقبله البوابة: مجلد المحل واسم بسيط.
  static String objectPath({
    required String userId,
    required String ref,
    required DateTime now,
  }) => '$userId/${ref}_${now.millisecondsSinceEpoch}.png';

  Future<String> _mode(String userId) async {
    final at = _cachedAt;
    if (_cachedMode != null &&
        _cachedFor == userId &&
        at != null &&
        DateTime.now().difference(at) < _modeTtl) {
      return _cachedMode!;
    }
    final mode = await loadMode(userId);
    _cachedMode = mode;
    _cachedFor = userId;
    _cachedAt = DateTime.now();
    return mode;
  }

  /// بعد تغيير الوضع من الإعدادات.
  void forgetMode() => _cachedAt = null;

  // لا صف = الافتراضي صورة (من شاشة «شكل بطاقة واتساب»).
  static Future<String> _loadModeFromServer(String userId) async =>
      (await OilCardWhatsappSettingsService.instance.load(userId)).mode.name;

  /// صورة إيصال الفاتورة كما تصل الزبون — للإرسال ولمعاينة الإعدادات.
  static Future<Uint8List?> renderInvoicePng(
    int invoiceId, [
    PrintSettingsData? printSettings,
  ]) => _renderReceiptPng(invoiceId, printSettings);

  static Future<Uint8List?> _renderReceiptPng(
    int invoiceId,
    PrintSettingsData? printSettings,
  ) async {
    final doc = await ReceiptBuilders.forInvoiceId(invoiceId);
    if (doc == null) return null;
    final settings =
        printSettings ?? await PrintSettingsRepository.instance.load();
    final conn = await PrinterConnection.load(legacy: settings);
    return ReceiptPrinter.shareImageBytes(
      doc,
      settings: settings,
      paper: conn.effectivePaper,
    );
  }

  static Future<void> _uploadToBucket(String path, Uint8List bytes) async {
    await Supabase.instance.client.storage
        .from(bucket)
        .uploadBinary(
          path,
          bytes,
          fileOptions: const FileOptions(contentType: 'image/png'),
        );
  }
}
