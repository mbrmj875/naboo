import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../../utils/app_logger.dart';
import '../app_remote_config_service.dart';

/// مراحل تحديث ويندوز من داخل التطبيق.
enum WindowsUpdatePhase {
  /// لا تحديث، أو الميزة مطفأة من السيرفر.
  idle,

  /// يوجد تحديث ولم يبدأ التحميل.
  available,

  /// جارٍ التحميل (مع [WindowsUpdaterService.received] و[total]).
  downloading,

  /// الملف كامل وبصمته مطابقة؛ ينتظر «أعد التشغيل الآن» أو الإغلاق.
  ready,

  /// يُشغَّل المثبّت والتطبيق يغلق.
  installing,

  /// فشل التحميل أو البصمة؛ [WindowsUpdaterService.error] فيه السبب.
  failed,
}

/// يشغّل المثبّت. على ويندوز: عملية منفصلة تبقى بعد إغلاق نابو.
typedef InstallerLauncher = Future<void> Function(String path, List<String> args);

/// تحديث ويندوز من داخل التطبيق: فحص، تحميل مع استئناف، بصمة SHA-256،
/// ثم تثبيت صامت وإعادة فتح. خطة docs/specs/windows_in_app_update_plan_ar.md.
///
/// لا يقرّر الواجهة: الواجهة تستمع وتعرض النافذة أو الشريط.
class WindowsUpdaterService extends ChangeNotifier {
  WindowsUpdaterService({
    http.Client Function()? clientFactory,
    Directory Function()? tempRoot,
    InstallerLauncher? launcher,
    void Function()? exitApp,
    bool? isWindows,
    this.retryDelay = const Duration(seconds: 2),
  })  : _clientFactory = clientFactory ?? http.Client.new,
        _tempRoot = tempRoot ?? (() => Directory.systemTemp),
        _launcher = launcher ?? _launchDetached,
        _exitApp = exitApp ?? (() => exit(0)),
        _isWindows =
            isWindows ?? (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows);

  static final WindowsUpdaterService instance = WindowsUpdaterService();

  /// معاملات المثبّت: صامت، يغلق نابو، ثم يعيد فتحه (سطر [Run] المشروط).
  static const String relaunchArg = '/NABOOAUTOUPDATE';
  static const List<String> silentArgs = [
    '/VERYSILENT',
    '/SUPPRESSMSGBOXES',
    '/NORESTART',
    '/CLOSEAPPLICATIONS',
    relaunchArg,
  ];

  static const String pendingVersionKey = 'win_update.pending_version';
  static const String dismissedKey = 'win_update.dismissed';
  static const int maxAttempts = 3;

  final http.Client Function() _clientFactory;
  final Directory Function() _tempRoot;
  final InstallerLauncher _launcher;
  final void Function() _exitApp;
  final bool _isWindows;
  final Duration retryDelay;

  WindowsUpdatePhase _phase = WindowsUpdatePhase.idle;
  WindowsUpdateInfo _info = WindowsUpdateInfo.none;
  String _url = '';
  String _latest = '';
  String _installed = '';
  int _received = 0;
  int _total = 0;
  String? _error;
  bool _installOnExit = false;
  bool _cancelRequested = false;
  String? _readyPath;
  Timer? _periodic;

  WindowsUpdatePhase get phase => _phase;
  WindowsUpdateInfo get info => _info;
  String get latestVersion => _latest;
  String get installedVersion => _installed;
  int get received => _received;
  int get total => _total;
  String? get error => _error;
  bool get installOnExit => _installOnExit;

  /// نسبة التقدم من 0 إلى 1، أو null إن لم يُعرف الحجم.
  double? get progress =>
      _total > 0 ? (_received / _total).clamp(0.0, 1.0).toDouble() : null;

  /// هل الميزة متاحة على هذا الجهاز الآن؟
  bool get isActive => _phase != WindowsUpdatePhase.idle;

  void _set(WindowsUpdatePhase p, {String? error}) {
    _phase = p;
    _error = error;
    notifyListeners();
  }

