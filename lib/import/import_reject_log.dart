// خطة الاستيراد، المرحلة 6: تسجيل أسباب رفض الأسطر لنعرف ما يفشل في ملفات
// المحلات. يُرسل رموز الأسباب وأعدادها فقط: لا أسماء، ولا أرقام، ولا قيم،
// ولا اسم الملف. الخادم يجمعها يومياً بلا هوية الحساب
// (`import_report_rejects` في migrations/20261205_import_upload.sql).

import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';

import 'parties/party_preview.dart';
import 'product_preview.dart';
import 'sources/import_file_reader.dart';

class ImportRejectLog {
  ImportRejectLog._();

  /// للاختبار: بدل الخادم.
  static Future<void> Function(Map<String, Object?> payload)? debugSend;

  /// رمز ثابت من نص سبب رفض الزبائن/الموردين/السيارات. النص قد يحوي قيمة
  /// من الملف، فلا يُرسل أبداً.
  static String partyCode(String? reasonAr) {
    final r = reasonAr ?? '';
    if (r.startsWith('بلا اسم')) return 'no_name';
    if (r.startsWith('بلا رقم لوحة')) return 'no_plate';
    if (r.startsWith('رقم اللوحة')) return 'bad_plate';
    if (r.startsWith('سطر مجموع')) return 'total_row';
    if (r.startsWith('الرصيد بالدولار')) return 'usd_no_rate';
    if (r.startsWith('مكرر في الملف (الهاتف')) return 'dup_phone_in_file';
    if (r.startsWith('مكرر في الملف (الاسم')) return 'dup_name_in_file';
    if (r.startsWith('مكررة في الملف')) return 'dup_plate_in_file';
    if (r.contains('الرصيد') || r.contains('غير مفهوم')) return 'bad_balance';
    return 'other';
  }

  static Map<String, int> productReasons(ImportPreview p) {
    final out = <String, int>{};
    for (final r in p.rows) {
      if (r.action != PreviewAction.reject) continue;
      final k = r.reject?.name ?? 'other';
      out[k] = (out[k] ?? 0) + 1;
    }
    return out;
  }

  static Map<String, int> partyReasons(PartyPreview p) {
    final out = <String, int>{};
    for (final r in p.rows) {
      if (r.action != PreviewAction.reject) continue;
      final k = partyCode(r.reasonAr);
      out[k] = (out[k] ?? 0) + 1;
    }
    return out;
  }

  static Map<String, Object?> payload({
    required String entity,
    required ImportFileKind? fileKind,
    required int totalRows,
    required Map<String, int> reasons,
  }) => {
    'p_entity': entity,
    'p_file_kind': fileKind?.name ?? 'paste',
    'p_total': totalRows,
    'p_reasons': reasons,
  };

  /// بعد الحفظ، بلا انتظار ولا أثر إن فشل.
  static void send(Map<String, Object?> payload) {
    unawaited(() async {
      try {
        final d = debugSend;
        if (d != null) {
          await d(payload);
          return;
        }
        if (Supabase.instance.client.auth.currentSession == null) return;
        await Supabase.instance.client
            .rpc<dynamic>('import_report_rejects', params: payload)
            .timeout(const Duration(seconds: 10));
      } catch (_) {}
    }());
  }
}
