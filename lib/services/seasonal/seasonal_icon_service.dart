import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../utils/app_logger.dart';
import '../app_remote_config_service.dart';
import 'seasonal_icon_rules.dart';

/// محرك أيقونة المناسبات: يقرر أي أيقونة يجب أن تظهر الآن.
///
/// لا يغيّر الأيقونة بنفسه؛ ينشر القرار في [active]، وتطبّقه طبقة كل نظام
/// (أندرويد/ويندوز/آيفون) ونافذة التهنئة في مراحل لاحقة.
///
/// مصادر القرار:
/// - قراءة `app_remote_config` الناجحة ([AppRemoteConfigService.fetched])
///   عند الإقلاع والرجوع للتطبيق.
/// - رسالة البث `app-config`/`changed` من لوحة الإدارة: إعادة قراءة فورية.
/// - مؤقت على أقرب موعد (نهاية العيد، بداية رأس السنة ونهايته) بلا إنترنت.
/// - آخر إعداد محفوظ على الجهاز، فيعمل بلا إنترنت بعد إعادة التشغيل.
///
/// خطة: docs/specs/seasonal_app_icon_plan_ar.md (م3)
class SeasonalIconService with WidgetsBindingObserver {
  SeasonalIconService._({
    DateTime Function()? clock,
    Future<void> Function()? refreshRemote,
  })  : _clock = clock ?? DateTime.now,
        _refreshRemote = refreshRemote ?? _defaultRefresh;

  static final SeasonalIconService instance = SeasonalIconService._();

  /// للاختبار: ساعة وقراءة خادم مزيّفتان.
  @visibleForTesting
  factory SeasonalIconService.forTest({
    required DateTime Function() clock,
    Future<void> Function()? refreshRemote,
  }) =>
      SeasonalIconService._(clock: clock, refreshRemote: refreshRemote);

  static const String prefKey = 'seasonal.config_json';

  /// آخر موسم ظهرت تهنئته على هذا الجهاز (لكل مناسبة مفتاح).
  static String greetedPrefKey(SeasonalOccasion o) => 'seasonal.greeted.${o.key}';
  static const String channelTopic = 'app-config';
  static const String channelEvent = 'changed';

  /// أقصى انتظار للمؤقت قبل إعادة الحساب، حتى لو كان الموعد أبعد
  /// (تغيير ساعة الجهاز، أو نوم الحاسوب). حساب محلي بلا شبكة.
  static const Duration maxTimerWait = Duration(minutes: 30);

  /// تأخير عشوائي قبل القراءة بعد البث، حتى لا تطلب كل المحلات في نفس الثانية.
  static const int broadcastJitterMaxMs = 5000;

  final DateTime Function() _clock;
  final Future<void> Function() _refreshRemote;

  final ValueNotifier<SeasonalOccasion> active =
      ValueNotifier<SeasonalOccasion>(SeasonalOccasion.original);

  SeasonalConfig _config = SeasonalConfig.fallback;
  SeasonalConfig get config => _config;

  bool _started = false;
  Timer? _timer;
  StreamSubscription<AppRemoteConfigData>? _remoteSub;
  RealtimeChannel? _channel;
  Timer? _broadcastDebounce;
  final Random _random = Random();

  static Future<void> _defaultRefresh() async {
    await AppRemoteConfigService.instance.refresh(force: true);
  }

  /// يُستدعى مرة بعد تهيئة Supabase. لا يرمي أبداً.
  Future<void> start() async {
    if (_started) return;
    _started = true;
    try {
      await _restoreSaved();
      _remoteSub = AppRemoteConfigService.instance.fetched.listen(
        (cfg) => unawaited(applyRemote(cfg.seasonalRaw)),
      );
      // قراءة تمّت قبل التشغيل (شاشة البداية) لا تضيع.
      final current = AppRemoteConfigService.instance.current.seasonalRaw;
      if (current != null) await applyRemote(current);
      WidgetsBinding.instance.addObserver(this);
      _attachBroadcast();
    } catch (e, st) {
      AppLogger.error('SeasonalIcon', 'start', e, st);
    }
  }