  /// يقارن نسخة الجهاز بإعدادات السيرفر. لا يعيد الحالة للخلف أثناء
  /// تحميل أو جاهزية النسخة نفسها.
  Future<void> evaluate({
    required AppRemoteConfigData cfg,
    required String installedVersion,
  }) async {
    if (!_isWindows) return;
    _installed = AppRemoteConfigService.normalizeVersion(installedVersion);
    final info = cfg.windowsUpdate;
    final latest = AppRemoteConfigService.normalizeVersion(
      cfg.latestVersionForPlatform(isWindows: true),
    );
    final url = cfg.downloadUrlForPlatform(isWindows: true);
    final wanted = info.canUpdateInApp &&
        url.isNotEmpty &&
        AppRemoteConfigService.isUpdateAvailable(
          installedVersion: _installed,
          latestVersion: latest,
        );
    if (!wanted) {
      if (_phase != WindowsUpdatePhase.installing) {
        _info = WindowsUpdateInfo.none;
        _latest = '';
        _set(WindowsUpdatePhase.idle);
      }
      return;
    }
    final busy = _phase == WindowsUpdatePhase.downloading ||
        _phase == WindowsUpdatePhase.ready ||
        _phase == WindowsUpdatePhase.installing;
    if (busy && latest == _latest && info.sha256 == _info.sha256) return;

    _info = info;
    _url = url;
    _latest = latest;
    _received = 0;
    _total = info.sizeBytes;
    _readyPath = null;
    // ملف سابق كامل لهذه النسخة يُستعمل دون تحميل جديد.
    final done = _finalFile();
    if (await done.exists() && await _matches(done)) {
      _readyPath = done.path;
      _set(WindowsUpdatePhase.ready);
      return;
    }
    _set(WindowsUpdatePhase.available);
  }

  Directory _dir() =>
      Directory('${_tempRoot().path}${Platform.pathSeparator}naboo-update');

  File _finalFile() => File(
      '${_dir().path}${Platform.pathSeparator}naboo-setup-$_latest.exe');

  File _partFile() => File('${_finalFile().path}.part');

  /// يحمّل الملف قطعة قطعة، ويكمل من حيث توقف عند الانقطاع.
  Future<void> download() async {
    if (_phase == WindowsUpdatePhase.downloading ||
        _phase == WindowsUpdatePhase.ready ||
        _phase == WindowsUpdatePhase.installing ||
        _latest.isEmpty) {
      return;
    }
    _cancelRequested = false;
    await _dir().create(recursive: true);
    final part = _partFile();
    _received = await part.exists() ? await part.length() : 0;
    _set(WindowsUpdatePhase.downloading);

    Object? lastError;
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      try {
        await _fetchOnce(part);
        lastError = null;
        break;
      } on _Cancelled {
        _set(WindowsUpdatePhase.available);
        return;
      } catch (e) {
        lastError = e;
        AppLogger.warn('WindowsUpdate', 'محاولة $attempt فشلت: $e');
        if (attempt < maxAttempts) await Future<void>.delayed(retryDelay * attempt);
      }
    }
    if (lastError != null) {
      _set(
        WindowsUpdatePhase.failed,
        error: 'تعذّر تحميل التحديث. تحقق من الإنترنت ثم حاول مجدداً.',
      );
      return;
    }

