import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show GotrueAsyncStorage;

/// تخزين رمز PKCE المؤقت لدخول Google ورمز البريد، بلا تعليق أبداً.
///
/// مكتبة `supabase_flutter` تستعمل `SharedPreferencesGotrueAsyncStorage`،
/// وهذه تنتظر للأبد إذا فشل `SharedPreferences.getInstance()` مرة (ملف
/// إعدادات تالف). فلا يُفتح متصفح Google ولا يُرسل رمز البريد (14-12-2026).
///
/// هنا: نسخة في الذاكرة دائماً، والحفظ على القرص محاولة بمهلة قصيرة.
/// الرمز يُقرأ في نفس تشغيل التطبيق عادةً، فالذاكرة تكفي إن فشل القرص.
class SafePkceAsyncStorage extends GotrueAsyncStorage {
  SafePkceAsyncStorage({
    Future<SharedPreferences> Function()? prefs,
    this.diskTimeout = const Duration(seconds: 3),
  }) : _prefs = prefs ?? SharedPreferences.getInstance;

  final Future<SharedPreferences> Function() _prefs;
  final Duration diskTimeout;
  final Map<String, String> _memory = {};

  Future<SharedPreferences?> _disk() async {
    try {
      return await _prefs().timeout(diskTimeout);
    } catch (e) {
      debugPrint('SafePkceAsyncStorage: prefs unavailable: $e');
      return null;
    }
  }

  @override
  Future<String?> getItem({required String key}) async {
    final mem = _memory[key];
    if (mem != null) return mem;
    final p = await _disk();
    try {
      return p?.getString(key);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> setItem({required String key, required String value}) async {
    _memory[key] = value;
    final p = await _disk();
    if (p == null) return;
    try {
      await p.setString(key, value).timeout(diskTimeout);
    } catch (e) {
      debugPrint('SafePkceAsyncStorage: setItem: $e');
    }
  }

  @override
  Future<void> removeItem({required String key}) async {
    _memory.remove(key);
    final p = await _disk();
    if (p == null) return;
    try {
      await p.remove(key).timeout(diskTimeout);
    } catch (e) {
      debugPrint('SafePkceAsyncStorage: removeItem: $e');
    }
  }
}
