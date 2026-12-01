import 'package:flutter/foundation.dart';

import '../services/app_remote_config_service.dart';

/// هل مساعد نابو الجديد مفعّل لهذا المحل؟ (م0-7)
///
/// الجديد مفعّل للجميع. الإعداد العام (`app_remote_config.config.assistant`)
/// يحمل مفتاح الطوارئ `kill` ومفاتيح القدرات فقط.
class AssistantRollout extends ChangeNotifier {
  AssistantRollout._();
  static final AssistantRollout instance = AssistantRollout._();

  AssistantRemoteFlags get flags => AppRemoteConfigService.instance.current.assistant;

  /// الذكاء (إجابات الخادم) مفعّل. الصفحة الجديدة تُفتح دائماً؛ مفتاح الطوارئ
  /// `kill` وحده يوقف إجابات الخادم، فتبقى الأجوبة المحلية والإرشاد.
  bool get v2Enabled => debugForceV2 ?? !flags.kill;

  /// للاختبارات فقط: يفرض قيمة المفتاح.
  @visibleForTesting
  bool? debugForceV2;

  bool get executeEnabled => v2Enabled && flags.executeEnabled;
  bool get webEnabled => v2Enabled && flags.webEnabled;
  bool get imagesEnabled => v2Enabled && flags.imagesEnabled;

  /// يُستدعى عند فتح المساعد وبعد تسجيل الدخول. يحترم مهلة دقيقتين.
  Future<bool> refresh({bool force = false}) async {
    if (debugForceV2 != null) return v2Enabled;
    final before = v2Enabled;
    await AppRemoteConfigService.instance.refresh(force: force);
    if (before != v2Enabled) notifyListeners();
    return v2Enabled;
  }

}