    if (!await _matches(part)) {
      // ملف تالف أو مُعدَّل: يُحذف ولا يُشغَّل أبداً.
      await _safeDelete(part);
      _received = 0;
      _set(
        WindowsUpdatePhase.failed,
        error: 'الملف الذي وصل غير سليم، فلم يُثبَّت. حاول مجدداً.',
      );
      return;
    }
    final done = _finalFile();
    await _safeDelete(done);
    await part.rename(done.path);
    _readyPath = done.path;
    _set(WindowsUpdatePhase.ready);
  }

  Future<void> _fetchOnce(File part) async {
    final client = _clientFactory();
    IOSink? sink;
    try {
      final have = await part.exists() ? await part.length() : 0;
      final req = http.Request('GET', Uri.parse(_url));
      if (have > 0) req.headers['Range'] = 'bytes=$have-';
      final res = await client.send(req).timeout(const Duration(seconds: 30));
      if (res.statusCode == 416 && have > 0) {
        // الملف المحفوظ كامل الطول أصلاً.
        await res.stream.drain<void>();
        _received = have;
        return;
      }
      final append = res.statusCode == 206 && have > 0;
      if (res.statusCode != 200 && !append) {
        await res.stream.drain<void>();
        throw HttpException('HTTP ${res.statusCode}');
      }
      _received = append ? have : 0;
      final len = res.contentLength;
      if (len != null && len > 0) _total = _received + len;
      sink = part.openWrite(mode: append ? FileMode.append : FileMode.write);
      var lastNotify = DateTime.now();
      await for (final chunk in res.stream.timeout(const Duration(seconds: 30))) {
        if (_cancelRequested) throw const _Cancelled();
        sink.add(chunk);
        _received += chunk.length;
        final now = DateTime.now();
        if (now.difference(lastNotify) > const Duration(milliseconds: 150)) {
          lastNotify = now;
          notifyListeners();
        }
      }
      await sink.flush();
      notifyListeners();
    } finally {
      await sink?.close();
      client.close();
    }
  }

  /// يوقف التحميل ويحتفظ بالجزء الذي نزل.
  void cancel() {
    if (_phase == WindowsUpdatePhase.downloading) _cancelRequested = true;
  }

  Future<bool> _matches(File f) async {
    if (_info.sizeBytes > 0 && await f.length() != _info.sizeBytes) return false;
    final digest = await sha256.bind(f.openRead()).first;
    return digest.toString() == _info.sha256;
  }

  Future<void> _safeDelete(File f) async {
    try {
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  /// «عند إغلاق البرنامج»: يُثبَّت حين يغلق المستخدم نابو.
  void setInstallOnExit(bool value) {
    if (_installOnExit == value) return;
    _installOnExit = value;
    notifyListeners();
  }

  /// يشغّل المثبّت الصامت. [beforeInstall] يحفظ ويرفع ما لم يُرسَل
  /// (بمهلة)، و[exitAfter] يغلق نابو حتى يستبدل المثبّت الملفات.
  ///
  /// [exitAfter] مطفأ عند «عند إغلاق البرنامج»: المستخدم أغلقه بنفسه، فلا
  /// يُمرَّر `/NABOOAUTOUPDATE` ولا يُعاد فتح نابو تلقائياً.
  Future<bool> install({
    Future<void> Function()? beforeInstall,
    bool exitAfter = true,
  }) async {
    final path = _readyPath;
    if (_phase != WindowsUpdatePhase.ready || path == null) return false;
    _set(WindowsUpdatePhase.installing);
    if (beforeInstall != null) {
      try {
        await beforeInstall().timeout(const Duration(seconds: 15));
      } catch (e) {
        // البيانات محفوظة في SQLite وتُرفع بعد الفتح؛ لا نوقف التحديث.
        AppLogger.warn('WindowsUpdate', 'قبل التثبيت: $e');
      }
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(pendingVersionKey, _latest);
      final args = exitAfter
          ? silentArgs
          : silentArgs.where((a) => a != relaunchArg).toList();
      await _launcher(path, args);
    } catch (e, st) {
      AppLogger.error('WindowsUpdate', 'تشغيل المثبّت', e, st);
      _set(
        WindowsUpdatePhase.failed,
        error: 'تعذّر تشغيل التحديث. نزّله من الموقع بدلاً من ذلك.',
      );
      return false;
    }
    if (exitAfter) _exitApp();
    return true;
  }

  /// عند الإغلاق: يثبّت إن اختار المستخدم «عند إغلاق البرنامج».
  Future<void> installIfRequestedOnExit() async {
    if (!_installOnExit || _phase != WindowsUpdatePhase.ready) return;
    await install(exitAfter: false);
  }

  /// بعد الإقلاع: هل نجح تحديث سابق؟ يُرجع نص «تم التحديث» أو «تعذّر» مرة
  /// واحدة، ثم يمسح الملفات المؤقتة.
  Future<String?> takeResultAfterLaunch(String installedVersion) async {
    if (!_isWindows) return null;
    final prefs = await SharedPreferences.getInstance();
    final pending = prefs.getString(pendingVersionKey) ?? '';
    if (pending.isEmpty) return null;
    await prefs.remove(pendingVersionKey);
    final ok = AppRemoteConfigService.compareVersions(
          AppRemoteConfigService.normalizeVersion(installedVersion),
          pending,
        ) >=
        0;
    if (ok) {
      try {
        final d = _dir();
        if (await d.exists()) await d.delete(recursive: true);
      } catch (_) {}
      return 'تم التحديث إلى $pending';
    }
    return 'تعذّر التحديث إلى $pending. ستظهر لك المحاولة من جديد.';
  }

  /// «لاحقاً» يُخفي النافذة حتى اليوم التالي لهذه النسخة.
  Future<void> dismissForToday({DateTime? now}) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(dismissedKey, '${_day(now)}|$_latest');
  }

  Future<bool> dismissedToday({DateTime? now}) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(dismissedKey) == '${_day(now)}|$_latest';
  }

  static String _day(DateTime? now) {
    final d = now ?? DateTime.now();
    return '${d.year}-${d.month}-${d.day}';
  }

  /// فحص دوري: المحلات تترك البرنامج مفتوحاً أياماً.
  void startPeriodicCheck({
    required Future<String> Function() installedVersion,
    Duration every = const Duration(hours: 6),
  }) {
    if (!_isWindows || _periodic != null) return;
    _periodic = Timer.periodic(every, (_) async {
      try {
        final cfg = await AppRemoteConfigService.instance.refresh(force: true);
        await evaluate(cfg: cfg, installedVersion: await installedVersion());
      } catch (e) {
        AppLogger.warn('WindowsUpdate', 'فحص دوري: $e');
      }
    });
  }

  static Future<void> _launchDetached(String path, List<String> args) async {
    await Process.start(path, args, mode: ProcessStartMode.detached);
  }

  @visibleForTesting
  void resetForTest() {
    _periodic?.cancel();
    _periodic = null;
    _phase = WindowsUpdatePhase.idle;
    _info = WindowsUpdateInfo.none;
    _latest = '';
    _url = '';
    _received = 0;
    _total = 0;
    _error = null;
    _installOnExit = false;
    _readyPath = null;
  }
}

class _Cancelled implements Exception {
  const _Cancelled();
}
