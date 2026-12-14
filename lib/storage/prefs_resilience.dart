import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';

import 'atomic_prefs_store.dart';

/// حماية إعدادات ويندوز من الانطفاء المفاجئ (مشكلة 14-12-2026).
///
/// يُستدعى أول شيء في `main` قبل أي `SharedPreferences.getInstance()`.

AtomicPrefsStore? _store;
AtomicPrefsStore? _bindingStore;

Future<String?> _supportDir() async =>
    (await getApplicationSupportDirectory()).path;

/// يستبدل مخزن ويندوز بمخزن يكتب بأمان. لا يغيّر شيئاً على المنصات الأخرى.
void installResilientPrefsStore() {
  if (kIsWeb || !Platform.isWindows) return;
  final store = AtomicPrefsStore(directoryResolver: _supportDir);
  SharedPreferencesStorePlatform.instance = store;
  _store = store;
}

/// صحيح إذا وُجد ملف الإعدادات تالفاً بلا أي نسخة سليمة، فبدأ فارغاً.
bool get prefsStartedEmptyAfterCorruption =>
    _store?.lastLoadOutcome == PrefsLoadOutcome.startedEmptyAfterCorruption;

/// وصف ما جرى عند قراءة ملف الإعدادات (للسجل والتشخيص).
String get prefsLoadOutcomeName => _store?.lastLoadOutcome.name ?? 'default';

AtomicPrefsStore? _binding() {
  if (kIsWeb || !Platform.isWindows) return null;
  return _bindingStore ??= AtomicPrefsStore(
    directoryResolver: _supportDir,
    fileName: 'naboo_device_binding',
  );
}

/// نسخة ثانية من ربط الجهاز بالمالك في ملف منفصل.
Future<void> saveDeviceBindingBackup(Map<String, String> values) async {
  final s = _binding();
  if (s == null) return;
  try {
    for (final e in values.entries) {
      await s.setValue('String', e.key, e.value);
    }
  } catch (e) {
    debugPrint('saveDeviceBindingBackup: $e');
  }
}

Future<Map<String, String>> readDeviceBindingBackup() async {
  final s = _binding();
  if (s == null) return const {};
  try {
    final all = await s.getAllWithParameters(
      GetAllParameters(filter: PreferencesFilter(prefix: '')),
    );
    return all.map((k, v) => MapEntry(k, v.toString()));
  } catch (e) {
    debugPrint('readDeviceBindingBackup: $e');
    return const {};
  }
}

Future<void> clearDeviceBindingBackup() async {
  final s = _binding();
  if (s == null) return;
  try {
    await s.clearWithParameters(
      ClearParameters(filter: PreferencesFilter(prefix: '')),
    );
  } catch (e) {
    debugPrint('clearDeviceBindingBackup: $e');
  }
}
