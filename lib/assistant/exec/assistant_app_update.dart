import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../../services/app_remote_config_service.dart';
import '../../services/windows_update/windows_updater_service.dart';

/// المساعد يتحكم بالتحديث (feedback: assistant controls everything):
/// «حدّث البرنامج» / «اكو تحديث؟» / «شنو نسختي؟».
///
/// على ويندوز يبدأ التحميل داخل البرنامج، والشريط أعلى الشاشة يكمل.
/// لا يعيد التشغيل بنفسه: زر «أعد التشغيل الآن» يتحقق من الفاتورة المفتوحة.
Future<String> assistantAppUpdateReply({
  bool? isWindows,
  Future<String> Function()? installedVersion,
  Future<AppRemoteConfigData> Function()? refresh,
  WindowsUpdaterService? service,
}) async {
  final windows = isWindows ??
      (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows);
  final installed = AppRemoteConfigService.normalizeVersion(
    await (installedVersion ?? _installed)(),
  );
  if (!windows) {
    return 'نسختك $installed. تحديث الهاتف يكون من Google Play.';
  }
  final svc = service ?? WindowsUpdaterService.instance;
  AppRemoteConfigData? cfg;
  try {
    cfg = await (refresh ??
        () => AppRemoteConfigService.instance.refresh(force: true))();
    await svc.evaluate(cfg: cfg, installedVersion: installed);
  } catch (_) {
    // بلا إنترنت: نجيب من آخر حالة معروفة.
  }
  final v = svc.latestVersion;
  switch (svc.phase) {
    case WindowsUpdatePhase.idle:
      // الميزة مطفأة من السيرفر لكن توجد نسخة أحدث: التحميل من الموقع.
      final latest = cfg?.latestVersionForPlatform(isWindows: true) ?? '';
      if (AppRemoteConfigService.isUpdateAvailable(
        installedVersion: installed,
        latestVersion: latest,
      )) {
        return 'نسختك $installed، وأكو نسخة أحدث $latest. نزّلها من موقع نابو.';
      }
      return 'نسختك $installed، وهي الأحدث.';
    case WindowsUpdatePhase.available:
    case WindowsUpdatePhase.failed:
      // لا ننتظر انتهاء التحميل: الجواب فوري والشريط يكمل.
      unawaited(svc.download());
      return 'بديت أنزّل التحديث $v. تابع الشريط فوق، وتكدر تكمل شغلك.';
    case WindowsUpdatePhase.downloading:
      final p = svc.progress;
      return p == null
          ? 'التحديث $v ينزل هسه.'
          : 'التحديث $v ينزل هسه: ${(p * 100).round()}٪.';
    case WindowsUpdatePhase.ready:
      return 'التحديث $v جاهز. اضغط «أعد التشغيل الآن» بالشريط فوق، أو «عند إغلاق البرنامج».';
    case WindowsUpdatePhase.installing:
      return 'جارٍ التحديث، نابو يرجع بعد ثوانٍ.';
  }
}

Future<String> _installed() async => (await PackageInfo.fromPlatform()).version;
