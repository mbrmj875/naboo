// خطة الاستيراد، م3-أ: قفل الإصدار قبل استيراد الديون.
//
// الدين الافتتاحي فاتورة من نوع جديد (رقمه 7). النسخ القديمة من التطبيق
// تقرؤه «نقدي» فتحسبه مبيعاً، لذلك لا نسمح باستيراد الديون إلا إذا كانت
// كل أجهزة الحساب النشطة على [openingDebtMinAppVersion] أو أحدث.

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../models/invoice.dart';
import '../../services/app_remote_config_service.dart';

class OpeningDebtGateResult {
  const OpeningDebtGateResult._({
    required this.allowed,
    this.message,
    this.oldDevices = const [],
  });

  const OpeningDebtGateResult.ok() : this._(allowed: true);

  const OpeningDebtGateResult.blocked(
    String message, {
    List<String> oldDevices = const [],
  }) : this._(allowed: false, message: message, oldDevices: oldDevices);

  final bool allowed;
  final String? message;

  /// «اسم الجهاز — الإصدار» لكل جهاز قديم.
  final List<String> oldDevices;
}

class OpeningDebtGate {
  OpeningDebtGate._();

  /// للاختبار: يتجاوز الفحص على السيرفر.
  static Future<OpeningDebtGateResult> Function()? debugOverride;

  /// [vehicles]: النسخ القديمة تحذف السيارة المستوردة بلا بطاقة عند إعادة
  /// حساب السيارات، فيصل الحذف لكل الأجهزة.
  static Future<OpeningDebtGateResult> check({bool vehicles = false}) async {
    final subject = vehicles ? 'السيارات' : 'الديون';
    final o = debugOverride;
    if (o != null) return o();
    final SupabaseClient c;
    try {
      c = Supabase.instance.client;
    } catch (_) {
      return OpeningDebtGateResult.blocked(
        'استيراد $subject يحتاج اتصالاً بالإنترنت للتأكد من إصدار أجهزتك.',
      );
    }
    final uid = c.auth.currentUser?.id;
    if (uid == null) {
      return const OpeningDebtGateResult.blocked(
        'سجّل الدخول أولاً، ثم أعد المحاولة.',
      );
    }
    final List rows;
    try {
      rows = await c
          .from('account_devices')
          .select('device_name, app_version, access_status')
          .eq('user_id', uid)
          .timeout(const Duration(seconds: 12));
    } catch (_) {
      return OpeningDebtGateResult.blocked(
        'استيراد $subject يحتاج اتصالاً بالإنترنت للتأكد من إصدار أجهزتك.',
      );
    }
    final old = <String>[];
    for (final r in rows.whereType<Map<String, dynamic>>()) {
      if ((r['access_status'] ?? 'active').toString() != 'active') continue;
      final v = (r['app_version'] ?? '').toString().trim();
      if (v.isNotEmpty &&
          AppRemoteConfigService.compareVersions(v, openingDebtMinAppVersion) >=
              0) {
        continue;
      }
      final name = (r['device_name'] ?? '').toString().trim();
      old.add(
        '${name.isEmpty ? 'جهاز بلا اسم' : name} — ${v.isEmpty ? 'إصدار غير معروف' : v}',
      );
    }
    if (old.isEmpty) return const OpeningDebtGateResult.ok();
    return OpeningDebtGateResult.blocked(
      'حدّث هذه الأجهزة إلى $openingDebtMinAppVersion أو أحدث قبل استيراد '
      '$subject، أو أوقفها من «الأجهزة». '
      '${vehicles ? 'النسخ القديمة تحذف السيارة التي ليس لها بطاقة.' : 'النسخ القديمة تحسب الدين الافتتاحي بيعاً.'}',
      oldDevices: old,
    );
  }
}
