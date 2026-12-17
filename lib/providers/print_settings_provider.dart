import 'package:flutter/foundation.dart';

import '../models/print_settings_data.dart';
import '../services/print_settings_repository.dart';
import '../utils/app_logger.dart';

/// إعدادات الطباعة المشتركة بين شاشة الطباعة وإيصال البيع.
class PrintSettingsProvider extends ChangeNotifier {
  PrintSettingsProvider() {
    current = this;
    Future.microtask(() => load());
  }

  /// آخر مزوّد أُنشئ في التطبيق: يحفظ به المساعد فتبقى الشاشات المفتوحة
  /// على نفس القيم ولا تكتب فوق ما حفظه.
  static PrintSettingsProvider? current;

  PrintSettingsData _data = PrintSettingsData.defaults();
  bool _ready = false;

  PrintSettingsData get data => _data;
  bool get isReady => _ready;

  Future<void> load() async {
    try {
      _data = await PrintSettingsRepository.instance.load();
      _ready = true;
      notifyListeners();
    } catch (e, st) {
      AppLogger.error('PrintSettingsProvider', 'load failed', e, st);
      _ready = true;
      notifyListeners();
    }
  }

  Future<void> save(PrintSettingsData d) async {
    await PrintSettingsRepository.instance.save(d);
    _data = d;
    notifyListeners();
  }
}
