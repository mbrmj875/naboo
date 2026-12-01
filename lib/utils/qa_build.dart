import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// نسخة الاختبار على المحاكي فقط (الحزمة com.basra.storemanager.qa).
///
/// بطلب المالك: هذه النسخة لا تطلب رمز PIN، حتى تُختبر الشاشات على بيانات
/// حساب المالك نفسه دون إدخال الرمز في كل مرة. نسخ المتجر والويندوز والماك
/// حزمتها مختلفة، فلا يتغيّر فيها شيء.
class QaBuild {
  QaBuild._();

  static const String kQaPackage = 'com.basra.storemanager.qa';

  static Future<bool>? _isQa;

  /// للاختبارات فقط.
  @visibleForTesting
  static set debugOverride(bool? value) {
    _isQa = value == null ? null : Future.value(value);
  }

  static Future<bool> isQaPackage() {
    return _isQa ??= _resolve();
  }

  static Future<bool> _resolve() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return false;
    try {
      final info = await PackageInfo.fromPlatform();
      return info.packageName == kQaPackage;
    } catch (_) {
      return false;
    }
  }

  /// تخطّي رمز PIN: في نسخة الاختبار وحدها.
  static Future<bool> skipPin() => isQaPackage();
}