  /// إعداد جديد من الخادم. `null` = لم نقرأ الخادم، فلا يتغير شيء.
  @visibleForTesting
  Future<void> applyRemote(Map<String, dynamic>? raw) async {
    if (raw == null) return;
    _config = SeasonalConfig.fromJson(raw);
    evaluate();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(prefKey, jsonEncode(raw));
    } catch (e) {
      AppLogger.warn('SeasonalIcon', 'save config: $e');
    }
  }

  Future<void> _restoreSaved() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(prefKey);
      if (saved != null && saved.isNotEmpty) {
        _config = SeasonalConfig.fromJson(jsonDecode(saved));
      }
    } catch (e) {
      AppLogger.warn('SeasonalIcon', 'restore config: $e');
    }
    evaluate();
  }

  /// يحسب الأيقونة الآن ويضبط المؤقت على أقرب موعد.
  @visibleForTesting
  void evaluate() {
    final now = _clock();
    final next = activeOccasion(_config, now);
    if (active.value != next) {
      AppLogger.info('SeasonalIcon', 'icon → ${next.key}');
      active.value = next;
    }
    _timer?.cancel();
    var wait = nextSeasonalBoundary(_config, now).difference(now.toUtc());
    if (wait > maxTimerWait) wait = maxTimerWait;
    if (wait < Duration.zero) wait = Duration.zero;
    _timer = Timer(wait + const Duration(milliseconds: 500), evaluate);
  }

  void _attachBroadcast() {
    try {
      final channel = Supabase.instance.client.channel(channelTopic);
      channel.onBroadcast(
        event: channelEvent,
        callback: (_) => onBroadcast(),
      );
      channel.subscribe((status, [error]) {
        if (error != null) {
          AppLogger.warn('SeasonalIcon', 'channel $status: $error');
        }
      });
      _channel = channel;
    } catch (e) {
      // بلا بث يبقى الإقلاع والرجوع للتطبيق كافيين.
      AppLogger.warn('SeasonalIcon', 'attach broadcast: $e');
    }
  }

  /// لوحة الإدارة غيّرت الإعداد: نقرأه بعد تأخير عشوائي قصير.
  @visibleForTesting
  void onBroadcast() {
    _broadcastDebounce?.cancel();
    _broadcastDebounce = Timer(
      Duration(milliseconds: _random.nextInt(broadcastJitterMaxMs)),
      () => unawaited(_refreshSafe()),
    );
  }

  Future<void> _refreshSafe() async {
    try {
      await _refreshRemote();
    } catch (e) {
      AppLogger.warn('SeasonalIcon', 'refresh: $e');
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      // المواعيد تُحسب فوراً بلا شبكة، ثم قراءة الخادم (التخزين المؤقت دقيقتان).
      evaluate();
      unawaited(
        AppRemoteConfigService.instance.refresh().then((_) {}, onError: (_) {}),
      );
    }
  }

  /// التهنئة التي يجب أن تظهر الآن على هذا الجهاز، أو `null`.
  /// لا تهنئة للأيقونة الأصلية، ولا بعد انتهاء المناسبة، ولا مرتين لنفس الموسم.
  Future<SeasonalOccasion?> pendingGreeting() async {
    final now = _clock();
    final o = activeOccasion(_config, now);
    final id = seasonIdFor(o, _config, now);
    if (id == null) return null;
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getString(greetedPrefKey(o)) == id) return null;
    } catch (e) {
      AppLogger.warn('SeasonalIcon', 'read greeted: $e');
      return null;
    }
    return o;
  }

  /// تُسجَّل قبل عرض النافذة، فلا تظهر مرتين حتى لو كانت شاشتان رئيسيتان.
  Future<void> markGreeted(SeasonalOccasion o) async {
    final id = seasonIdFor(o, _config, _clock());
    if (id == null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(greetedPrefKey(o), id);
    } catch (e) {
      AppLogger.warn('SeasonalIcon', 'save greeted: $e');
    }
  }

  @visibleForTesting
  Future<void> dispose() async {
    _timer?.cancel();
    _broadcastDebounce?.cancel();
    await _remoteSub?.cancel();
    final ch = _channel;
    if (ch != null) {
      try {
        await Supabase.instance.client.removeChannel(ch);
      } catch (_) {}
    }
    if (_started) WidgetsBinding.instance.removeObserver(this);
  }
}
