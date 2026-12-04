import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../utils/app_logger.dart';

/// آخر رد من الخادم لصفحات واتساب، محفوظ على هذا الجهاز فقط ولكل حساب وحده.
/// الصفحة تُعرض منه فوراً (بإنترنت أو بدونه) ثم تتحدث من الخادم.
class WaDeviceCache {
  WaDeviceCache._();

  static const _prefix = 'wa_dev_cache_v1:';

  static String? _key(String name) {
    try {
      final uid = Supabase.instance.client.auth.currentUser?.id;
      if (uid == null) return null;
      return '$_prefix$uid:$name';
    } catch (_) {
      return null;
    }
  }

  /// null إن لم يُحفظ شيء بعد (أو لا حساب).
  static Future<Object?> read(String name) async {
    final k = _key(name);
    if (k == null) return null;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(k);
      if (raw == null || raw.isEmpty) return null;
      return jsonDecode(raw);
    } catch (e) {
      AppLogger.warn('wa_device_cache', 'read $name failed: $e');
      return null;
    }
  }

  static Future<void> write(String name, Object? value) async {
    final k = _key(name);
    if (k == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(k, jsonEncode(value));
    } catch (e) {
      AppLogger.warn('wa_device_cache', 'write $name failed: $e');
    }
  }

  static Map<String, dynamic>? asMap(Object? v) =>
      v is Map ? Map<String, dynamic>.from(v) : null;
}
