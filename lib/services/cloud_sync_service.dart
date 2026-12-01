import '../verticals/oil_change/services/vehicle_registry.dart';
import 'dart:convert';
import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:archive/archive.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'web_financial_write_gate.dart';
import '../models/invoice.dart';
import '../utils/app_logger.dart';
import '../owner/services/business_audit_log_service.dart';
import 'app_remote_config_service.dart';
import 'sync_echo_guard.dart';
import 'catalog_identity.dart';
import 'sync_safety.dart';
import 'sync_tables.dart';
import 'change_capture.dart';
import 'delta_sync_service.dart';
import 'snapshot_drift.dart';
import 'sync_tombstones.dart';
import 'stock_ledger.dart';
import 'database_helper.dart';
import 'device_version_reporter.dart';
import 'invoice_merge_policy.dart';
import 'license_service.dart';
import 'realtime_watchdog.dart';
import 'cloud_sync_run_result.dart';
import 'connectivity_resume_sync.dart';
import 'auth/ensure_fresh_session.dart';
import 'snapshot_push_guards.dart';
import 'snapshot_race_guard.dart';
import 'sync_entity_types.dart';

/// ضغط UTF-8 bytes فقط (بدون Base64) لاستخدامه في chunk v2.
Uint8List gzipSnapshotUtf8(Uint8List raw) {
  return Uint8List.fromList(const GZipEncoder().encodeBytes(raw));
}

/// فك Base64+gzip ثم JSON — دالة top-level لاستخدامها داخل [compute] (R8).
Map<String, dynamic> gzipBase64DecodeSnapshotJson(String encoded) {
  final gz = base64Decode(encoded);
  final decodedBytes = const GZipDecoder().decodeBytes(gz);
  final decoded = utf8.decode(decodedBytes);
  final data = jsonDecode(decoded);
  if (data is! Map<String, dynamic>) {
    throw const FormatException('snapshot payload is not a JSON object');
  }
  return data;
}

/// حقول يقرؤها حارس الخادم من غلاف اللقطة المقسّمة (البند 5.1).
///
/// الخادم لا يفك ضغط الأجزاء، فبدون هذه الحقول لا يرى أي جدول ولا الحجم.
/// تُكتب للقراءة فقط، والتطبيق لا يعتمد عليها عند الاستيراد.
Map<String, Object> chunkedManifestGuardFields(
  Map<String, dynamic> payload,
  int rawBytes,
) {
  final tables = payload['tables'];
  final names = tables is Map
      ? tables.keys.map((k) => '$k').toList()
      : <String>[];
  names.sort();
  return {'table_names': names, 'raw_bytes': rawBytes};
}

/// فك gzip bytes ثم JSON — دالة top-level لاستخدامها داخل [compute] (R8).
Map<String, dynamic> gzipBytesDecodeSnapshotJson(Uint8List gzBytes) {
  final decodedBytes = const GZipDecoder().decodeBytes(gzBytes);
  final decoded = utf8.decode(decodedBytes);
  final data = jsonDecode(decoded);
  if (data is! Map<String, dynamic>) {
    throw const FormatException('snapshot payload is not a JSON object');
  }
  return data;
}

/// نتيجة تسجيل الجهاز: مرفوض = تم فصله من الحساب ولا يُسمح بالدخول حتى يوافق جهاز آخر.
enum DeviceAccessResult { ok, revoked }

/// نتيجة [bootstrapForSignedInUser] — يميّز الجهاز المفصول عن أخطاء الشبكة.
enum CloudBootstrapResult {
  ok,
  deviceRevoked,
  failed;

  bool get isOk => this == CloudBootstrapResult.ok;
}

class DeviceLimitReachedException implements Exception {
  const DeviceLimitReachedException();
  @override
  String toString() => 'DEVICE_LIMIT_REACHED';
}

class WebDeviceRateLimitException implements Exception {
  const WebDeviceRateLimitException();
  @override
  String toString() => 'WEB_DEVICE_RATE_LIMIT';
}

/// يحوّل أخطاء الشبكة/DNS/SQLite الخام إلى رسالة عربية مفهومة للمستخدم.
String humanizeCloudSyncError(Object error) {
  AppLogger.warn('CloudSync', 'sync error raw: $error');
  final msg = error.toString().toLowerCase();
  if (msg.contains('socketexception') ||
      msg.contains('failed host lookup') ||
      msg.contains('no address associated with hostname') ||
      msg.contains('network is unreachable') ||
      msg.contains('connection refused') ||
      msg.contains('connection timed out') ||
      msg.contains('connection reset') ||
      msg.contains('clientexception') && msg.contains('socket')) {
    return 'لا يوجد اتصال بالإنترنت أو تعذّر الوصول إلى السيرفر. '
        'تحقق من الشبكة ثم أعد المحاولة.';
  }
  if (msg.contains('databaseexception') ||
      msg.contains('sqliteexception') ||
      msg.contains('unique constraint') ||
      msg.contains('foreign key constraint') ||
      msg.contains('constraint failed')) {
    AppLogger.warn('CloudSync', 'مزامنة — خطأ قاعدة بيانات: $error');
    return 'تعذّر مزامنة البيانات على هذا الجهاز. '
        'أغلِق التطبيق تماماً ثم أعد فتحه. إن استمرّ الخطأ تواصل مع الدعم.';
  }
  return 'تعذّر إتمام المزامنة. حاول مرة أخرى لاحقاً.';
}

bool isCloudSyncNetworkErrorMessage(String? message) {
  if (message == null || message.trim().isEmpty) return false;
  final msg = message.toLowerCase();
  return msg.contains('socketexception') ||
      msg.contains('failed host lookup') ||
      msg.contains('no address associated with hostname') ||
      msg.contains('clientexception') ||
      message.contains('لا يوجد اتصال بالإنترنت');
}

/// رمز خاص يُعاد لشاشة تسجيل الدخول لعرض واجهة "جهاز مفصول".
const String kDeviceAccessRevokedCode = 'DEVICE_REVOKED';

class AccountDevice {
  const AccountDevice({
    required this.deviceId,
    required this.deviceName,
    required this.platform,
    required this.lastSeenAt,
    required this.createdAt,
    this.accessStatus = 'active',
    this.ownerNotify = false,
  });

  final String deviceId;
  final String deviceName;
  final String platform;
  final DateTime? lastSeenAt;
  final DateTime? createdAt;

  /// `active` أو `revoked` (مفصول — يحتاج موافقة من جهاز نشط).
  final String accessStatus;

  /// هاتف المالك: يستلم إشعارات المحل (خطة الإشعارات، المرحلة 0).
  final bool ownerNotify;

  bool get isRevoked => accessStatus.toLowerCase() == 'revoked';

  static AccountDevice fromMap(Map<String, dynamic> map) {
    DateTime? parseDate(dynamic v) {
      final s = v?.toString();
      if (s == null || s.isEmpty) return null;
      return DateTime.tryParse(s)?.toLocal();
    }

    return AccountDevice(
      deviceId: (map['device_id'] ?? '').toString(),
      deviceName: (map['device_name'] ?? 'جهاز غير معروف').toString(),
      platform: (map['platform'] ?? '').toString(),
      lastSeenAt: parseDate(map['last_seen_at']),
      createdAt: parseDate(map['created_at']),
      accessStatus: (map['access_status'] ?? 'active').toString(),
      ownerNotify: map['owner_notify'] == true,
    );
  }
}

/// نتيجة محاولة سحب آخر لقطة من السحابة.
/// إذا كانت [blockPush] فلا يُسمح بالرفع لاحقاً في نفس [syncNow] — وإلا قد تُستبدل
/// بيانات السحابة بلقطة محلية فارغة أو ناقصة (سبب شائع لاختفاء البيانات على جهاز آخر).
enum _PullOutcome { allowPush, blockPush }

typedef _PullSnapshotResult = ({
  CloudSyncPullStatus status,
  _PullOutcome outcome,
});

/// مزامنة سحابية بنمط snapshot:
/// - تثبيت profile للمستخدم.
/// - سحب آخر snapshot من السحابة (إن وجد).
/// - رفع snapshot جديد من قاعدة الجهاز.
///
/// - التعديل المحلي يُزامَن بعد مهلة قصيرة ([scheduleSyncSoon]): سحب ثم رفع.
/// - الأجهزة الأخرى تستورد عبر Realtime على `app_snapshots` ثم يزداد [remoteImportGeneration].
///
/// سياسة الدمج المحلي: الأحدث يفوز؛ السحابة تحمل «آخر رفع ناجح».
class CloudSyncService {
  CloudSyncService._() {
    DeltaSyncService.instance
      ..database = (() => _dbHelper.database)
      ..deviceId = LicenseService.instance.getDeviceId
      ..apply = applyCapturedChanges
      ..onSnapshotRequired = () async {
        final user = Supabase.instance.client.auth.currentUser;
        if (user == null) return;
        await _pullLatestSnapshot(userId: user.id, forceImport: true);
      };
  }
  static final CloudSyncService instance = CloudSyncService._();

  static const _snapshotsTable = 'app_snapshots';
  static const _snapshotChunksTable = 'app_snapshot_chunks';
  static const _devicesTable = 'account_devices';
  static const _snapshotSchemaVersion = 3;
  static const _chunkThresholdChars = 350000; // ~350KB base64 text
  static const _chunkSizeBytesV2 = 135000; // ~180KB بعد base64 لكل chunk

  static const _prefPendingIdempotencyKeyPrefix =
      'sync.pending_idempotency_key.';
  static const _prefLastRemoteContentVersionPrefix =
      'sync.last_remote_content_version.';

  final DatabaseHelper _dbHelper = DatabaseHelper();
  final ValueNotifier<DateTime?> lastSyncAt = ValueNotifier<DateTime?>(null);
  final ValueNotifier<String?> lastError = ValueNotifier<String?>(null);

  /// يزداد بعد كل استيراد ناجح من السحابة (Realtime أو سحب يدوي) لتحديث لوحة الرئيسية والمزودات.
  final ValueNotifier<int> remoteImportGeneration = ValueNotifier<int>(0);
  final ValueNotifier<List<AccountDevice>> devices =
      ValueNotifier<List<AccountDevice>>(const []);

  /// يُعرَّف من [main] لتجنّب استيراد دائري مع [AuthProvider].
  Future<void> Function()? onRemoteDeviceRevoked;

  /// Step 22: يُستدعى عندما يحدّث الخادم صفّ tenant_access لهذا الـ tenant
  /// إلى حالة موقفة (kill_switch=true / revoked / suspended). يُعدّ من main
  /// لتنفيذ logout + شاشة "تم إيقاف الحساب" بدون استيراد دائري مع AuthProvider.
  Future<void> Function()? onTenantRevoked;

  Timer? _syncTimer;
  Timer? _syncDebounce;
  Timer? _realtimePullDebounce;
  Timer? _deltaDebounceTimer;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySubscription;
  ConnectivityResumeScheduler? _connectivityResumeScheduler;
  RealtimeChannel? _snapshotChannel;
  RealtimeChannel? _devicesAccessChannel;
  RealtimeChannel? _syncNotificationsChannel;
  RealtimeChannel? _tenantAccessChannel;
  final List<Map<String, dynamic>> _pendingDeltas = [];
  String? _activeSnapshotUserId;
  String? _activeDeltaUserId;
  String? _activeTenantAccessUserId;
  String? _bootstrappedUserId;

  /// هل اكتمل bootstrap للمستخدم الحالي وسُحبت بيانات خلال [maxAge]؟
  bool hasFreshCloudPull({Duration maxAge = const Duration(seconds: 45)}) {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null || _bootstrappedUserId != user.id) return false;
    final last = lastSyncAt.value;
    if (last == null) return false;
    return DateTime.now().difference(last) <= maxAge;
  }

  /// هل جسر المزامنة (Realtime + مؤقتات) نشط للمستخدم الحالي؟
  bool get isCloudBridgeActive {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return false;
    return _bootstrappedUserId == user.id && _connectivitySubscription != null;
  }

  /// نبضة خفيفة: تجديد JWT + تسجيل الجهاز على السيرفر (last_seen_at).
  /// تُستدعى دورياً من [CloudSessionResumeBridge] — لا تسحب لقطة كاملة.
  Future<bool> cloudSessionHeartbeat() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return false;

    try {
      await ensureFreshSession();
    } on SessionExpiredException {
      return false;
    } catch (e) {
      AppLogger.warn('CloudSync', 'heartbeat ensureFreshSession: $e');
      final session = Supabase.instance.client.auth.currentSession;
      if (session == null || session.isExpired) return false;
    }

    try {
      if (!isCloudBridgeActive) {
        final bootstrap = await bootstrapForSignedInUser();
        if (bootstrap == CloudBootstrapResult.deviceRevoked) return false;
      } else {
        final access = await registerCurrentDevice();
        if (access == DeviceAccessResult.revoked) return false;
        await refreshDevices();
      }
      lastSyncAt.value = DateTime.now();
      _clearStaleNetworkErrorIfAny();
      return true;
    } catch (e) {
      AppLogger.warn('CloudSync', 'heartbeat register device: $e');
      return false;
    }
  }

  bool _preflightInProgress = false;
  DateTime? _lastSuccessfulPreflightAt;

  // فحوص الوصول لا تتكرر مع كل رفع: الفصل وإيقاف الحساب يصلان فوراً عبر
  // قناتي Realtime الخاصتين بهما، فهذه الفحوص شبكة أمان فقط.
  static const Duration _licenseCheckEvery = Duration(hours: 1);
  static const Duration _deviceCheckEvery = Duration(minutes: 15);
  static const Duration _remoteConfigCheckEvery = Duration(minutes: 15);
  String? _accessChecksUserId;
  DateTime? _lastDeviceAccessOkAt;
  DateTime? _lastRemoteConfigAt;

  /// يصفّر مواعيد الفحوص عند تغيّر الحساب، فيُفحص الحساب الجديد فوراً.
  void _resetAccessChecksIfUserChanged(String userId) {
    if (_accessChecksUserId == userId) return;
    _accessChecksUserId = userId;
    _lastSuccessfulPreflightAt = null;
    _lastDeviceAccessOkAt = null;
    _lastRemoteConfigAt = null;
  }

  @visibleForTesting
  static bool isAccessCheckDue(
    DateTime? lastOk,
    Duration every, {
    DateTime? now,
  }) {
    if (lastOk == null) return true;
    final elapsed = (now ?? DateTime.now()).difference(lastOk);
    // ساعة الجهاز رجعت للخلف: نفحص بدل أن نثق بالمؤقت.
    return elapsed.isNegative || elapsed >= every;
  }

  final Map<String, String> _lastRealtimeStatusLog = {};
  final Map<String, DateTime> _lastRealtimeErrorLogAt = {};

  // أسماء قنوات Realtime — تُستخدم لتمييز كل قناة في AppLogger وفي watchdog.
  static const String _kSnapshotsLabel = 'Realtime Snapshots';
  static const String _kSyncNotificationsLabel = 'Realtime Sync Notifications';
  static const String _kDeviceAccessLabel = 'Realtime Device Access';
  static const String _kTenantAccessLabel = 'Realtime Tenant Access';

  /// حارس قنوات Realtime: يفحص صحة كل قناة كل 20 ثانية ويُعيد الاتصال
  /// بـ exponential backoff (5s → 10s → 20s → 40s → 60s cap).
  /// مكشوف للاختبار حتى يمكن استبداله بنسخة بـ clock/timer مزيّفَين.
  @visibleForTesting
  RealtimeWatchdog realtimeWatchdog = RealtimeWatchdog();

  /// للاختبارات فقط — يستبدل [Connectivity().onConnectivityChanged].
  @visibleForTesting
  Stream<List<ConnectivityResult>>? connectivityStreamOverrideForTesting;

  /// للاختبارات فقط — يمنع [scheduleUserDirectoryPushSoon] من استدعاء Supabase.
  @visibleForTesting
  bool suppressUserDirectoryPushSoonForTesting = false;

  /// للاختبارات فقط — يمنع [scheduleSyncSoon] من استدعاء Supabase بعد كتابة SQLite.
  @visibleForTesting
  bool suppressScheduleSyncSoonForTesting = false;

  /// للاختبارات فقط — يستبدل استدعاء `rpc_push_snapshot`.
  @visibleForTesting
  Future<Map<String, dynamic>> Function({
    required int expectedVersion,
    required Map<String, dynamic> payload,
    required int schemaVersion,
    required String deviceLabel,
    required String idempotencyKey,
    String? uploadId,
  })?
  pushSnapshotRpcOverrideForTesting;

  /// للاختبارات فقط — حد التجزئة. اختبارات اللقطات الحقيقية الكبيرة ترفعها
  /// كاملة إلى الخادم الوهمي، لأن رفع الأجزاء يذهب إلى Supabase مباشرة.
  @visibleForTesting
  int? chunkThresholdCharsOverrideForTesting;

  /// للاختبارات فقط — يستبدل فحص «السحابة غنية» (مسار قديم؛ يُفضَّل [remoteBusinessGuardInfoForTesting]).
  @visibleForTesting
  Future<bool> Function(String userId)?
  remoteSnapshotHasNonEmptyOverrideForTesting;

  /// للاختبارات فقط — يستبدل معلومات حارس بيانات العمل (أعداد/مجزّأ).
  @visibleForTesting
  Future<({bool chunked, Map<String, int> counts})> Function(String userId)?
  remoteBusinessGuardInfoForTesting;

  /// للاختبارات فقط — يستبدل سحب اللقطة أثناء حلقة التعارض.
  @visibleForTesting
  Future<void> Function({required String userId, bool forceImport})?
  conflictPullOverrideForTesting;

  /// للاختبارات فقط — يستبدل نتيجة «القاعدة المحلية فارغة» (مسار قديم).
  @visibleForTesting
  Future<bool> Function()? localDbHasNoSyncDataOverrideForTesting;

  /// للاختبارات فقط — قاعدة بيانات بديلة لمسار الرفع/إعادة التطبيق.
  @visibleForTesting
  Future<Database> Function()? databaseProviderForTesting;

  Future<void> _syncLock = Future<void>.value();

  String _prefsKeyHydrated(String userId) => snapshotHydratedPrefsKey(userId);

  @visibleForTesting
  Future<bool> isDeviceHydratedForTesting(String userId) =>
      _isDeviceHydrated(userId);

  @visibleForTesting
  Future<void> setDeviceHydratedForTesting(String userId, bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefsKeyHydrated(userId), value);
  }

  /// للاختبارات: بوابة الترطيب + حارس بيانات العمل دون رفع فعلي.
  @visibleForTesting
  Future<bool> evaluatePushGuardsForTesting({
    required String userId,
    required Map<String, int> localBusinessCounts,
  }) async {
    if (!await _isDeviceHydrated(userId)) {
      lastError.value = kHydrationIncompleteAr;
      return false;
    }
    try {
      final remoteInfo = await _remoteBusinessGuardInfo(userId);
      if (shouldBlockBusinessEmptyLocalOverRichRemote(
        localCounts: localBusinessCounts,
        remoteCounts: remoteInfo.counts,
        remoteChunked: remoteInfo.chunked,
      )) {
        lastError.value = kBusinessDataPushBlockedAr;
        return false;
      }
    } catch (e) {
      lastError.value =
          'تعذر التحقق من لقطة السحابة قبل الرفع (حماية من استبدال البيانات): $e';
      return false;
    }
    lastError.value = null;
    return true;
  }

  Future<void> _markDeviceHydrated(String userId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefsKeyHydrated(userId), true);
  }

  Future<bool> _isDeviceHydrated(String userId) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_prefsKeyHydrated(userId)) ?? false;
  }

  void _logRealtimeStatus(String label, Object status, [Object? error]) {
    if (!kDebugMode) return;
    final statusText = status.toString();
    if (_lastRealtimeStatusLog[label] != statusText) {
      _lastRealtimeStatusLog[label] = statusText;
      AppLogger.info('CloudSync', '[$label] الحالة: $statusText');
    }
    if (error == null) return;

    final now = DateTime.now();
    final last = _lastRealtimeErrorLogAt[label];
    if (last != null && now.difference(last) < const Duration(seconds: 30)) {
      return;
    }
    _lastRealtimeErrorLogAt[label] = now;
    AppLogger.warn(
      'CloudSync',
      '[$label] انقطاع Realtime مؤقت، وسيعيد Supabase الاشتراك: $error',
    );
  }

  void _logRealtimeEvent(String label, String event, {String? detail}) {
    // كل حدث Realtime يُعتبر دليلاً على أن القناة حيّة → نُحدّث watchdog حتى
    // في الإصدار النهائي (بدون لوغ).
    realtimeWatchdog.markEvent(label);
    if (!kDebugMode) return;
    final suffix = detail == null || detail.isEmpty ? '' : ' — $detail';
    AppLogger.info('CloudSync', '[$label] $event$suffix');
  }

  /// يدمج لوغ الحالة مع watchdog: SUBSCRIBED ⇒ markHealthy، channelError /
  /// closed / timedOut ⇒ markError. هذا هو نقطة الدخول الوحيدة لحالات
  /// subscribe من قنوات Realtime.
  void _handleRealtimeStatus(
    String label,
    RealtimeSubscribeStatus status, [
    Object? error,
  ]) {
    _logRealtimeStatus(label, status, error);
    switch (status) {
      case RealtimeSubscribeStatus.subscribed:
        realtimeWatchdog.markHealthy(label);
        break;
      case RealtimeSubscribeStatus.channelError:
      case RealtimeSubscribeStatus.closed:
      case RealtimeSubscribeStatus.timedOut:
        realtimeWatchdog.markError(label);
        break;
    }
  }

  Future<T> _runSyncExclusive<T>(Future<T> Function() op) {
    final next = Completer<T>();
    _syncLock = _syncLock.then((_) async {
      try {
        next.complete(await op());
      } catch (e, st) {
        next.completeError(e, st);
      }
    });
    return next.future;
  }

  /// يُرجع [CloudBootstrapResult.deviceRevoked] إذا كان هذا الجهاز **مفصولًا**.
  Future<CloudBootstrapResult> bootstrapForSignedInUser() async {
    final client = Supabase.instance.client;
    final user = client.auth.currentUser;
    if (user == null) return CloudBootstrapResult.ok;

    try {
      await ensureFreshSession();
    } on SessionExpiredException catch (e) {
      lastError.value = e.message;
      AppLogger.warn('CloudSync', 'bootstrap: ${e.message}');
      return CloudBootstrapResult.ok;
    } catch (e) {
      AppLogger.warn('CloudSync', 'bootstrap ensureFreshSession: $e');
    }

    if (_bootstrappedUserId == user.id &&
        _snapshotChannel != null &&
        _connectivitySubscription != null) {
      try {
        final access = await registerCurrentDevice();
        if (access == DeviceAccessResult.revoked) {
          return CloudBootstrapResult.deviceRevoked;
        }
        await refreshDevices();
      } catch (e) {
        AppLogger.warn('CloudSync', 'bootstrap heartbeat failed: $e');
      }
      return CloudBootstrapResult.ok;
    }

    try {
      // لا upsert جزئي على profiles — قد يصفّر trial_started_at ويعيد العدّ 15 يوماً كل مرة.
      final existingProfile = await client
          .from('profiles')
          .select('id')
          .eq('id', user.id)
          .maybeSingle();
      if (existingProfile == null) {
        await client.from('profiles').insert({
          'id': user.id,
          'email': user.email,
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        });
      } else {
        await client
            .from('profiles')
            .update({
              'email': user.email,
              'updated_at': DateTime.now().toUtc().toIso8601String(),
            })
            .eq('id', user.id);
      }
      final DeviceAccessResult access;
      try {
        access = await registerCurrentDevice();
      } on DeviceLimitReachedException {
        lastError.value =
            'تم الوصول إلى الحد الأقصى للأجهزة في الحساب. افصل جهازاً أو قم بترقية الخطة.';
        // يُكمّل enforcePlanDeviceLimit لاحقاً — لا نكسر bootstrap صامتاً.
        return CloudBootstrapResult.ok;
      }
      if (access == DeviceAccessResult.revoked) {
        return CloudBootstrapResult.deviceRevoked;
      }
      await refreshDevices();
      await _attachSnapshotRealtime();
      await _attachDeviceAccessRealtime();
      await _attachTenantAccessRealtime();
      await _attachSyncNotificationsRealtime();
      realtimeWatchdog.start();
      _startConnectivityListener();
      _startAutoSyncTimer();
      lastError.value = null;
      lastSyncAt.value = DateTime.now();
      _bootstrappedUserId = user.id;
      return CloudBootstrapResult.ok;
    } catch (e) {
      // لا نكسر تسجيل الدخول إذا جدول profiles غير جاهز بعد.
      lastError.value = humanizeCloudSyncError(e);
      return CloudBootstrapResult.ok;
    }
  }

  /// يزيل مفاتيح المزامنة من [SharedPreferences] بعد تبديل الحساب أو مسح القاعدة.
  Future<void> clearSyncPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    final keys = prefs.getKeys().where((k) => k.startsWith('sync.')).toList();
    for (final k in keys) {
      await prefs.remove(k);
    }
  }

  Future<void> stopForSignOut() async {
    _syncTimer?.cancel();
    _syncTimer = null;
    _syncDebounce?.cancel();
    _syncDebounce = null;
    _deltaDebounceTimer?.cancel();
    _deltaDebounceTimer = null;
    _realtimePullDebounce?.cancel();
    _realtimePullDebounce = null;
    _pendingDeltas.clear();
    devices.value = const [];

    _stopConnectivityListener();

    // أوقف watchdog أولاً لمنع جدولة إعادة اتصال على قنوات بصدد الإغلاق.
    realtimeWatchdog.stop();
    realtimeWatchdog.unregister(_kSnapshotsLabel);
    realtimeWatchdog.unregister(_kDeviceAccessLabel);
    realtimeWatchdog.unregister(_kTenantAccessLabel);
    realtimeWatchdog.unregister(_kSyncNotificationsLabel);

    _activeSnapshotUserId = null;
    _activeDeltaUserId = null;
    _activeTenantAccessUserId = null;
    _bootstrappedUserId = null;

    final channel = _snapshotChannel;
    _snapshotChannel = null;
    if (channel != null) {
      try {
        await Supabase.instance.client.removeChannel(channel);
      } catch (e) {
        AppLogger.warn('CloudSync', 'remove snapshot channel failed: $e');
      }
    }

    final devCh = _devicesAccessChannel;
    _devicesAccessChannel = null;
    if (devCh != null) {
      try {
        await Supabase.instance.client.removeChannel(devCh);
      } catch (e) {
        AppLogger.warn('CloudSync', 'remove device channel failed: $e');
      }
    }

    final syncNotifCh = _syncNotificationsChannel;
    _syncNotificationsChannel = null;
    if (syncNotifCh != null) {
      try {
        await Supabase.instance.client.removeChannel(syncNotifCh);
      } catch (e) {
        AppLogger.warn(
          'CloudSync',
          'remove sync notification channel failed: $e',
        );
      }
    }

    final tenantCh = _tenantAccessChannel;
    _tenantAccessChannel = null;
    if (tenantCh != null) {
      try {
        await Supabase.instance.client.removeChannel(tenantCh);
      } catch (e) {
        AppLogger.warn('CloudSync', 'remove tenant channel failed: $e');
      }
    }
  }

  Future<String?> enforcePlanDeviceLimit({required int maxDevices}) async {
    try {
      // مصدر الحقيقة: السيرفر فقط (لا حساب محلي).
      // maxDevices القادم من الخطة يُستخدم كعرض UI فقط، لا كقرار.
      try {
        await _registerCurrentDeviceViaServerLimit();
      } on DeviceLimitReachedException {
        return 'تم الوصول إلى الحد الأقصى للأجهزة في خطتك. افصل جهازاً من الحساب أو قم بترقية الخطة.';
      } on WebDeviceRateLimitException {
        return 'تم تسجيل جهاز متصفح جديد مؤخراً. انتظر 24 ساعة أو اطلب من الدعم إعادة تفعيل جهاز ويب، أو استخدم جهازاً سبق تسجيله.';
      }

      final access = await registerCurrentDevice();
      if (access == DeviceAccessResult.revoked) {
        return 'تم إزالة هذا الجهاز من الحساب. اطلب السماح بالعودة من جهاز نشط في الإعدادات.';
      }
      // Fetch server over-limit status (if RPC exists). If missing, do not block.
      final status = await _tryFetchDeviceLimitStatusFromServer();
      if (status == null) return null;
      if (!status.isOverLimit) return null;
      final maxLabel = status.maxDevices == 0
          ? 'غير محدد'
          : '${status.maxDevices}';
      return 'عدد الأجهزة النشطة على الحساب تجاوز الحد (${status.activeDevices}/$maxLabel). افصل جهازاً غير مستخدم أو قم بترقية الخطة.';
    } on PostgrestException catch (e) {
      if (_isMissingAccountDevicesTable(e)) {
        // لا نمنع الدخول إذا جدول الأجهزة لم يُنشأ بعد في السحابة.
        return null;
      }
      rethrow;
    } catch (e) {
      AppLogger.warn(
        'CloudSync',
        'device limit check skipped due to error: $e',
      );
      // أخطاء الشبكة: لا نكسر الدخول هنا؛ سيظهر وضع مقيّد/رسالة حسب كاش السيرفر في LicenseService.
      return null;
    }
  }

  Future<void> _registerCurrentDeviceViaServerLimit() async {
    final client = Supabase.instance.client;
    final user = client.auth.currentUser;
    if (user == null) return;
    final deviceId = await LicenseService.instance.getDeviceId();
    final deviceName = await LicenseService.instance.getDeviceName();
    final platform = kIsWeb ? 'web' : defaultTargetPlatform.name;
    try {
      await client.rpc(
        'app_register_device',
        params: {
          'p_device_id': deviceId,
          'p_device_name': deviceName,
          'p_platform': platform,
        },
      );
    } on PostgrestException catch (e) {
      final m = e.message.toUpperCase();
      if (m.contains('DEVICE_LIMIT_REACHED')) {
        throw const DeviceLimitReachedException();
      }
      if (m.contains('WEB_DEVICE_RATE_LIMIT')) {
        throw const WebDeviceRateLimitException();
      }
      // إذا الدالة غير موجودة بعد، لا نكسر الدخول.
      if (m.contains('APP_REGISTER_DEVICE') &&
          (m.contains('COULD NOT FIND') || m.contains('FUNCTION'))) {
        return;
      }
      rethrow;
    }
  }

  Future<({bool isOverLimit, int activeDevices, int maxDevices})?>
  _tryFetchDeviceLimitStatusFromServer() async {
    final client = Supabase.instance.client;
    final user = client.auth.currentUser;
    if (user == null) return null;
    try {
      final res = await client.rpc('app_device_limit_status');
      if (res is List && res.isNotEmpty && res.first is Map) {
        final m = Map<String, dynamic>.from(res.first as Map);
        final over = m['is_over_limit'] == true;
        final active = (m['active_devices'] as num?)?.toInt() ?? 0;
        final max = (m['max_devices'] as num?)?.toInt() ?? 0;
        return (isOverLimit: over, activeDevices: active, maxDevices: max);
      }
      if (res is Map) {
        final m = Map<String, dynamic>.from(res);
        final over = m['is_over_limit'] == true;
        final active = (m['active_devices'] as num?)?.toInt() ?? 0;
        final max = (m['max_devices'] as num?)?.toInt() ?? 0;
        return (isOverLimit: over, activeDevices: active, maxDevices: max);
      }
    } on PostgrestException catch (e) {
      final m = e.message.toUpperCase();
      if (m.contains('APP_DEVICE_LIMIT_STATUS') &&
          (m.contains('COULD NOT FIND') || m.contains('FUNCTION'))) {
        return null;
      }
      return null;
    } catch (e) {
      AppLogger.warn('CloudSync', 'device limit status RPC failed: $e');
      return null;
    }
    return null;
  }

  /// إذا كانت **كل** أجهزة الحساب `revoked` (لا يوجد نشط للموافقة)،
  /// يُفعّل هذا الجهاز تلقائياً ضمن حد الخطة — يفكّ تعلّق «الخروج النهائي» من كل الأجهزة.
  Future<bool> tryRecoverOrphanRevokedDevice({
    required String userId,
    required String deviceId,
  }) async {
    if (deviceId.trim().isEmpty) return false;
    final client = Supabase.instance.client;
    try {
      final rows = await client
          .from(_devicesTable)
          .select('access_status')
          .eq('user_id', userId);
      var activeCount = 0;
      for (final row in rows) {
        if (row is! Map) continue;
        final status = (row['access_status'] ?? 'active')
            .toString()
            .toLowerCase();
        if (status != 'revoked') activeCount++;
      }
      if (activeCount > 0) return false;

      final err = await approveDeviceAccess(deviceId);
      if (err != null) {
        AppLogger.warn('CloudSync', 'orphan device self-recovery failed: $err');
        return false;
      }
      _auditSyncOperation(
        eventType: 'device_orphan_self_recovery',
        details: {'device_id': deviceId, 'reason': 'all_devices_revoked'},
      );
      AppLogger.info(
        'CloudSync',
        'orphan device self-recovery succeeded for $deviceId',
      );
      return true;
    } catch (e) {
      AppLogger.warn('CloudSync', 'orphan device self-recovery error: $e');
      return false;
    }
  }

  Future<DeviceAccessResult> _resolveRevokedRegistration({
    required String userId,
    required String deviceId,
  }) async {
    final recovered = await tryRecoverOrphanRevokedDevice(
      userId: userId,
      deviceId: deviceId,
    );
    return recovered ? DeviceAccessResult.ok : DeviceAccessResult.revoked;
  }

  Future<DeviceAccessResult> registerCurrentDevice() async {
    final client = Supabase.instance.client;
    final user = client.auth.currentUser;
    if (user == null) return DeviceAccessResult.ok;
    final deviceId = await LicenseService.instance.getDeviceId();
    final deviceName = await LicenseService.instance.getDeviceName();
    final now = DateTime.now().toUtc().toIso8601String();
    final platform = kIsWeb ? 'web' : defaultTargetPlatform.name;

    // لا استعلام قبل التسجيل: app_register_device تُرجع حالة الجهاز، وتعيد
    // تفعيل الجهاز المفصول إن كان في الحد مكان، والمفصول بلا مكان يمر على
    // _resolveRevokedRegistration. طلب واحد بدل طلبين.
    try {
      // Prefer server-side enforcement if RPC exists.
      try {
        final res = await client.rpc(
          'app_register_device',
          params: {
            'p_device_id': deviceId,
            'p_device_name': deviceName,
            'p_platform': platform,
          },
        );
        // If revoked: treat as revoked.
        String access = 'active';
        if (res is List && res.isNotEmpty && res.first is Map) {
          final m = Map<String, dynamic>.from(res.first as Map);
          access = (m['access_status'] ?? 'active').toString();
        } else if (res is Map) {
          final m = Map<String, dynamic>.from(res);
          access = (m['access_status'] ?? 'active').toString();
        }
        if (access.toLowerCase() == 'revoked') {
          return _resolveRevokedRegistration(
            userId: user.id,
            deviceId: deviceId,
          );
        }
        // مرة واحدة عند تغيّر النسخة: لمعرفة الأجهزة التي لم تحدَّث بعد.
        unawaited(
          DeviceVersionReporter.instance.reportIfNeeded(
            userId: user.id,
            deviceId: deviceId,
          ),
        );
        return DeviceAccessResult.ok;
      } on PostgrestException catch (e) {
        final m = e.message.toUpperCase();
        if (m.contains('DEVICE_LIMIT_REACHED')) {
          // لا نسجل الجهاز؛ اعتبره مرفوضاً وسيُعالج عبر enforcePlanDeviceLimit/البانر.
          throw const DeviceLimitReachedException();
        }
        // RPC missing: fallback to legacy upsert below.
        if (m.contains('APP_REGISTER_DEVICE') &&
            (m.contains('COULD NOT FIND') || m.contains('FUNCTION'))) {
          // continue fallback
        } else {
          rethrow;
        }
      } catch (e) {
        AppLogger.warn('CloudSync', 'register device RPC fallback failed: $e');
        // أي خطأ غير Postgrest (شبكة/timeout): لا fallback صامت.
        rethrow;
      }

      Map<String, dynamic>? existing;
      try {
        existing = await client
            .from(_devicesTable)
            .select('access_status')
            .eq('user_id', user.id)
            .eq('device_id', deviceId)
            .maybeSingle();
      } on PostgrestException catch (e) {
        if (_isMissingAccessStatusColumn(e)) {
          existing = null;
        } else {
          rethrow;
        }
      }
      final status = (existing?['access_status'] ?? 'active').toString();
      if (status.toLowerCase() == 'revoked') {
        return _resolveRevokedRegistration(userId: user.id, deviceId: deviceId);
      }
      try {
        await client.from(_devicesTable).upsert({
          'user_id': user.id,
          'device_id': deviceId,
          'device_name': deviceName,
          'platform': defaultTargetPlatform.name,
          'last_seen_at': now,
          'created_at': now,
          'access_status': 'active',
        }, onConflict: 'user_id,device_id');
      } on PostgrestException catch (e) {
        if (_isMissingAccessStatusColumn(e)) {
          await client.from(_devicesTable).upsert({
            'user_id': user.id,
            'device_id': deviceId,
            'device_name': deviceName,
            'platform': defaultTargetPlatform.name,
            'last_seen_at': now,
            'created_at': now,
          }, onConflict: 'user_id,device_id');
        } else {
          rethrow;
        }
      }
    } on PostgrestException catch (e) {
      if (_isMissingAccountDevicesTable(e)) return DeviceAccessResult.ok;
      rethrow;
    }
    return DeviceAccessResult.ok;
  }

  String _normDedupeKeyPart(String? raw) {
    var s = (raw ?? '').trim().toLowerCase();
    s = s.replaceAll(RegExp(r'\s+'), ' ');
    return s;
  }

  String _deviceDedupeKey(AccountDevice d) =>
      '${_normDedupeKeyPart(d.deviceName)}|${_normDedupeKeyPart(d.platform)}';

  bool _isLikelyUuidV4(String id) {
    final t = id.trim();
    return RegExp(
      r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
      caseSensitive: false,
    ).hasMatch(t);
  }

  AccountDevice _newestByLastSeen(List<AccountDevice> g) {
    return g.reduce((a, b) {
      final at = a.lastSeenAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      final bt = b.lastSeenAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      return bt.isAfter(at) ? b : a;
    });
  }

  /// يزيل التكرار الناتج عن legacy_id + uuid لنفس الجهاز (نفس الاسم والمنصة).
  /// لا يدمج مجموعات «كلها UUID» لأنها قد تمثّل أجهزة مختلفة بنفس الطراز.
  AccountDevice? _pickDedupeKeeper(List<AccountDevice> g, String currentId) {
    if (g.length < 2) return null;

    final byCurrent = g.where((d) => d.deviceId == currentId);
    if (byCurrent.isNotEmpty) return byCurrent.first;

    final uuids = g.where((d) => _isLikelyUuidV4(d.deviceId)).toList();
    final nonUuids = g.where((d) => !_isLikelyUuidV4(d.deviceId)).toList();

    if (uuids.isNotEmpty && nonUuids.isNotEmpty) {
      return _newestByLastSeen(uuids);
    }

    if (uuids.length == g.length) {
      final byCurrent = g.where((d) => d.deviceId == currentId).toList();
      if (byCurrent.isNotEmpty) return byCurrent.first;
      final active = g.where((d) => !d.isRevoked).toList();
      if (active.isNotEmpty) return _newestByLastSeen(active);
      return null;
    }

    return _newestByLastSeen(g);
  }

  /// يحذف سجلات «مفصول» مكررة لنفس الطراز عندما يعود الجهاز الحالي نشطاً.
  Future<bool> _pruneRevokedHandsetDuplicatesOnServer(
    String userId,
    List<AccountDevice> list,
  ) async {
    final currentId = (await LicenseService.instance.getDeviceId()).trim();
    if (currentId.isEmpty) return false;

    final current = list.where((d) => d.deviceId == currentId).firstOrNull;
    if (current == null || current.isRevoked) return false;

    final key = _deviceDedupeKey(current);
    final dupes = list
        .where(
          (d) =>
              d.deviceId != currentId &&
              d.isRevoked &&
              _deviceDedupeKey(d) == key,
        )
        .toList();
    if (dupes.isEmpty) return false;

    var changed = false;
    for (final d in dupes) {
      try {
        await _deleteDeviceRow(userId, d.deviceId);
        changed = true;
      } catch (e) {
        AppLogger.warn(
          'CloudSync',
          'prune revoked handset duplicate failed: $e',
        );
      }
    }
    return changed;
  }

  Future<void> _deleteDeviceRow(String userId, String deviceId) async {
    if (deviceId.isEmpty) return;
    final client = Supabase.instance.client;
    try {
      await client
          .from(_devicesTable)
          .delete()
          .eq('user_id', userId)
          .eq('device_id', deviceId);
    } on PostgrestException catch (e) {
      if (_isMissingAccountDevicesTable(e)) return;
      rethrow;
    }
  }

  Future<void> _revokeDeviceRow(String userId, String deviceId) async {
    if (deviceId.isEmpty) return;
    final client = Supabase.instance.client;
    try {
      await client
          .from(_devicesTable)
          .update({'access_status': 'revoked'})
          .eq('user_id', userId)
          .eq('device_id', deviceId);
    } on PostgrestException catch (e) {
      if (_isMissingAccountDevicesTable(e)) {
        rethrow;
      }
      if (_isMissingAccessStatusColumn(e)) {
        await client
            .from(_devicesTable)
            .delete()
            .eq('user_id', userId)
            .eq('device_id', deviceId);
      } else {
        rethrow;
      }
    }
  }

  Future<bool> _dedupeActiveDuplicateDevicesOnServer(
    String userId,
    List<AccountDevice> list,
  ) async {
    final active = list
        .where((d) => !d.isRevoked && d.deviceId.trim().isNotEmpty)
        .toList();
    if (active.length < 2) return false;

    final currentId = (await LicenseService.instance.getDeviceId()).trim();
    final byKey = <String, List<AccountDevice>>{};
    for (final d in active) {
      final key = _deviceDedupeKey(d);
      (byKey[key] ??= []).add(d);
    }

    var anyChange = false;
    for (final g in byKey.values) {
      if (g.length < 2) continue;
      if (g.map((e) => e.deviceId).toSet().length < 2) continue;

      final keeper = _pickDedupeKeeper(g, currentId);
      if (keeper == null) continue;

      for (final d in g) {
        if (d.deviceId == keeper.deviceId) continue;
        try {
          await _revokeDeviceRow(userId, d.deviceId);
          anyChange = true;
        } catch (e) {
          AppLogger.warn(
            'CloudSync',
            'dedupe duplicate device revoke failed: $e',
          );
          // لا نكسر تحميل القائمة بسبب تعارض شبكة/سباق؛ المحاولة التالية تكمّل.
        }
      }
    }
    return anyChange;
  }

  Future<List<AccountDevice>> refreshDevices({
    bool applyServerDedupe = true,
  }) async {
    final client = Supabase.instance.client;
    final user = client.auth.currentUser;
    if (user == null) {
      devices.value = const [];
      return const [];
    }
    List<dynamic> rows = const [];
    try {
      rows = await client
          .from(_devicesTable)
          .select('*')
          .eq('user_id', user.id)
          .order('last_seen_at', ascending: false);
    } on PostgrestException catch (e) {
      if (_isMissingAccountDevicesTable(e)) {
        devices.value = const [];
        return const [];
      }
      rethrow;
    }
    final list = rows
        .whereType<Map<String, dynamic>>()
        .map(AccountDevice.fromMap)
        .toList();
    devices.value = list;
    final activeCount = list.where((d) => !d.isRevoked).length;
    LicenseService.instance.publishActiveDeviceCount(activeCount);
    _clearStaleNetworkErrorIfAny();

    if (applyServerDedupe) {
      try {
        var changed = await _dedupeActiveDuplicateDevicesOnServer(
          user.id,
          list,
        );
        changed =
            await _pruneRevokedHandsetDuplicatesOnServer(user.id, list) ||
            changed;
        if (changed) {
          return refreshDevices(applyServerDedupe: false);
        }
      } catch (e) {
        AppLogger.warn('CloudSync', 'server dedupe skipped due to error: $e');
        // اعرض القائمة كما هي؛ التنظيف ليس حرجاً لعرض البيانات.
      }
    }

    return devices.value;
  }

  void _clearStaleNetworkErrorIfAny() {
    if (isCloudSyncNetworkErrorMessage(lastError.value)) {
      lastError.value = null;
    }
  }

  Future<String?> removeDevice(String deviceId) async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return 'المستخدم غير مسجل دخول.';
    final currentDeviceId = await LicenseService.instance.getDeviceId();
    if (deviceId == currentDeviceId) {
      return 'لا يمكن فصل الجهاز الحالي. سجّل الخروج من هذا الجهاز أولاً.';
    }
    try {
      await _revokeDeviceRow(user.id, deviceId);
    } on PostgrestException catch (e) {
      if (_isMissingAccountDevicesTable(e)) {
        return 'جدول الأجهزة غير موجود بعد في Supabase. شغّل SQL أولاً.';
      }
      rethrow;
    }
    await refreshDevices();
    return null;
  }

  /// بعد التحقق من OTP البريدي — يفعّل هذا الجهاز ويفصل الأجهزة الأخرى (صاحب العمل).
  Future<String?> ownerRecoverCurrentDeviceAfterEmailVerified({
    bool revokeOthers = true,
  }) async {
    final client = Supabase.instance.client;
    final user = client.auth.currentUser;
    if (user == null) {
      return 'يجب التحقق من البريد أولاً قبل استعادة الجهاز.';
    }
    final currentDeviceId = (await LicenseService.instance.getDeviceId())
        .trim();
    if (currentDeviceId.isEmpty) {
      return 'تعذّر تحديد معرّف هذا الجهاز.';
    }

    try {
      await client.rpc(
        'app_owner_recover_device',
        params: {
          'p_device_id': currentDeviceId,
          'p_revoke_other_devices': revokeOthers,
        },
      );
      await refreshDevices();
      final access = await registerCurrentDevice();
      if (access == DeviceAccessResult.revoked) {
        return 'تعذّر تفعيل الجهاز بعد الاستعادة. حاول مرة أخرى.';
      }
      unawaited(
        BusinessAuditLogService.instance.record(
          eventType: 'device_owner_email_recovery',
          entityType: 'account_device',
          entityId: currentDeviceId,
          newValueJson: jsonEncode({
            'revokeOthers': revokeOthers,
            'via': 'rpc',
          }),
        ),
      );
      return null;
    } on PostgrestException catch (e) {
      final m = e.message.toUpperCase();
      if (m.contains('APP_OWNER_RECOVER_DEVICE') &&
          (m.contains('COULD NOT FIND') || m.contains('FUNCTION'))) {
        return _ownerRecoverDeviceClientFallback(
          currentDeviceId: currentDeviceId,
          revokeOthers: revokeOthers,
        );
      }
      AppLogger.warn('CloudSync', 'app_owner_recover_device RPC failed: $e');
      return 'تعذّر استعادة الجهاز على السيرفر. تحقق من الاتصال.';
    } catch (e, st) {
      AppLogger.error(
        'CloudSync',
        'ownerRecoverCurrentDeviceAfterEmailVerified failed',
        e,
        st,
      );
      return 'تعذّر استعادة الجهاز. حاول مرة أخرى.';
    }
  }

  Future<String?> _ownerRecoverDeviceClientFallback({
    required String currentDeviceId,
    required bool revokeOthers,
  }) async {
    if (revokeOthers) {
      await refreshDevices();
      for (final d in List<AccountDevice>.from(devices.value)) {
        if (d.deviceId == currentDeviceId || d.isRevoked) continue;
        final err = await removeDevice(d.deviceId);
        if (err != null) return err;
      }
    }
    final approveErr = await approveDeviceAccess(currentDeviceId);
    if (approveErr != null) return approveErr;
    await refreshDevices();
    final access = await registerCurrentDevice();
    if (access == DeviceAccessResult.revoked) {
      return 'تعذّر تفعيل هذا الجهاز. حاول مرة أخرى.';
    }
    unawaited(
      BusinessAuditLogService.instance.record(
        eventType: 'device_owner_email_recovery',
        entityType: 'account_device',
        entityId: currentDeviceId,
        newValueJson: jsonEncode({
          'revokeOthers': revokeOthers,
          'via': 'client_fallback',
        }),
      ),
    );
    return null;
  }

  /// دفع التغييرات المعلّقة ثم فصل هذا الجهاز على السيرفر قبل الخروج النهائي.
  Future<String?> signOutAndRevokeCurrentDevice() async {
    final client = Supabase.instance.client;
    final user = client.auth.currentUser;
    if (user == null) return null;

    try {
      await syncNow(
        forcePush: true,
        forcePull: false,
      ).timeout(const Duration(seconds: 15), onTimeout: () {});
    } catch (e) {
      AppLogger.warn('CloudSync', 'pre-signout sync failed: $e');
    }

    final deviceId = (await LicenseService.instance.getDeviceId()).trim();
    if (deviceId.isEmpty) return null;

    try {
      await _revokeDeviceRow(user.id, deviceId);
      unawaited(
        BusinessAuditLogService.instance.record(
          eventType: 'device_revoked_on_signout',
          entityType: 'account_device',
          entityId: deviceId,
          newValueJson: jsonEncode({'platform': defaultTargetPlatform.name}),
        ),
      );
    } on PostgrestException catch (e) {
      if (_isMissingAccountDevicesTable(e)) return null;
      return 'تعذر تحديث حالة الجهاز على السيرفر. تحقق من الاتصال وحاول مجدداً.';
    } catch (e) {
      AppLogger.warn('CloudSync', 'revoke current device failed: $e');
      return 'تعذر الاتصال بالسيرفر لإكمال الخروج.';
    }
    return null;
  }

  /// يعيد تفعيل جهاز كان مفصولاً — من جهاز آخر نشط.
  Future<String?> approveDeviceAccess(String deviceId) async {
    final client = Supabase.instance.client;
    final user = client.auth.currentUser;
    if (user == null) return 'المستخدم غير مسجل دخول.';
    try {
      await client
          .from(_devicesTable)
          .update({'access_status': 'active'})
          .eq('user_id', user.id)
          .eq('device_id', deviceId);
    } on PostgrestException catch (e) {
      if (_isMissingAccountDevicesTable(e)) {
        return 'جدول الأجهزة غير جاهز.';
      }
      if (_isMissingAccessStatusColumn(e)) {
        return 'شغّل ملف SQL لإضافة عمود access_status أولاً.';
      }
      rethrow;
    }
    await refreshDevices();
    return null;
  }

  bool _isMissingAccountDevicesTable(PostgrestException e) {
    final m = e.message.toLowerCase();
    return m.contains('account_devices') &&
        (m.contains('could not find') || m.contains('relation'));
  }

  bool _isMissingAccessStatusColumn(PostgrestException e) {
    final m = e.message.toLowerCase();
    return m.contains('access_status') &&
        (m.contains('could not find') || m.contains('column'));
  }

  bool _isMissingSyncTables(PostgrestException e) {
    final m = e.message.toLowerCase();
    // أخطاء عمود/صلاحية تذكر اسم الجدول لكنها ليست «الجدول غير موجود».
    if (m.contains('permission denied')) return false;
    if (m.contains('column') && m.contains('does not exist')) return false;
    final missingTable =
        m.contains(_snapshotsTable) ||
        m.contains(_snapshotChunksTable) ||
        m.contains('app_snapshots') ||
        m.contains('app_snapshot_chunks');
    final tableNotReady =
        m.contains('could not find') ||
        m.contains('does not exist') ||
        (m.contains('relation') && m.contains('does not exist'));
    return missingTable && tableNotReady;
  }

  void _auditSyncOperation({
    required String eventType,
    required Map<String, dynamic> details,
  }) {
    final uid = Supabase.instance.client.auth.currentUser?.id;
    unawaited(
      BusinessAuditLogService.instance.record(
        eventType: eventType,
        entityType: 'cloud_sync',
        entityId: uid,
        newValueJson: jsonEncode(details),
      ),
    );
  }

  Future<void> syncNow({
    bool forcePull = true,
    bool forcePush = false,
    bool forceImportOnPull = false,
  }) async {
    await _runSyncExclusive(
      () => _syncNowCore(
        forcePull: forcePull,
        forcePush: forcePush,
        forceImportOnPull: forceImportOnPull,
      ),
    );
  }

  /// نتيجة تفصيلية — للمسارات الحرجة بعد مسح SQLite (تسجيل دخول/OTP).
  Future<CloudSyncRunResult> syncNowDetailed({
    bool forcePull = true,
    bool forcePush = false,
    bool forceImportOnPull = false,
  }) {
    return _runSyncExclusive(
      () => _syncNowCore(
        forcePull: forcePull,
        forcePush: forcePush,
        forceImportOnPull: forceImportOnPull,
      ),
    );
  }

  /// هل يوجد صف لقطة سحابية للمستخدم الحالي؟
  Future<bool> hasRemoteSnapshotForCurrentUser() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return false;
    try {
      final rows = await Supabase.instance.client
          .from(_snapshotsTable)
          .select('updated_at')
          .eq('user_id', user.id)
          .limit(1);
      return rows.isNotEmpty;
    } catch (e) {
      AppLogger.warn('CloudSync', 'hasRemoteSnapshot check failed: $e');
      return false;
    }
  }

  Future<CloudSyncRunResult> _syncNowCore({
    bool forcePull = true,
    bool forcePush = false,
    bool forceImportOnPull = false,
  }) async {
    final client = Supabase.instance.client;
    final user = client.auth.currentUser;
    if (user == null) {
      return const CloudSyncRunResult(
        pullStatus: CloudSyncPullStatus.failed,
        errorMessage: 'لا توجد جلسة سحابية نشطة.',
      );
    }

    try {
      await ensureFreshSession();
    } on SessionExpiredException catch (e) {
      lastError.value = e.message;
      return CloudSyncRunResult(
        pullStatus: CloudSyncPullStatus.failed,
        errorMessage: e.message,
      );
    } catch (e) {
      AppLogger.warn('CloudSync', 'sync ensureFreshSession: $e');
      lastError.value = 'تعذّر التحقق من جلسة السحابة.';
      return CloudSyncRunResult(
        pullStatus: CloudSyncPullStatus.failed,
        errorMessage: lastError.value,
      );
    }

    var pullStatus = CloudSyncPullStatus.notAttempted;
    var pullAttempted = false;
    var pushAttempted = false;
    var pushSucceeded = false;
    try {
      _resetAccessChecksIfUserChanged(user.id);
      final licenseDue = isAccessCheckDue(
        _lastSuccessfulPreflightAt,
        _licenseCheckEvery,
      );
      if (licenseDue && !_preflightInProgress) {
        _preflightInProgress = true;
        try {
          await LicenseService.instance.checkLicense(forceRemote: true);
          _lastSuccessfulPreflightAt = DateTime.now();
        } finally {
          _preflightInProgress = false;
        }
      }

      final deadline = DateTime.now().add(const Duration(seconds: 15));
      while (LicenseService.instance.state.status == LicenseStatus.checking) {
        if (DateTime.now().isAfter(deadline)) break;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }

      final lic = LicenseService.instance.state;
      if (!(lic.status == LicenseStatus.active ||
          lic.status == LicenseStatus.trial)) {
        lastError.value = lic.message ?? 'لا يمكن المزامنة بدون ترخيص صالح.';
        return CloudSyncRunResult(
          pullStatus: pullStatus,
          pullAttempted: pullAttempted,
          pushAttempted: pushAttempted,
          pushSucceeded: pushSucceeded,
          errorMessage: lastError.value,
        );
      }

      final AppRemoteConfigData remoteCfg;
      if (isAccessCheckDue(_lastRemoteConfigAt, _remoteConfigCheckEvery)) {
        remoteCfg = await AppRemoteConfigService.instance.refresh(force: true);
        _lastRemoteConfigAt = DateTime.now();
      } else {
        remoteCfg = AppRemoteConfigService.instance.current;
      }
      if (remoteCfg.syncPausedGlobally) {
        lastError.value = remoteCfg.syncPausedMessageAr;
        return CloudSyncRunResult(
          pullStatus: pullStatus,
          pullAttempted: pullAttempted,
          pushAttempted: pushAttempted,
          pushSucceeded: pushSucceeded,
          errorMessage: lastError.value,
        );
      }
      DeviceAccessResult access = DeviceAccessResult.ok;
      try {
        if (isAccessCheckDue(_lastDeviceAccessOkAt, _deviceCheckEvery)) {
          access = await registerCurrentDevice();
          if (access == DeviceAccessResult.ok) {
            _lastDeviceAccessOkAt = DateTime.now();
          }
        }
      } on DeviceLimitReachedException {
        lastError.value =
            'تم الوصول إلى الحد الأقصى للأجهزة في الحساب. افصل جهازاً أو قم بترقية الخطة.';
        return CloudSyncRunResult(
          pullStatus: pullStatus,
          pullAttempted: pullAttempted,
          pushAttempted: pushAttempted,
          pushSucceeded: pushSucceeded,
          errorMessage: lastError.value,
        );
      }
      if (access == DeviceAccessResult.revoked) {
        final kick = onRemoteDeviceRevoked;
        if (kick != null) {
          unawaited(kick());
        } else {
          lastError.value =
              'تم إزالة هذا الجهاز من الحساب. سجّل الخروج ثم اطلب السماح بالعودة من جهاز نشط.';
        }
        return CloudSyncRunResult(
          pullStatus: pullStatus,
          pullAttempted: pullAttempted,
          pushAttempted: pushAttempted,
          pushSucceeded: pushSucceeded,
          errorMessage: lastError.value,
        );
      }
      // جهاز غير مُرطَّب: إجبار السحب حتى لو استُدعي المسار بـ forcePull:false.
      final needsHydration = !await _isDeviceHydrated(user.id);
      final doPull = forcePull || needsHydration;
      if (doPull) {
        pullAttempted = true;
        final pull = await _pullLatestSnapshot(
          userId: user.id,
          forceImport: forceImportOnPull || needsHydration,
        );
        pullStatus = pull.status;
        if (pull.status == CloudSyncPullStatus.skippedAlreadyCurrent) {
          _auditSyncOperation(
            eventType: 'sync_pull_skipped',
            details: {
              'pullStatus': pull.status.name,
              'forceImportOnPull': forceImportOnPull,
              'forcePush': forcePush,
              'needsHydration': needsHydration,
            },
          );
        }
        if (pull.outcome == _PullOutcome.blockPush) {
          _auditSyncOperation(
            eventType: 'sync_pull_blocked',
            details: {
              'pullStatus': pull.status.name,
              'error': lastError.value,
              'forceImportOnPull': forceImportOnPull,
              'needsHydration': needsHydration,
            },
          );
          return CloudSyncRunResult(
            pullStatus: pullStatus,
            pullAttempted: pullAttempted,
            pushAttempted: pushAttempted,
            pushSucceeded: pushSucceeded,
            errorMessage: lastError.value,
          );
        }
        // سحب ناجح أو «محدث مسبقاً» على الويب → بوابة الكتابة المالية.
        if (kIsWeb &&
            (pull.status == CloudSyncPullStatus.imported ||
                pull.status == CloudSyncPullStatus.skippedAlreadyCurrent)) {
          unawaited(WebFinancialWriteGate.markSuccessfulPull());
        }
      }
      // المرحلة 4: التعديلات قبل النسخة. فشلها لا يمس النسخة ولا نتيجتها.
      final delta = needsHydration ? null : await _runDeltaCycle('sync');
      // المرحلة 5: حساب جعله الخادم على التعديلات، والدورة أوصلت كل شيء:
      // النسخة الكاملة مرة كل يوم فقط. أي خلل في الدورة يعيد النسخة فوراً.
      if (!forcePush &&
          delta != null &&
          delta.coversSnapshot &&
          !await fullSnapshotDue(user.id) &&
          !await localKeyedTablesChanged(user.id)) {
        await refreshDevices();
        lastError.value = null;
        lastSyncAt.value = DateTime.now();
        return CloudSyncRunResult(
          pullStatus: pullStatus,
          pullAttempted: pullAttempted,
          pushAttempted: false,
          pushSucceeded: true,
        );
      }
      pushAttempted = true;
      pushSucceeded = await _pushSnapshot(
        userId: user.id,
        forcePush: forcePush,
      );
      if (pushSucceeded) await _markFullSnapshot(user.id);
      await refreshDevices();
      if (!pushSucceeded) {
        _auditSyncOperation(
          eventType: 'sync_push_blocked',
          details: {
            'error': lastError.value,
            'forcePush': forcePush,
            'pullStatus': pullStatus.name,
          },
        );
        return CloudSyncRunResult(
          pullStatus: pullStatus,
          pullAttempted: pullAttempted,
          pushAttempted: pushAttempted,
          pushSucceeded: false,
          errorMessage: lastError.value,
        );
      }
      lastError.value = null;
      lastSyncAt.value = DateTime.now();
      return CloudSyncRunResult(
        pullStatus: pullStatus,
        pullAttempted: pullAttempted,
        pushAttempted: pushAttempted,
        pushSucceeded: true,
      );
    } on PostgrestException catch (e) {
      if (_isMissingSyncTables(e)) {
        lastError.value =
            'جداول المزامنة غير موجودة في Supabase. نفّذ ملف supabase_sync_setup.sql مرة واحدة من SQL Editor.';
      } else {
        lastError.value = humanizeCloudSyncError(e);
      }
      return CloudSyncRunResult(
        pullStatus: pullStatus,
        pullAttempted: pullAttempted,
        pushAttempted: pushAttempted,
        pushSucceeded: pushSucceeded,
        errorMessage: lastError.value,
      );
    } catch (e, st) {
      AppLogger.error('CloudSync', 'sync run failed', e, st);
      lastError.value = humanizeCloudSyncError(e);
      return CloudSyncRunResult(
        pullStatus: CloudSyncPullStatus.failed,
        pullAttempted: pullAttempted,
        pushAttempted: pushAttempted,
        pushSucceeded: pushSucceeded,
        errorMessage: lastError.value,
      );
    }
  }

  /// جدولة رفع قريب بعد تعديل البيانات محلياً (debounce قصير لتقليل الطلبات مع بقاء الإحساس «فورياً»).
  void scheduleSyncSoon({Duration delay = const Duration(milliseconds: 450)}) {
    if (suppressScheduleSyncSoonForTesting) return;
    _syncDebounce?.cancel();
    _syncDebounce = Timer(delay, () {
      // سحب آخر لقطة أولاً ثم الرفع — يقلّل استبدال سحابة أحدث بلقطة محلية قديمة.
      unawaited(
        syncNow(forcePull: true, forceImportOnPull: false, forcePush: false),
      );
    });
  }

  /// بعد فتح/إغلاق وردية — رفع فوري للسحابة بدون سحب قد يستبدل الوردية المفتوحة محلياً.
  void scheduleShiftPresencePushSoon({
    Duration delay = const Duration(milliseconds: 300),
  }) {
    _syncDebounce?.cancel();
    _syncDebounce = Timer(delay, () {
      unawaited(
        syncNow(forcePull: false, forcePush: true, forceImportOnPull: false),
      );
    });
  }

  /// رفع فوري لدليل الموظفين (user_profiles) — بدون سحب قد يعيد دمجاً خاطئاً بالـ id المحلي.
  void scheduleUserDirectoryPushSoon({
    Duration delay = const Duration(milliseconds: 250),
  }) {
    if (suppressUserDirectoryPushSoonForTesting) return;
    _syncDebounce?.cancel();
    _syncDebounce = Timer(delay, () {
      unawaited(
        syncNow(forcePull: false, forcePush: true, forceImportOnPull: false),
      );
    });
  }

  void _startAutoSyncTimer() {
    _syncTimer?.cancel();
    // دورة دورية خفيفة: دفع التغييرات المحلية فقط (بدون سحب تلقائي من الخادم).
    _syncTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      unawaited(syncNow(forcePull: false));
    });
  }

  /// يستمع لتغيّر الشبكة؛ عند العودة من وضع غير متصل إلى متصل يُجدول
  /// [syncNow(forcePull: true)] بعد ثانية واحدة (debounce).
  void _startConnectivityListener() {
    _stopConnectivityListener();
    _connectivityResumeScheduler = ConnectivityResumeScheduler(
      debounce: const Duration(seconds: 1),
      onOfflineToOnlineDebounced: () {
        if (kDebugMode) {
          AppLogger.info(
            'CloudSync',
            'عودة الشبكة بعد انقطاع — تشغيل syncNow(forcePull: true)',
          );
        }
        unawaited(syncNow(forcePull: true));
      },
    );
    final stream =
        connectivityStreamOverrideForTesting ??
        Connectivity().onConnectivityChanged;
    _connectivitySubscription = stream.listen((results) {
      if (kDebugMode) {
        AppLogger.info('CloudSync', 'Connectivity: $results');
      }
      _connectivityResumeScheduler?.handle(results);
    });
  }

  void _stopConnectivityListener() {
    _connectivitySubscription?.cancel();
    _connectivitySubscription = null;
    _connectivityResumeScheduler?.dispose();
    _connectivityResumeScheduler = null;
  }

  Future<void> _attachSnapshotRealtime() async {
    final client = Supabase.instance.client;
    final user = client.auth.currentUser;
    if (user == null) return;
    try {
      await ensureFreshSession();
    } on SessionExpiredException catch (e) {
      AppLogger.warn('CloudSync', 'snapshot realtime: ${e.message}');
      return;
    } catch (e) {
      AppLogger.warn('CloudSync', 'snapshot realtime ensureFreshSession: $e');
      return;
    }
    if (_activeSnapshotUserId == user.id && _snapshotChannel != null) return;

    final old = _snapshotChannel;
    _snapshotChannel = null;
    if (old != null) {
      try {
        await client.removeChannel(old);
      } catch (e) {
        AppLogger.warn(
          'CloudSync',
          'detach previous snapshot channel failed: $e',
        );
      }
    }

    _activeSnapshotUserId = user.id;
    final channel = client.channel('sync-snapshots-${user.id}');

    try {
      channel
          .onPostgresChanges(
            event: PostgresChangeEvent.insert,
            schema: 'public',
            table: _snapshotsTable,
            callback: (payload) {
              _logRealtimeEvent('Realtime Snapshots', 'استلام لقطة جديدة');
              _debouncedRealtimePull(user.id);
            },
          )
          .onPostgresChanges(
            event: PostgresChangeEvent.update,
            schema: 'public',
            table: _snapshotsTable,
            callback: (payload) {
              _logRealtimeEvent('Realtime Snapshots', 'تحديث لقطة');
              _debouncedRealtimePull(user.id);
            },
          )
          .subscribe((status, [error]) {
            _handleRealtimeStatus(_kSnapshotsLabel, status, error);
          });
      _snapshotChannel = channel;
      // سجّل في watchdog: لو ساءت صحة القناة سيُعاد استدعاء _attachSnapshotRealtime.
      realtimeWatchdog.register(
        _kSnapshotsLabel,
        reconnect: () async {
          await _attachSnapshotRealtime();
          realtimeWatchdog.markHealthy(_kSnapshotsLabel);
        },
      );
    } on PostgrestException catch (e) {
      if (_isMissingSyncTables(e)) {
        lastError.value =
            'جداول المزامنة غير جاهزة في Supabase. نفّذ supabase_sync_setup.sql.';
        _snapshotChannel = null;
        return;
      }
      rethrow;
    }
  }

  static const Map<String, String> _entityToTableMap = {
    'expense': 'expenses',
    'expense_category': 'expense_categories',
    'work_shift': 'work_shifts',
    'cash_ledger': 'cash_ledger',
    'product': 'products',
    'category': 'categories',
    'brand': 'brands',
    'customer': 'customers',
    'supplier': 'suppliers',
    'supplier_bill': 'supplier_bills',
    'supplier_payout': 'supplier_payouts',
    'customer_debt_payment': 'customer_debt_payments',
    'installment_plan': 'installment_plans',
    'installment': 'installments',
    'invoice': 'invoices',
    'invoice_item': 'invoice_items',
  };

  Future<void> _attachSyncNotificationsRealtime() async {
    final client = Supabase.instance.client;
    final user = client.auth.currentUser;
    if (user == null) return;
    try {
      await ensureFreshSession();
    } on SessionExpiredException catch (e) {
      AppLogger.warn('CloudSync', 'sync-notifications realtime: ${e.message}');
      return;
    } catch (e) {
      AppLogger.warn(
        'CloudSync',
        'sync-notifications realtime ensureFreshSession: $e',
      );
      return;
    }
    if (_activeDeltaUserId == user.id && _syncNotificationsChannel != null)
      return;

    final old = _syncNotificationsChannel;
    _syncNotificationsChannel = null;
    if (old != null) {
      try {
        await client.removeChannel(old);
      } catch (e) {
        AppLogger.warn(
          'CloudSync',
          'detach previous sync-notifications channel failed: $e',
        );
      }
    }

    _activeDeltaUserId = user.id;
    final deviceId = await LicenseService.instance.getDeviceId();

    final channel = client.channel('sync-notifications-${user.id}');
    try {
      channel.onPostgresChanges(
        event: PostgresChangeEvent.insert,
        schema: 'public',
        table: 'sync_notifications',
        callback: (payload) {
          final newRow = payload.newRecord;
          final senderId = newRow['sender_device_id']?.toString();
          _logRealtimeEvent(
            'Realtime Sync Notifications',
            'استلام إشعار مزامنة',
            detail: senderId == deviceId ? 'من هذا الجهاز' : 'من جهاز آخر',
          );
          // Self-filtering: Ignore notifications from this device
          if (senderId == null || senderId == deviceId) {
            _logRealtimeEvent(
              'Realtime Sync Notifications',
              'تجاهل إشعار لا يحتاج معالجة',
            );
            return;
          }

          _pendingDeltas.add(newRow);
          _debouncedDeltaFetch();
          _debouncedRealtimePull(user.id);
        },
      );
      // المرحلة 4: إشارة صغيرة فيها آخر رقم فقط؛ الجهاز يسحب ما بعد رقمه.
      if (DeltaSyncService.instance.active) {
        channel.onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'sync_change_signals',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'user_id',
            value: user.id,
          ),
          callback: (payload) {
            final sender = payload.newRecord['sender_device_id']?.toString();
            if (sender == deviceId) return;
            DeltaSyncService.instance.resetBackoff();
            _debouncedDeltaCycle();
          },
        );
      }
      channel.subscribe((status, [error]) {
        _handleRealtimeStatus(_kSyncNotificationsLabel, status, error);
      });
      _syncNotificationsChannel = channel;
      realtimeWatchdog.register(
        _kSyncNotificationsLabel,
        reconnect: () async {
          await _attachSyncNotificationsRealtime();
          realtimeWatchdog.markHealthy(_kSyncNotificationsLabel);
        },
      );
    } catch (e) {
      if (kDebugMode) {
        AppLogger.error(
          'CloudSync',
          'Error attaching sync_notifications listener',
          e,
        );
      }
    }
  }

  Timer? _deltaCycleDebounce;

  void _debouncedDeltaCycle() {
    _deltaCycleDebounce?.cancel();
    _deltaCycleDebounce = Timer(const Duration(milliseconds: 300), () {
      unawaited(_runSyncExclusive(() => _runDeltaCycle('signal')));
    });
  }

  /// دورة تعديلات واحدة، لا ترمي أبداً. null إن كانت مطفأة أو فشلت.
  Future<DeltaCycleResult?> _runDeltaCycle(String why) async {
    if (!DeltaSyncService.instance.active) return null;
    try {
      final r = await DeltaSyncService.instance.runCycle();
      if (r.pushed > 0 || r.received > 0 || r.snapshotRequired) {
        AppLogger.info('DeltaSync', '$why: $r');
        if (r.received > 0) remoteImportGeneration.value++;
      }
      return r;
    } catch (e, st) {
      AppLogger.error('DeltaSync', 'cycle ($why)', e, st);
      return null;
    }
  }

  /// المرحلة 5: أقصى مدة بين نسختين كاملتين حين تحمل التعديلات كل شيء.
  static const fullSnapshotEvery = Duration(hours: 24);

  String _prefsKeyLastFullSnapshot(String userId) =>
      'delta.last_full_snapshot.$userId';

  /// النسخة تميل إلى الليل: بعد 12 ساعة تكفي إن كانت الساعة بين 00:00 و06:00
  /// على الجهاز، فتنتقل إلى الليل خلال يوم وتبقى فيه.
  static const fullSnapshotNightAfter = Duration(hours: 12);

  @visibleForTesting
  Future<bool> fullSnapshotDue(String userId, {DateTime? now}) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_prefsKeyLastFullSnapshot(userId));
    final last = raw == null ? null : DateTime.tryParse(raw);
    if (last == null) return true;
    final t = now ?? DateTime.now();
    final since = t.toUtc().difference(last);
    if (since >= fullSnapshotEvery) return true;
    final hour = t.toLocal().hour;
    return hour < 6 && since >= fullSnapshotNightAfter;
  }

  /// جداول مفتاحها رقم محلي لا تُلتقط، فتغيّرها يحتاج النسخة الكاملة. يقارن
  /// بصمتها (العدد وآخر وقت) بما رُفع أو استُورد آخر مرة.
  @visibleForTesting
  Future<bool> localKeyedTablesChanged(String userId) async {
    try {
      final dbProvider = databaseProviderForTesting;
      final db = dbProvider != null
          ? await dbProvider()
          : await _dbHelper.database;
      final prefs = await SharedPreferences.getInstance();
      final previous = _readSignatureMap(
        prefs.getString(_prefsKeyLastPushedTableSignatures(userId)),
      );
      if (previous.isEmpty) return true;
      final tables = await ChangeCapture.localKeyedTables(db);
      final now = await _buildTableSignatures(db, tables);
      return tables.any((t) => now[t] != previous[t]);
    } catch (e) {
      AppLogger.warn('CloudSync', 'local-keyed check failed: $e');
      return true;
    }
  }

  Future<void> _markFullSnapshot(String userId) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _prefsKeyLastFullSnapshot(userId),
      DateTime.now().toUtc().toIso8601String(),
    );
  }

  void _debouncedDeltaFetch() {
    _deltaDebounceTimer?.cancel();
    _deltaDebounceTimer = Timer(const Duration(milliseconds: 300), () {
      if (_pendingDeltas.isEmpty) return;
      final deltasToProcess = List<Map<String, dynamic>>.from(_pendingDeltas);
      _pendingDeltas.clear();
      unawaited(_runSyncExclusive(() => _processDeltas(deltasToProcess)));
    });
  }

  Future<void> _processDeltas(List<Map<String, dynamic>> deltas) async {
    final client = Supabase.instance.client;
    final db = await DatabaseHelper().database;
    bool uiNeedsRefresh = false;

    // 1. Sort by id to ensure UPSERT/DELETE order is correct (replaces sequence_number)
    deltas.sort(
      (a, b) => (a['id'] as int? ?? 0).compareTo(b['id'] as int? ?? 0),
    );

    final deletes = deltas.where((d) => d['operation'] == 'DELETE').toList();
    final upserts = deltas.where((d) => d['operation'] != 'DELETE').toList();

    // 2. Fetch all UPSERT operations FIRST (Outside of transaction)
    final upsertsByType = <String, Set<String>>{};
    for (final u in upserts) {
      final entityType = u['entity_type']?.toString();
      final globalId = u['global_id']?.toString();
      if (entityType != null && globalId != null) {
        upsertsByType.putIfAbsent(entityType, () => {}).add(globalId);
      }
    }

    final fetchedData = <String, List<Map<String, dynamic>>>{};
    final failedDeltas = <Map<String, dynamic>>[];

    for (final entry in upsertsByType.entries) {
      final entityType = entry.key;
      final globalIds = entry.value.toList();
      final tableName = _entityToTableMap[entityType];

      if (tableName == null) continue;
      fetchedData[tableName] = [];

      // Fetch in chunks of 100 to avoid long query strings
      for (int i = 0; i < globalIds.length; i += 100) {
        final batchIds = globalIds.skip(i).take(100).toList();
        try {
          final remoteRows = await client
              .from(tableName)
              .select()
              .inFilter('global_id', batchIds);

          if (remoteRows.isNotEmpty) {
            fetchedData[tableName]!.addAll(
              remoteRows.cast<Map<String, dynamic>>(),
            );
          }
        } catch (e) {
          if (kDebugMode) {
            AppLogger.error(
              'CloudSync',
              'Error fetching delta for $tableName',
              e,
            );
          }
          // Basic Retry Logic: Re-add to pending to retry on next tick
          failedDeltas.addAll(
            upserts.where(
              (d) =>
                  d['entity_type'] == entityType &&
                  batchIds.contains(d['global_id']),
            ),
          );
        }
      }
    }

    // Restore failed fetches for retry
    if (failedDeltas.isNotEmpty) {
      _pendingDeltas.addAll(failedDeltas);
    }

    // 3. Apply changes inside a safe transaction
    try {
      await db.transaction((txn) async {
        await ChangeCapture.setPaused(txn, true);
        // Handle DELETE operations
        for (final d in deletes) {
          final entityType = d['entity_type']?.toString();
          final globalId = d['global_id']?.toString();
          if (entityType == null || globalId == null) continue;
          final tableName = _entityToTableMap[entityType];
          if (tableName != null) {
            await txn.delete(
              tableName,
              where: 'global_id = ?',
              whereArgs: [globalId],
            );
            uiNeedsRefresh = true;
          }
        }

        // Apply fetched UPSERTS
        for (final entry in fetchedData.entries) {
          final tableName = entry.key;
          final remoteRows = entry.value;
          if (remoteRows.isNotEmpty) {
            await _mergeTableRows(txn, tableName, remoteRows);
            uiNeedsRefresh = true;
          }
        }
        await ChangeCapture.setPaused(txn, false);
      });
    } catch (e) {
      if (kDebugMode) {
        AppLogger.error('CloudSync', 'Error in _processDeltas transaction', e);
      }
    }

    if (uiNeedsRefresh) {
      unawaited(_dbHelper.reconcileUserDirectoryAfterCloudImport());
      remoteImportGeneration.value++;
    }
  }

  void _debouncedRealtimePull(String userId) {
    _realtimePullDebounce?.cancel();
    _realtimePullDebounce = Timer(const Duration(milliseconds: 400), () {
      unawaited(
        _runSyncExclusive(
          () => _pullLatestSnapshot(userId: userId, forceImport: true),
        ),
      );
    });
  }

  /// فصل فوري: عند تحديث صف هذا الجهاز إلى `revoked` يُستدعى [onRemoteDeviceRevoked].
  /// يتطلّب تفعيل Realtime لجدول `account_devices` في Supabase (انظر supabase_profiles_trial_device_access.sql).
  Future<void> _attachDeviceAccessRealtime() async {
    final client = Supabase.instance.client;
    final user = client.auth.currentUser;
    if (user == null) return;
    try {
      await ensureFreshSession();
    } on SessionExpiredException catch (e) {
      AppLogger.warn('CloudSync', 'device-access realtime: ${e.message}');
      return;
    } catch (e) {
      AppLogger.warn(
        'CloudSync',
        'device-access realtime ensureFreshSession: $e',
      );
      return;
    }
    if (_devicesAccessChannel != null) return;

    final old = _devicesAccessChannel;
    _devicesAccessChannel = null;
    if (old != null) {
      try {
        await client.removeChannel(old);
      } catch (e) {
        AppLogger.warn(
          'CloudSync',
          'detach previous device channel failed: $e',
        );
      }
    }

    final deviceId = await LicenseService.instance.getDeviceId();
    final channel = client.channel('device-access-$deviceId');
    try {
      channel
          .onPostgresChanges(
            event: PostgresChangeEvent.insert,
            schema: 'public',
            table: _devicesTable,
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'user_id',
              value: user.id,
            ),
            callback: (payload) {
              _logRealtimeEvent('Realtime Device Access', 'جهاز جديد مسجّل');
              if (payload.newRecord.isEmpty) return;
              unawaited(refreshDevices());
            },
          )
          .onPostgresChanges(
            event: PostgresChangeEvent.update,
            schema: 'public',
            table: _devicesTable,
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'user_id',
              value: user.id,
            ),
            callback: (payload) {
              final map = payload.newRecord;
              _logRealtimeEvent('Realtime Device Access', 'تحديث حالة جهاز');
              if (map.isEmpty) return;
              if (map['user_id']?.toString() != user.id) return;
              if (map['device_id']?.toString() == deviceId &&
                  map['access_status']?.toString().toLowerCase() == 'revoked') {
                final kick = onRemoteDeviceRevoked;
                if (kick != null) {
                  unawaited(kick());
                }
              }
              unawaited(refreshDevices());
            },
          )
          .subscribe((status, [error]) {
            _handleRealtimeStatus(_kDeviceAccessLabel, status, error);
          });
      _devicesAccessChannel = channel;
      realtimeWatchdog.register(
        _kDeviceAccessLabel,
        reconnect: () async {
          await _attachDeviceAccessRealtime();
          realtimeWatchdog.markHealthy(_kDeviceAccessLabel);
        },
      );
    } catch (e) {
      lastError.value = humanizeCloudSyncError(e);
    }
  }

  // ── Step 22: Realtime Kill Switch (tenant_access) ───────────────────────

  /// متاح للاختبار: يُستبدل استدعاء [LicenseService.checkLicense] الحقيقي
  /// (الذي يحتاج Supabase مُهيَّأة) بدالّة تُعيد [LicenseStatus] محاكية.
  /// تُستعمل في اختبارات Step 22 لأن استدعاء [LicenseService.checkLicense]
  /// المباشر سيرمي على [Supabase.instance] غير المُهيَّأة في unit test.
  @visibleForTesting
  Future<LicenseStatus> Function()? checkLicenseOverrideForTesting;

  /// متاح للاختبار: يُشغّل المعالج الداخلي لـ tenant_access UPDATE مباشرة
  /// دون الحاجة إلى قناة Supabase حقيقية.
  @visibleForTesting
  Future<void> handleTenantAccessUpdateForTesting(
    Map<String, dynamic> newRecord,
    String currentUserId,
  ) => _handleTenantAccessUpdate(newRecord, currentUserId);

  /// المنطق الفعلي لمعالجة UPDATE على `tenant_access`. مُستخرَج كي يكون
  /// قابلاً للاختبار بمعزل عن Supabase Realtime.
  ///
  /// 1) يتجاهل الأحداث لأي tenant آخر (دفاع متعدّد الطبقات: حتى لو فشل
  ///    server-side filter لأي سبب، client يفلتر مرّة ثانية).
  /// 2) يستدعي [LicenseService.checkLicense] (forceRemote: true) كي
  ///    يتشاور مع `app_tenant_access_status` ويُحدّد القرار النهائي
  ///    (يحترم مصفوفة Step 21: kill_switch / revoked / suspended ⇒
  ///    LicenseStatus.suspended).
  /// 3) إن أصبحت الحالة [LicenseStatus.suspended] ⇒ يُطلق [onTenantRevoked]
  ///    (logout + شاشة "تم إيقاف الحساب").
  Future<void> _handleTenantAccessUpdate(
    Map<String, dynamic> newRecord,
    String currentUserId,
  ) async {
    final tenantOnRecord = newRecord['tenant_id']?.toString();
    if (tenantOnRecord == null || tenantOnRecord.isEmpty) {
      return;
    }
    if (tenantOnRecord != currentUserId) {
      // حدث خاطئ (لا يطابق tenant الحالي) — تجاهله بصمت.
      return;
    }

    if (kDebugMode) {
      AppLogger.info(
        'CloudSync',
        '[$_kTenantAccessLabel] تحديث صلاحيات الحساب — إعادة تحقّق من الترخيص',
      );
    }

    LicenseStatus newStatus;
    try {
      final override = checkLicenseOverrideForTesting;
      if (override != null) {
        newStatus = await override();
      } else {
        await LicenseService.instance.checkLicense(forceRemote: true);
        newStatus = LicenseService.instance.state.status;
      }
    } catch (e) {
      // فشل الفحص — لا نُطلق onTenantRevoked على فشل شبكي عابر؛ Step 21
      // overlay سيستعمل الكاش لاحقاً إن لزم الأمر.
      if (kDebugMode) {
        AppLogger.warn(
          'CloudSync',
          '[$_kTenantAccessLabel] checkLicense فشل: $e',
        );
      }
      return;
    }

    if (newStatus == LicenseStatus.suspended) {
      if (kDebugMode) {
        AppLogger.warn(
          'CloudSync',
          '[$_kTenantAccessLabel] الحالة بعد الفحص = suspended ⇒ إطلاق onTenantRevoked',
        );
      }
      final cb = onTenantRevoked;
      if (cb != null) {
        unawaited(cb());
      }
    }
  }

  /// قناة Realtime على `tenant_access` لاستلام أحداث Kill Switch فورياً.
  /// عند أيّ UPDATE على صفّ هذا الـ tenant ⇒ نعيد تقييم الترخيص؛ لو أصبحت
  /// الحالة suspended ⇒ logout + شاشة "تم إيقاف الحساب" (انظر [onTenantRevoked]).
  ///
  /// يحترم نفس عقد القنوات الأخرى: filter على tenant_id من الجلسة، تسجيل في
  /// [realtimeWatchdog] مع callback إعادة الاتصال = نفس هذه الدالّة.
  Future<void> _attachTenantAccessRealtime() async {
    final client = Supabase.instance.client;
    final user = client.auth.currentUser;
    if (user == null) return;
    try {
      await ensureFreshSession();
    } on SessionExpiredException catch (e) {
      AppLogger.warn('CloudSync', 'tenant-access realtime: ${e.message}');
      return;
    } catch (e) {
      AppLogger.warn(
        'CloudSync',
        'tenant-access realtime ensureFreshSession: $e',
      );
      return;
    }
    if (_activeTenantAccessUserId == user.id && _tenantAccessChannel != null) {
      return;
    }

    final old = _tenantAccessChannel;
    _tenantAccessChannel = null;
    if (old != null) {
      try {
        await client.removeChannel(old);
      } catch (e) {
        AppLogger.warn(
          'CloudSync',
          'detach previous tenant-access channel failed: $e',
        );
      }
    }

    _activeTenantAccessUserId = user.id;
    final channel = client.channel('tenant-access-${user.id}');

    try {
      channel
          .onPostgresChanges(
            event: PostgresChangeEvent.update,
            schema: 'public',
            table: 'tenant_access',
            // server-side filter — RLS يضمن أن لن نستقبل سوى صفّنا، لكن
            // نُضيف filter صريحاً كطبقة دفاع إضافية.
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'tenant_id',
              value: user.id,
            ),
            callback: (payload) {
              _logRealtimeEvent(_kTenantAccessLabel, 'تحديث tenant_access');
              final map = payload.newRecord;
              if (map.isEmpty) return;
              unawaited(_handleTenantAccessUpdate(map, user.id));
            },
          )
          .subscribe((status, [error]) {
            _handleRealtimeStatus(_kTenantAccessLabel, status, error);
          });
      _tenantAccessChannel = channel;
      realtimeWatchdog.register(
        _kTenantAccessLabel,
        reconnect: () async {
          await _attachTenantAccessRealtime();
          realtimeWatchdog.markHealthy(_kTenantAccessLabel);
        },
      );
    } catch (e) {
      lastError.value = humanizeCloudSyncError(e);
      if (kDebugMode) {
        AppLogger.warn('CloudSync', '[$_kTenantAccessLabel] فشل الاشتراك: $e');
      }
    }
  }

  Future<_PullSnapshotResult> _pullLatestSnapshot({
    required String userId,
    bool forceImport = false,
  }) async {
    final client = Supabase.instance.client;
    // (1) استعلام خفيف — لا ننزّل payload إن لم يكن هناك جديد أو نسخة غير متطابقة.
    final metaRows = await client
        .from(_snapshotsTable)
        .select('updated_at,schema_version,content_version,upload_id')
        .eq('user_id', userId)
        .order('updated_at', ascending: false)
        .limit(1);

    if (metaRows.isEmpty) {
      // حساب بلا لقطة على السحابة — الجهاز مُهيَّأ ويُسمح بالرفع لاحقاً.
      await _markDeviceHydrated(userId);
      return (
        status: CloudSyncPullStatus.noRemoteSnapshot,
        outcome: _PullOutcome.allowPush,
      );
    }
    final meta = metaRows.first;
    final remoteUpdatedAtMeta = (meta['updated_at'] ?? '').toString();
    final remoteContentVersion = (meta['content_version'] as num?)?.toInt();
    final remoteUploadId = (meta['upload_id'] ?? '').toString().trim();
    final schemaVersion = (meta['schema_version'] as num?)?.toInt() ?? 1;
    if (schemaVersion != _snapshotSchemaVersion) {
      lastError.value =
          'نسخة لقطة السحابة ($schemaVersion) لا تطابق التطبيق ($_snapshotSchemaVersion). '
          'حدّث التطبيق على هذا الجهاز ثم أعد «مزامنة الآن».';
      // فشل سحب كامل — لا ترطيب.
      return (
        status: CloudSyncPullStatus.blockedSchema,
        outcome: _PullOutcome.blockPush,
      );
    }
    final prefs = await SharedPreferences.getInstance();
    final importedKey = _prefsKeyLastImportedRemoteAt(userId);
    final prevImported = prefs.getString(importedKey) ?? '';
    final lastVersion = prefs.getInt(_prefsKeyLastRemoteContentVersion(userId));
    // تفضيل content_version؛ updated_at فقط كمسار قديم.
    // forceImport (Realtime / استرداد تعارض) يفرض إعادة التنزيل حتى لو تطابق الإصدار.
    if (!forceImport &&
        SnapshotRaceGuard.shouldSkipPullAsCurrent(
          remoteContentVersion: remoteContentVersion,
          lastImportedContentVersion: lastVersion,
          remoteUpdatedAt: remoteUpdatedAtMeta,
          lastImportedUpdatedAt: prevImported,
        )) {
      // سبق استيراد هذه النسخة بنجاح ⇒ الجهاز مُرطَّب.
      await _markDeviceHydrated(userId);
      return (
        status: CloudSyncPullStatus.skippedAlreadyCurrent,
        outcome: _PullOutcome.allowPush,
      );
    }

    // (2) جلب payload فقط عند الحاجة — يوفّر نقلاً شبكياً كبيراً عند تطابق النسخة سابقاً.
    final payloadRows = await client
        .from(_snapshotsTable)
        .select('payload,updated_at,content_version,upload_id')
        .eq('user_id', userId)
        .order('updated_at', ascending: false)
        .limit(1);

    if (payloadRows.isEmpty) {
      lastError.value =
          'تعذر جلب لقطة السحابة بعد التحقق من البيانات الوصفية. أعد المحاولة.';
      return (
        status: CloudSyncPullStatus.blockedPayload,
        outcome: _PullOutcome.blockPush,
      );
    }
    final row = payloadRows.first;
    var remoteUpdatedAt = (row['updated_at'] ?? '').toString();
    if (remoteUpdatedAt.isEmpty) {
      remoteUpdatedAt = remoteUpdatedAtMeta;
    }
    final pulledVersion =
        (row['content_version'] as num?)?.toInt() ?? remoteContentVersion;
    final pulledUploadId = () {
      final fromRow = (row['upload_id'] ?? '').toString().trim();
      if (fromRow.isNotEmpty) return fromRow;
      return remoteUploadId;
    }();
    final payloadRaw = row['payload'];
    if (payloadRaw == null) {
      lastError.value =
          'لقطة السحابة لا تحتوي على بيانات (payload). تحقق من Supabase.';
      return (
        status: CloudSyncPullStatus.blockedPayload,
        outcome: _PullOutcome.blockPush,
      );
    }
    Map<String, dynamic> payload;
    if (payloadRaw is Map<String, dynamic>) {
      payload = payloadRaw;
    } else {
      payload = jsonDecode(payloadRaw.toString()) as Map<String, dynamic>;
    }
    if (payload['chunked'] == true) {
      final syncId = (payload['sync_id'] ?? '').toString();
      final payloadUploadId = (payload['upload_id'] ?? '').toString().trim();
      final uploadId = payloadUploadId.isNotEmpty
          ? payloadUploadId
          : (pulledUploadId.isNotEmpty ? pulledUploadId : null);
      if (syncId.isEmpty && (uploadId == null || uploadId.isEmpty)) {
        lastError.value = 'لقطة السحابة مُجزّأة لكن sync_id/upload_id ناقص.';
        return (
          status: CloudSyncPullStatus.blockedChunks,
          outcome: _PullOutcome.blockPush,
        );
      }
      final encoding = (payload['encoding'] ?? 'gzip+base64').toString();
      final decoded = await _fetchChunkedPayload(
        userId: userId,
        syncId: syncId,
        encoding: encoding,
        uploadId: uploadId,
      );
      if (decoded == null) {
        lastError.value =
            'تعذر تجميع أجزاء اللقطة من السحابة. تحقق من جدول app_snapshot_chunks وصلاحيات القراءة.';
        // فشل جلب الأجزاء = فشل سحب كامل — العلم hydrated يبقى false.
        return (
          status: CloudSyncPullStatus.blockedChunks,
          outcome: _PullOutcome.blockPush,
        );
      }
      payload = decoded;
    }
    await _importSnapshot(payload);
    if (pulledVersion != null) {
      await prefs.setInt(
        _prefsKeyLastRemoteContentVersion(userId),
        pulledVersion,
      );
    }
    if (remoteUpdatedAt.isNotEmpty) {
      await prefs.setString(importedKey, remoteUpdatedAt);
    }
    await _skipEchoPushIfNothingNew(
      userId: userId,
      payload: payload,
      prefs: prefs,
    );
    await _markDeviceHydrated(userId);
    lastSyncAt.value = DateTime.now();
    remoteImportGeneration.value = remoteImportGeneration.value + 1;
    return (
      status: CloudSyncPullStatus.imported,
      outcome: _PullOutcome.allowPush,
    );
  }

  /// البند 1.8: بعد السحب، إن لم يبقَ على الجهاز صف لا يملكه الخادم ولا عملية
  /// في الطابور، تُسجَّل الحالة الحالية كأنها مرفوعة، فلا يُعاد رفع ما وصل للتو.
  /// أي شك، أو أي خطأ في الفحص، يترك الرفع كما هو.
  Future<void> _skipEchoPushIfNothingNew({
    required String userId,
    required Map<String, dynamic> payload,
    required SharedPreferences prefs,
  }) async {
    if (!SyncSafety.enabled) return;
    final tables = payload['tables'];
    if (tables is! Map) return;
    try {
      final db = await _dbHelper.database;
      final pending = await db.rawQuery(
        "SELECT 1 FROM sync_queue WHERE status IN ('pending', 'failed', 'dead') LIMIT 1",
      );
      if (pending.isNotEmpty) return;
      final tableNames = await _listSyncTables(db);
      for (final t in tableNames) {
        final cols = (await db.rawQuery('PRAGMA table_info($t)'))
            .map((r) => (r['name'] ?? '').toString())
            .where((s) => s.isNotEmpty)
            .toSet();
        final pkCols = await _primaryKeyColumns(db, t);
        final raw = tables[t];
        final remote = raw is List
            ? raw
                  .whereType<Map>()
                  .map(
                    (e) => e.map(
                      (k, v) => MapEntry(k.toString(), _normalizeValue(v)),
                    ),
                  )
                  .toList()
            : const <Map<String, Object?>>[];
        final local = await db.rawQuery('SELECT * FROM $t');
        if (!SyncEchoGuard.tableCovered(
          localCols: cols,
          local: local,
          remote: remote,
          pkCols: pkCols,
        )) {
          if (kDebugMode) {
            AppLogger.info('CloudSync', 'echo push kept: "$t" has local news');
          }
          return;
        }
      }
      final sigs = await _buildTableSignatures(db, tableNames);
      await prefs.setString(
        _prefsKeyLastPushedTableSignatures(userId),
        jsonEncode(sigs),
      );
    } catch (e) {
      AppLogger.warn('CloudSync', 'echo push check skipped: $e');
    }
  }

  /// يعيد `false` إذا أُوقف الرفع (ترطيب / حارس بيانات العمل / تعارض إصدار).
  Future<bool> _pushSnapshot({
    required String userId,
    bool forcePush = false,
  }) async {
    final dbProvider = databaseProviderForTesting;
    final db = dbProvider != null
        ? await dbProvider()
        : await _dbHelper.database;
    final prefs = await SharedPreferences.getInstance();

    // 1) بوابة الترطيب — قبل أي رفع (بما فيها تخطي البصمات).
    if (!await _isDeviceHydrated(userId)) {
      lastError.value = kHydrationIncompleteAr;
      return false;
    }

    if (SyncSafety.enabled) await runLocalCleanup(db);
    final tableNames = await _listSyncTables(db);
    final sigMapKey = _prefsKeyLastPushedTableSignatures(userId);
    final currentSigMap = await _buildTableSignatures(db, tableNames);
    final previousSigMap = _readSignatureMap(prefs.getString(sigMapKey));
    if (!forcePush &&
        _tableSignaturesUnchanged(currentSigMap, previousSigMap)) {
      // لا تغيّر في أي جدول -> لا رفع.
      return true;
    }
    // رفع **كل** جداول المزامنة في كل لقطة. الرفع «بالجداول المتغيرة فقط» كان
    // يخزّن في السحابة payload ناقصاً؛ عند السحب على جهاز جديد تُستورد جداول
    // مفقودة كأنها فارغة فيبقى الصندوق/الفواتير صفراً.
    final changedTables = tableNames.toSet();
    if (changedTables.isEmpty) return true;

    // 2) حارس بيانات العمل — محلي بلا عملاء/فواتير/منتجات/طلبات + سحابة غنية.
    try {
      final localEmptyOverride = localDbHasNoSyncDataOverrideForTesting;
      final Map<String, int> localBiz;
      if (localEmptyOverride != null && await localEmptyOverride()) {
        localBiz = {for (final t in kSnapshotBusinessTables) t: 0};
      } else {
        localBiz = await _localBusinessTableCounts(db);
      }

      final remoteRichOverride = remoteSnapshotHasNonEmptyOverrideForTesting;
      final ({bool chunked, Map<String, int> counts}) remoteInfo;
      if (remoteRichOverride != null) {
        final rich = await remoteRichOverride(userId);
        remoteInfo = (
          chunked: rich,
          counts: {for (final t in kSnapshotBusinessTables) t: rich ? 1 : 0},
        );
      } else {
        remoteInfo = await _remoteBusinessGuardInfo(userId);
      }

      if (shouldBlockBusinessEmptyLocalOverRichRemote(
        localCounts: localBiz,
        remoteCounts: remoteInfo.counts,
        remoteChunked: remoteInfo.chunked,
      )) {
        lastError.value = kBusinessDataPushBlockedAr;
        return false;
      }
    } catch (e) {
      lastError.value =
          'تعذر التحقق من لقطة السحابة قبل الرفع (حماية من استبدال البيانات): $e';
      return false;
    }

    if (SyncSafety.enabled) {
      // المفتاح يخص محتوى بعينه؛ لو تغير المحتوى لا يجوز أن يبتلعه رد «سبق استلامه».
      final fingerprintKey = 'sync.pending_push_fingerprint.$userId';
      final fingerprint = jsonEncode(currentSigMap);
      final previous = prefs.getString(fingerprintKey);
      if (previous != null && previous != fingerprint) {
        await _clearPendingIdempotencyKey(prefs: prefs, userId: userId);
      }
      await prefs.setString(fingerprintKey, fingerprint);
    }
    final idemKey = await _getOrCreatePendingIdempotencyKey(
      prefs: prefs,
      userId: userId,
    );

    // 3) رفع ذرّي عبر rpc_push_snapshot (+ حلقة تعارض content_version).
    for (
      var attempt = 0;
      attempt < SnapshotRaceGuard.maxConflictAttempts;
      attempt++
    ) {
      final expectedVersion =
          prefs.getInt(_prefsKeyLastRemoteContentVersion(userId)) ?? 0;

      final utf8Bytes = await _buildSnapshotPayloadUtf8Bytes(
        db: db,
        changedTables: changedTables,
      );
      final payloadMap =
          jsonDecode(utf8.decode(utf8Bytes)) as Map<String, dynamic>;
      final gzBytes = await _gzipSnapshotUtf8Bytes(utf8Bytes);
      final estimatedBase64Chars = ((gzBytes.length + 2) ~/ 3) * 4;

      String? uploadId;
      Map<String, dynamic> rpcPayload;
      if (estimatedBase64Chars <=
          (chunkThresholdCharsOverrideForTesting ?? _chunkThresholdChars)) {
        rpcPayload = payloadMap;
      } else {
        uploadId = idemKey;
        final chunkCount = (gzBytes.length / _chunkSizeBytesV2).ceil();
        final client = Supabase.instance.client;
        for (var i = 0; i < chunkCount; i++) {
          final start = i * _chunkSizeBytesV2;
          final end = math.min(start + _chunkSizeBytesV2, gzBytes.length);
          final chunk = base64Encode(gzBytes.sublist(start, end));
          await client.from(_snapshotChunksTable).upsert({
            'user_id': userId,
            'sync_id': uploadId,
            'upload_id': uploadId,
            'chunk_index': i,
            'chunk_data': chunk,
            'updated_at': DateTime.now().toUtc().toIso8601String(),
          }, onConflict: 'user_id,sync_id,chunk_index');
        }
        rpcPayload = {
          'chunked': true,
          'sync_id': uploadId,
          'upload_id': uploadId,
          'chunk_count': chunkCount,
          'encoding': 'gzip-bytechunks-base64-v2',
          // البند 5.1: الخادم لا يفك الضغط، فيقرأ أسماء الجداول والحجم من هنا.
          ...chunkedManifestGuardFields(payloadMap, utf8Bytes.length),
        };
      }

      final rpcResult = await _callPushSnapshotRpc(
        expectedVersion: expectedVersion,
        payload: rpcPayload,
        schemaVersion: _snapshotSchemaVersion,
        deviceLabel: defaultTargetPlatform.name,
        idempotencyKey: idemKey,
        uploadId: uploadId,
      );

      if (rpcResult.ok) {
        final newVersion = rpcResult.newVersion ?? (expectedVersion + 1);
        await prefs.setInt(
          _prefsKeyLastRemoteContentVersion(userId),
          newVersion,
        );
        if (rpcResult.updatedAt != null && rpcResult.updatedAt!.isNotEmpty) {
          await prefs.setString(
            _prefsKeyLastImportedRemoteAt(userId),
            rpcResult.updatedAt!,
          );
        }
        if (uploadId != null) {
          await _deleteStaleSnapshotChunks(
            userId: userId,
            keepUploadId: uploadId,
          );
        }
        final refreshedSigs = await _buildTableSignatures(db, tableNames);
        await prefs.setString(sigMapKey, jsonEncode(refreshedSigs));
        await _clearPendingIdempotencyKey(prefs: prefs, userId: userId);
        return true;
      }

      if (rpcResult.isVersionConflict) {
        // لا نخزّن الإصدار قبل السحب — forceImport يجب أن يستورد اللقطة فعلياً.
        final conflictPull = conflictPullOverrideForTesting;
        if (conflictPull != null) {
          await conflictPull(userId: userId, forceImport: true);
        } else {
          await _pullLatestSnapshot(userId: userId, forceImport: true);
        }
        await _reapplyUnpushedSyncQueueMutations(db);
        // أعد بناء اللقطة في المحاولة التالية من SQLite بعد الدمج+إعادة التطبيق.
        continue;
      }

      lastError.value =
          'فشل رفع اللقطة إلى السحابة'
          '${rpcResult.reason == null ? '' : ' (${rpcResult.reason})'}.';
      return false;
    }

    lastError.value =
        'تعذّر رفع اللقطة بعد 3 محاولات بسبب تعارض مع جهاز آخر. '
        'افتح «حالة المزامنة» ثم اضغط «مزامنة الآن»، أو أعد المحاولة بعد ثوانٍ.';
    return false;
  }

  Future<SnapshotPushRpcResult> _callPushSnapshotRpc({
    required int expectedVersion,
    required Map<String, dynamic> payload,
    required int schemaVersion,
    required String deviceLabel,
    required String idempotencyKey,
    String? uploadId,
  }) async {
    final override = pushSnapshotRpcOverrideForTesting;
    if (override != null) {
      final raw = await override(
        expectedVersion: expectedVersion,
        payload: payload,
        schemaVersion: schemaVersion,
        deviceLabel: deviceLabel,
        idempotencyKey: idempotencyKey,
        uploadId: uploadId,
      );
      return SnapshotRaceGuard.parsePushRpcResponse(raw);
    }
    final client = Supabase.instance.client;
    final raw = await client.rpc(
      'rpc_push_snapshot',
      params: {
        'p_expected_version': expectedVersion,
        'p_payload': payload,
        'p_schema_version': schemaVersion,
        'p_device_label': deviceLabel,
        'p_idempotency_key': idempotencyKey,
        'p_upload_id': uploadId,
      },
    );
    return SnapshotRaceGuard.parsePushRpcResponse(raw);
  }

  Future<void> _deleteStaleSnapshotChunks({
    required String userId,
    required String keepUploadId,
  }) async {
    try {
      final client = Supabase.instance.client;
      await client
          .from(_snapshotChunksTable)
          .delete()
          .eq('user_id', userId)
          .neq('upload_id', keepUploadId);
    } catch (e, st) {
      AppLogger.warn(
        'CloudSync',
        'تعذر حذف أجزاء لقطة قديمة (upload_id≠$keepUploadId): $e',
      );
      AppLogger.error('CloudSync', 'stale chunks cleanup', e, st);
    }
  }

  /// إعادة فرض حمولة الطابور غير المرفوع فوق SQLite بعد سحب لقطة متعارضة.
  /// حالة فقط — بلا خصم مخزون مكرر ولا طباعة ولا صفوف طابور جديدة.
  Future<void> _reapplyUnpushedSyncQueueMutations(Database db) async {
    final rows = await db.rawQuery('''
      SELECT mutation_id, entity_type, operation, payload, created_at
      FROM sync_queue
      WHERE status IN ('pending', 'failed', 'dead')
      ORDER BY created_at ASC, mutation_id ASC
    ''');
    if (rows.isEmpty) return;

    await db.transaction((txn) async {
      for (final r in rows) {
        final entityType = (r['entity_type'] ?? '').toString();
        final table = SyncEntityTypes.sqliteTableFor(entityType);
        if (table == null) continue;
        final op = (r['operation'] ?? '').toString().toUpperCase();
        Map<String, dynamic> payload;
        try {
          final decoded = jsonDecode((r['payload'] ?? '{}').toString());
          if (decoded is! Map) continue;
          payload = Map<String, dynamic>.from(decoded);
        } catch (_) {
          continue;
        }
        final gid = (payload['global_id'] ?? '').toString().trim();
        if (gid.isEmpty) continue;

        final pragma = await txn.rawQuery('PRAGMA table_info($table)');
        final localCols = pragma
            .map((e) => (e['name'] ?? '').toString())
            .where((s) => s.isNotEmpty)
            .toSet();
        if (!localCols.contains('global_id')) continue;

        final filtered = <String, dynamic>{};
        for (final e in payload.entries) {
          if (e.key == 'id') continue;
          if (!localCols.contains(e.key)) continue;
          filtered[e.key] = e.value;
        }
        filtered['global_id'] = gid;

        if (op == 'DELETE') {
          if (localCols.contains('deletedAt')) {
            filtered['deletedAt'] =
                filtered['deletedAt'] ??
                DateTime.now().toUtc().toIso8601String();
            final existing = await txn.query(
              table,
              columns: ['id'],
              where: 'global_id = ?',
              whereArgs: [gid],
              limit: 1,
            );
            if (existing.isEmpty) {
              await txn.insert(
                table,
                filtered,
                conflictAlgorithm: ConflictAlgorithm.replace,
              );
            } else {
              await txn.update(
                table,
                filtered,
                where: 'global_id = ?',
                whereArgs: [gid],
              );
            }
          } else {
            await txn.delete(table, where: 'global_id = ?', whereArgs: [gid]);
          }
          continue;
        }

        final existing = await txn.query(
          table,
          columns: ['id'],
          where: 'global_id = ?',
          whereArgs: [gid],
          limit: 1,
        );
        if (existing.isEmpty) {
          await txn.insert(
            table,
            filtered,
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        } else {
          await txn.update(
            table,
            filtered,
            where: 'global_id = ?',
            whereArgs: [gid],
          );
        }
      }
    });
  }

  /// للاختبارات: دمج لقطة واردة (مثل سحب السحابة) دون شبكة.
  @visibleForTesting
  Future<void> importSnapshotForTesting(Map<String, dynamic> payload) =>
      _importSnapshot(payload);

  /// للاختبارات: الخطوة التي تلي الاستيراد في السحب الحقيقي (البند 1.8).
  @visibleForTesting
  Future<void> skipEchoPushIfNothingNewForTesting({
    required String userId,
    required Map<String, dynamic> payload,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await _skipEchoPushIfNothingNew(
      userId: userId,
      payload: payload,
      prefs: prefs,
    );
  }

  /// للاختبارات: إعادة تطبيق الطابور غير المرفوع.
  @visibleForTesting
  Future<void> reapplyUnpushedSyncQueueMutationsForTesting(Database db) =>
      _reapplyUnpushedSyncQueueMutations(db);

  /// للاختبارات: مسار رفع اللقطة (RPC + حلقة تعارض).
  @visibleForTesting
  Future<bool> pushSnapshotForTesting({
    required String userId,
    bool forcePush = true,
  }) => _pushSnapshot(userId: userId, forcePush: forcePush);

  /// للاختبارات: فلترة أجزاء اللقطة حسب upload_id.
  @visibleForTesting
  static List<Map<String, dynamic>> filterChunksByUploadId({
    required List<Map<String, dynamic>> rows,
    required String? uploadId,
  }) {
    if (uploadId == null || uploadId.isEmpty) return rows;
    return rows.where((r) {
      final rowUpload = (r['upload_id'] ?? '').toString();
      if (rowUpload.isEmpty) return true; // صف قديم بلا العمود
      return rowUpload == uploadId;
    }).toList();
  }

  String _prefsKeyPendingIdempotencyKey(String userId) =>
      '$_prefPendingIdempotencyKeyPrefix$userId';

  Future<String> _getOrCreatePendingIdempotencyKey({
    required SharedPreferences prefs,
    required String userId,
  }) async {
    final k = _prefsKeyPendingIdempotencyKey(userId);
    final existing = (prefs.getString(k) ?? '').trim();
    if (existing.isNotEmpty) return existing;
    final created = '${DateTime.now().millisecondsSinceEpoch}-$userId';
    await prefs.setString(k, created);
    return created;
  }

  Future<void> _clearPendingIdempotencyKey({
    required SharedPreferences prefs,
    required String userId,
  }) async {
    await prefs.remove(_prefsKeyPendingIdempotencyKey(userId));
  }

  Future<Uint8List> _gzipSnapshotUtf8Bytes(Uint8List raw) async {
    const isolateThreshold = 512 * 1024;
    if (raw.length >= isolateThreshold) {
      return compute(gzipSnapshotUtf8, raw);
    }
    return gzipSnapshotUtf8(raw);
  }

  Future<List<Map<String, dynamic>>> _readSyncTableRows(
    Database db,
    String table,
  ) async {
    final colsInfo = await db.rawQuery('PRAGMA table_info($table)');
    // التقسيم بالصفحات يحتاج معرّفاً رقمياً؛ جدول معرّفه نص يُقرأ مرة واحدة.
    final hasId = colsInfo.any(
      (c) =>
          (c['name'] ?? '').toString() == 'id' &&
          (c['type'] ?? '').toString().toUpperCase().contains('INT'),
    );
    if (!hasId) {
      final rows = await db.query(table);
      return rows
          .map((r) => r.map((k, v) => MapEntry(k, _normalizeValue(v))))
          .toList();
    }
    const pageSize = 500;
    final out = <Map<String, dynamic>>[];
    var afterId = 0;
    while (true) {
      final rows = await db.query(
        table,
        where: 'id > ?',
        whereArgs: [afterId],
        orderBy: 'id ASC',
        limit: pageSize,
      );
      if (rows.isEmpty) break;
      for (final r in rows) {
        out.add(r.map((k, v) => MapEntry(k, _normalizeValue(v))));
        final raw = r['id'];
        final id = raw is num ? raw.toInt() : int.tryParse('$raw') ?? 0;
        if (id > afterId) afterId = id;
      }
      if (rows.length < pageSize) break;
    }
    return out;
  }

  /// بناء JSON اللقطة جدولًا بجدول لتقليل ذروة الذاكرة (R8).
  Future<Uint8List> _buildSnapshotPayloadUtf8Bytes({
    required Database db,
    required Set<String> changedTables,
  }) async {
    final sortedTables = (await _listSyncTables(
      db,
    )).where(changedTables.contains).toList()..sort();
    final takenAt = DateTime.now().toUtc().toIso8601String();
    final b = BytesBuilder(copy: false);
    void write(String chunk) => b.add(utf8.encode(chunk));

    write('{');
    write('"takenAt":${jsonEncode(takenAt)},');
    write('"schemaVersion":$_snapshotSchemaVersion,');
    write('"tableCount":${sortedTables.length},');
    write('"changedTables":${jsonEncode(sortedTables)},');
    write('"replaceTables":[],');
    write('"tables":{');

    var firstTable = true;
    for (final table in sortedTables) {
      var rows = await _readSyncTableRows(db, table);
      if (SyncSafety.enabled && table == 'service_orders') {
        rows = await _withServiceOrderLinkGlobalIds(db, rows);
      }
      if (SyncSafety.enabled && table == 'cash_ledger') {
        final refs = await db.query('invoices', columns: ['id', 'global_id']);
        final gids = {for (final r in refs) r['id']: r['global_id']};
        rows = [
          for (final r in rows)
            {...r, 'invoice_global_id': gids[r['invoiceId']]},
        ];
      }
      if (!firstTable) write(',');
      firstTable = false;
      write('${jsonEncode(table)}:${jsonEncode(rows)}');
    }
    write('}}');
    return b.toBytes();
  }

  Future<List<Map<String, dynamic>>> _withServiceOrderLinkGlobalIds(
    Database db,
    List<Map<String, dynamic>> rows,
  ) async {
    Future<Map<Object?, Object?>> gids(String table) async {
      final refs = await db.query(table, columns: ['id', 'global_id']);
      return {for (final r in refs) r['id']: r['global_id']};
    }

    final invoices = await gids('invoices');
    final customers = await gids('customers');
    return [
      for (final r in rows)
        {
          ...r,
          'invoice_global_id': invoices[r['invoiceId']],
          'customer_global_id': customers[r['customerId']],
        },
    ];
  }

  Future<Map<String, dynamic>?> _fetchChunkedPayload({
    required String userId,
    required String syncId,
    required String encoding,
    String? uploadId,
  }) async {
    final client = Supabase.instance.client;
    // مسارات جديدة: فلترة بـ upload_id. القديم: sync_id فقط.
    late final List<dynamic> rows;
    if (uploadId != null && uploadId.isNotEmpty) {
      rows = await client
          .from(_snapshotChunksTable)
          .select('chunk_index,chunk_data,upload_id')
          .eq('user_id', userId)
          .eq('upload_id', uploadId)
          .order('chunk_index', ascending: true);
    } else {
      rows = await client
          .from(_snapshotChunksTable)
          .select('chunk_index,chunk_data')
          .eq('user_id', userId)
          .eq('sync_id', syncId)
          .order('chunk_index', ascending: true);
    }
    if (rows.isEmpty) return null;
    // تجاهل صريح لأي جزء بـ upload_id أجنبي إن وُجد العمود في الصفوف.
    final filtered = <Map<String, dynamic>>[];
    for (final r in rows.whereType<Map<String, dynamic>>()) {
      if (uploadId != null && uploadId.isNotEmpty) {
        final rowUpload = (r['upload_id'] ?? '').toString();
        if (rowUpload.isNotEmpty && rowUpload != uploadId) continue;
      }
      filtered.add(r);
    }
    if (filtered.isEmpty) return null;
    const isolateThreshold = 512 * 1024;
    if (encoding == 'gzip-bytechunks-base64-v2') {
      final gzBuilder = BytesBuilder(copy: false);
      for (final r in filtered) {
        final chunkData = (r['chunk_data'] ?? '').toString();
        if (chunkData.isEmpty) continue;
        gzBuilder.add(base64Decode(chunkData));
      }
      final gzBytes = gzBuilder.toBytes();
      if (gzBytes.isEmpty) return null;
      try {
        if (gzBytes.length >= isolateThreshold) {
          return await compute(gzipBytesDecodeSnapshotJson, gzBytes);
        }
        return gzipBytesDecodeSnapshotJson(gzBytes);
      } catch (e, st) {
        AppLogger.error('CloudSync', 'فشل فك لقطة chunked (v2)', e, st);
        return null;
      }
    }

    final b = StringBuffer();
    for (final r in filtered) {
      b.write((r['chunk_data'] ?? '').toString());
    }
    final text = b.toString();
    if (text.isEmpty) return null;
    try {
      if (text.length >= isolateThreshold) {
        return await compute(gzipBase64DecodeSnapshotJson, text);
      }
      return gzipBase64DecodeSnapshotJson(text);
    } catch (e, st) {
      AppLogger.error('CloudSync', 'فشل فك لقطة chunked', e, st);
      return null;
    }
  }

  Future<void> _importSnapshot(Map<String, dynamic> payload) async {
    final db = await _dbHelper.database;
    final tables = payload['tables'];
    if (tables is! Map<String, dynamic>) return;
    final replaceTablesRaw = payload['replaceTables'];
    final replaceTables = <String>{
      if (replaceTablesRaw is List)
        ...replaceTablesRaw.map((e) => e.toString()).where((e) => e.isNotEmpty),
    };
    if (tables.containsKey('user_profiles')) {
      final rawProfiles = tables['user_profiles'];
      if (rawProfiles is List && rawProfiles.isNotEmpty) {
        // لا نستبدل user_profiles بالكامل — id محلي يختلف بين الأجهزة
        // والدمج عبر global_id يحافظ على موظفين أُنشئوا محلياً ولم يُرفعوا بعد.
      }
    }

    Future<List<Map<String, dynamic>>> readTable(String name) async {
      final raw = tables[name];
      if (raw is! List) return const [];
      return raw
          .whereType<Map>()
          .map(
            (e) => e.map(
              (key, value) => MapEntry(key.toString(), _normalizeValue(value)),
            ),
          )
          .toList();
    }

    // خط أساس كميات المخزون من اللقطة (ويب فقط — دمج حدثي بعد الاستيراد).
    final baselineQtyByProductGid = <String, double>{};
    final incomingInvoiceItemGids = <String>{};
    if (kIsWeb) {
      for (final row in await readTable('products')) {
        final gid = (row['global_id'] ?? '').toString().trim();
        if (gid.isEmpty) continue;
        baselineQtyByProductGid[gid] = (row['qty'] as num?)?.toDouble() ?? 0;
      }
      for (final row in await readTable('invoice_items')) {
        final gid = (row['global_id'] ?? '').toString().trim();
        if (gid.isNotEmpty) incomingInvoiceItemGids.add(gid);
      }
    }

    // ينشئ جدول شاهد الحذف قبل القراءة، ليستلم الجهاز حذف غيره ولو لم يحذف هو.
    if (SyncSafety.enabled) {
      await SyncTombstones.ensureTable(db);
      await StockLedger.ensureSchema(db);
    }
    final tableNames = await _listSyncTables(db);

    // في SQLite لا يُطبَّق تعطيل المفاتيح الأجنبية إذا وُضع PRAGMA داخل معاملة؛
    // يُتجاهل فيبقى التحقق مفعّلاً فيفشل استيراد جداول تابعة (مثل cash_ledger) قبل الآباء.
    await db.execute('PRAGMA foreign_keys = OFF');
    try {
      await db.transaction((txn) async {
        // Delta+Merge:
        // - لا نحذف كل البيانات المحلية.
        // - ندمج كل سجل حسب المفتاح الأساسي.
        // - عند التعارض: الأحدث (updatedAt/updated_at) يفوز.
        // - إذا وجد deletedAt/deleted_at نطبق حذف منطقي.
        // لقطات النسخ الأقدم لا تحمل invoice_global_id في قيود الصندوق. رقم
        // الفاتورة فيها محلي للجهاز الرافع، وفواتيره في اللقطة نفسها، فنستخرجه منها.
        List<Map<String, dynamic>>? cashRows;
        if (SyncSafety.enabled && tableNames.contains('cash_ledger')) {
          final invoiceGids = {
            for (final r in await readTable('invoices'))
              r['id']?.toString(): (r['global_id'] ?? '').toString(),
          };
          cashRows = [
            for (final r in await readTable('cash_ledger'))
              if ((r['invoice_global_id'] ?? '').toString().isEmpty &&
                  (invoiceGids[r['invoiceId']?.toString()] ?? '').isNotEmpty)
                {
                  ...r,
                  'invoice_global_id': invoiceGids[r['invoiceId']?.toString()],
                }
              else
                r,
          ];
        }
        // ما جاء من الخادم لا يُلتقط، فلا يرتد إليه (المرحلة 3).
        await ChangeCapture.setPaused(txn, true);
        await ChangeCapture.dropInstallSeed(txn);
        // الكمية تُحسب من الحركات بعد الدمج، فلا يكتب الدمج حركات.
        if (SyncSafety.enabled) await StockLedger.setPaused(txn, true);
        for (final table in tableNames) {
          final rows = table == 'cash_ledger' && cashRows != null
              ? cashRows
              : await readTable(table);
          if (replaceTables.contains(table)) {
            await txn.delete(table);
          }
          await _mergeTableRows(txn, table, rows);
        }
        if (SyncSafety.enabled && tableNames.contains('cash_ledger')) {
          await _relinkCashRowsToInvoices(
            txn,
            cashRows ?? await readTable('cash_ledger'),
          );
        }
        if (SyncSafety.enabled) {
          await _purgeOldCardTombstones(txn);
          await SyncTombstones.apply(txn);
          await SyncTombstones.purgeOld(txn);
        }
        // ويب فقط: إعادة احتساب qty من خط أساس اللقطة + بنود فاتورة محلية غير واردة.
        // المنصات الأصلية تبقى على حماية qty المحلية (أوفلاين أولاً).
        if (kIsWeb) {
          await _reconcileProductQtyFromSnapshotEvents(
            txn,
            baselineQtyByProductGid: baselineQtyByProductGid,
            incomingInvoiceItemGids: incomingInvoiceItemGids,
          );
        }
        if (SyncSafety.enabled) {
          await StockLedger.dropCompacted(txn);
          await StockLedger.ensureOpenings(txn);
          await StockLedger.recompute(txn);
          await StockLedger.setPaused(txn, false);
        }
        await applyUserProfilesIntoUsersTransaction(txn);
        await ChangeCapture.setPaused(txn, false);
      });
    } finally {
      await db.execute('PRAGMA foreign_keys = ON');
    }
    await _dbHelper.reconcileUserDirectoryAfterCloudImport();
    // بطاقات وصلت من جهاز قديم بلا ربط بسيارة، وأرقام السيارات بعد الدمج.
    try {
      await VehicleRegistry.ensureSchema(db);
      await VehicleRegistry.reconcile(db, always: true);
    } catch (e) {
      AppLogger.warn('CloudSync', 'vehicle reconcile after import failed: $e');
    }
    // المرحلة 5: للسجل فقط، حين تحمل التعديلات البيانات بين النسخ.
    if (DeltaSyncService.instance.active) {
      lastSnapshotDrift = await SnapshotDrift.check(db, payload);
    }
  }

  /// نتيجة آخر فحص انحراف بعد نسخة كاملة: الجدول وعدد الأسطر الموجودة هنا فقط.
  Map<String, int> lastSnapshotDrift = const {};

  /// بعد دمج اللقطة: qty = خط أساس السحابة + أثر بنود الفواتير المحلية غير الواردة في اللقطة.
  /// لا يعتمد على LWW لقيمة qty النهائية (هاتف↔ويب متزامن).
  Future<void> _reconcileProductQtyFromSnapshotEvents(
    Transaction txn, {
    required Map<String, double> baselineQtyByProductGid,
    required Set<String> incomingInvoiceItemGids,
  }) async {
    if (baselineQtyByProductGid.isEmpty) return;

    final localOnlyDeltas = <String, double>{};
    try {
      final eventRows = await txn.rawQuery('''
        SELECT
          ii.global_id AS item_gid,
          COALESCE(NULLIF(TRIM(ii.product_global_id), ''), p.global_id) AS product_gid,
          COALESCE(ii.baseQty, ii.quantity, 0) AS qty,
          i.type AS invoice_type,
          i.isReturned AS is_returned
        FROM invoice_items ii
        INNER JOIN invoices i ON i.id = ii.invoiceId
        LEFT JOIN products p ON p.id = ii.productId
        WHERE ii.global_id IS NOT NULL
          AND TRIM(ii.global_id) != ''
      ''');
      for (final row in eventRows) {
        final itemGid = (row['item_gid'] ?? '').toString().trim();
        if (itemGid.isEmpty || incomingInvoiceItemGids.contains(itemGid)) {
          continue;
        }
        final productGid = (row['product_gid'] ?? '').toString().trim();
        if (productGid.isEmpty) continue;
        if (!baselineQtyByProductGid.containsKey(productGid)) continue;

        final typeIdx = (row['invoice_type'] as num?)?.toInt() ?? 0;
        final isReturned = ((row['is_returned'] as num?)?.toInt() ?? 0) == 1;
        final qty = (row['qty'] as num?)?.toDouble() ?? 0;
        if (qty.abs() <= 1e-12) continue;

        // سندات غير مخزنية.
        if (typeIdx == InvoiceType.debtCollection.index ||
            typeIdx == InvoiceType.installmentCollection.index ||
            typeIdx == InvoiceType.supplierPayment.index) {
          continue;
        }

        final delta = isReturned ? qty : -qty;
        localOnlyDeltas[productGid] =
            (localOnlyDeltas[productGid] ?? 0) + delta;
      }
    } catch (e, st) {
      AppLogger.warn('CloudSync', 'stock event reconcile skipped: $e');
      if (kDebugMode) {
        AppLogger.error('CloudSync', 'stock event reconcile', e, st);
      }
      return;
    }

    for (final entry in baselineQtyByProductGid.entries) {
      final gid = entry.key;
      final next = entry.value + (localOnlyDeltas[gid] ?? 0);
      await txn.rawUpdate('UPDATE products SET qty = ? WHERE global_id = ?', [
        next,
        gid,
      ]);
    }
  }

  /// يربط [expenses.cashLedgerId] بقيد الصندوق المستورد عبر [global_id] (`{expense}_cash`).
  Future<void> _syncExpenseCashLedgerForeignKey(
    Transaction txn,
    Map<String, dynamic> expenseRow,
    Set<String> localCols,
  ) async {
    if (!localCols.contains('cashLedgerId') ||
        !localCols.contains('global_id')) {
      return;
    }
    final egid = (expenseRow['global_id'] ?? '').toString().trim();
    if (egid.isEmpty) return;
    final status = (expenseRow['status'] ?? '').toString();
    final affects = (expenseRow['affectsCash'] as num?)?.toInt() ?? 1;

    if (status != 'paid' || affects == 0) {
      await txn.update(
        'expenses',
        {'cashLedgerId': null},
        where: 'global_id = ?',
        whereArgs: [egid],
      );
      return;
    }

    final ledgerGid = '${egid}_cash';
    final led = await txn.query(
      'cash_ledger',
      columns: ['id'],
      where: 'global_id = ?',
      whereArgs: [ledgerGid],
      limit: 1,
    );
    if (led.isEmpty) return;
    final lid = led.first['id'] as int;
    await txn.update(
      'expenses',
      {'cashLedgerId': lid},
      where: 'global_id = ?',
      whereArgs: [egid],
    );
  }

  /// دمج البطاقات وبنودها بالمعرف العالمي، فلا يمس صف صفاً آخر يحمل رقمه المحلي.
  Future<bool> _mergeServiceRowByGlobalId({
    required Transaction txn,
    required String table,
    required Map<String, dynamic> incomingRaw,
    required Map<String, dynamic> incoming,
    required DateTime? deletedAt,
  }) async {
    final gid = (incoming['global_id'] ?? '').toString().trim();
    if (gid.isEmpty) return false;
    final local = await txn.query(
      table,
      where: 'global_id = ?',
      whereArgs: [gid],
      limit: 1,
    );
    // الحذف الوارد لا يزيل الصف: يبقى بتاريخ حذفه كما عند الجهاز الذي حذف،
    // فيُرفع مع اللقطة القادمة، ولا تعيده نسخة قديمة من جهاز لم يتزامن.
    // الأحدث يفوز بين الحذف والتعديل كأي تعديل آخر. يُزال بعد 90 يوماً.
    final row = Map<String, dynamic>.from(incoming)..remove('id');
    if (table == 'service_orders') {
      Future<void> relink(String column, String refTable, String gidKey) async {
        if (!row.containsKey(column)) return;
        final refGid = (incomingRaw[gidKey] ?? '').toString().trim();
        if (refGid.isNotEmpty) {
          final ref = await txn.query(
            refTable,
            columns: ['id'],
            where: 'global_id = ?',
            whereArgs: [refGid],
            limit: 1,
          );
          row[column] = ref.isEmpty ? null : ref.first['id'];
        } else if (local.isNotEmpty && local.first[column] != null) {
          // نسخة قديمة لا ترسل المعرف: رقمها المحلي لا يعني شيئاً هنا.
          row[column] = local.first[column];
        }
      }

      await relink('invoiceId', 'invoices', 'invoice_global_id');
      await relink('customerId', 'customers', 'customer_global_id');
    }
    if (local.isEmpty) {
      await txn.insert(table, row);
      return true;
    }
    if (_incomingWins(local.first, incomingRaw)) {
      await txn.update(
        table,
        row,
        where: 'id = ?',
        whereArgs: [local.first['id']],
      );
    }
    return true;
  }

  /// كتالوجات الزيوت والغسيل: المطابقة بالمعرّف العام، لا بالرقم المحلي.
  ///   * نفس المعرّف: الأحدث يفوز، والرقم المحلي يبقى.
  ///   * صنف بنفس المفتاح الطبيعي ومعرّف آخر (أضافه جهازان دون إنترنت): سطر
  ///     واحد، ويأخذ الجهازان المعرّف الأصغر فيتطابقان.
  ///   * صنف جديد: يُدرج برقمه إن كان الرقم فارغاً هنا، وإلا برقم جديد، فلا
  ///     يكتب فوق صنف آخر. الطلبات القديمة ما زالت تشير للرقم المحلي.
  ///   * الحذف منطقي (deletedAt) ويصل كأي تعديل.
  /// سطر بلا معرّف (جهاز لم يتحدث) يرجع للمسار القديم.
  Future<bool> _mergeCatalogByGlobalId({
    required Transaction txn,
    required String table,
    required Map<String, dynamic> incomingRaw,
    required Map<String, dynamic> incoming,
  }) async {
    final gid = (incoming['global_id'] ?? '').toString().trim();
    if (gid.isEmpty) return false;
    final row = Map<String, dynamic>.from(incoming)..remove('id');

    var local = await txn.query(
      table,
      where: 'global_id = ?',
      whereArgs: [gid],
      limit: 1,
    );
    if (local.isEmpty) {
      final natural = CatalogIdentity.naturalWhere(table, incoming);
      if (natural != null) {
        final (where, args) = natural;
        local = await txn.query(
          table,
          where: where,
          whereArgs: args,
          orderBy: 'deletedAt IS NOT NULL, id',
          limit: 1,
        );
      }
    }

    if (local.isEmpty) {
      final id = (incoming['id'] as num?)?.toInt();
      if (id != null) {
        final taken = await txn.query(
          table,
          columns: ['id'],
          where: 'id = ?',
          whereArgs: [id],
          limit: 1,
        );
        if (taken.isEmpty) row['id'] = id;
      }
      try {
        await txn.insert(table, row);
      } on DatabaseException catch (e) {
        // تعارض مع فهرس محلي آخر: يبقى المحلي، والسطر يصل مع اللقطة القادمة.
        AppLogger.warn('CloudSync', 'catalog insert $table skipped: $e');
      }
      return true;
    }

    final current = local.first;
    final currentGid = (current['global_id'] ?? '').toString().trim();
    final winnerGid = currentGid.isEmpty || gid.compareTo(currentGid) < 0
        ? gid
        : currentGid;
    final update = _incomingWins(current, incomingRaw)
        ? row
        : <String, dynamic>{};
    update['global_id'] = winnerGid;
    try {
      await txn.update(
        table,
        update,
        where: 'id = ?',
        whereArgs: [current['id']],
      );
    } on DatabaseException catch (e) {
      // اسم جديد يطابق صنفاً آخر هنا: يبقى المحلي حتى يُحل يدوياً.
      AppLogger.warn('CloudSync', 'catalog update $table skipped: $e');
    }
    return true;
  }

  /// يطبّق تعديلات ملتقطة من جهاز آخر (المرحلة 3، وتستعملها المرحلة 4).
  ///
  /// نفس دمج النسخة الكاملة (`_mergeTableRows`)، داخل معاملة واحدة والالتقاط
  /// متوقف، فلا يرتد شيء. الحذف بالمفتاح نفسه. التعديلات المتتالية على جدول
  /// واحد تُدمج دفعة واحدة بترتيب وصولها.
  ///
  /// [cursor] مؤشر الاستلام بعد هذه الدفعة، يُكتب داخل المعاملة نفسها.
  Future<void> applyCapturedChanges(
    List<CapturedChange> changes, {
    ({int lastSeq, int generation})? cursor,
  }) async {
    if (changes.isEmpty && cursor == null) return;
    final db = await _dbHelper.database;
    await db.transaction((txn) async {
      if (cursor != null) {
        await ChangeCapture.writeCursor(
          txn,
          lastSeq: cursor.lastSeq,
          generation: cursor.generation,
        );
      }
      if (changes.isEmpty) return;
      await ChangeCapture.setPaused(txn, true);
      if (SyncSafety.enabled) await StockLedger.setPaused(txn, true);
      final keyCols = <String, String?>{};
      final tables = {
        for (final r in await txn.rawQuery(
          "SELECT name FROM sqlite_master WHERE type = 'table'",
        ))
          (r['name'] ?? '').toString(),
      };
      var i = 0;
      while (i < changes.length) {
        final c = changes[i];
        if (!SyncTables.isCaptured(c.table) || !tables.contains(c.table)) {
          i++;
          continue;
        }
        final col = keyCols.containsKey(c.table)
            ? keyCols[c.table]
            : (keyCols[c.table] = await ChangeCapture.keyColumn(txn, c.table));
        // جدول مفتاحه رقم محلي هنا: لا يُطبَّق تعديل بمفتاح جهاز آخر. النسخة
        // الكاملة تحمله.
        if (col == null) {
          i++;
          continue;
        }
        if (c.op == 'D') {
          // صف الإعدادات الوحيد لا يحذفه جهاز آخر.
          if (!ChangeCapture.singletonTables.contains(c.table)) {
            await txn.delete(c.table, where: '$col = ?', whereArgs: [c.key]);
          }
          i++;
          continue;
        }
        final run = <Map<String, dynamic>>[];
        while (i < changes.length &&
            changes[i].table == c.table &&
            changes[i].op == 'U') {
          run.add(Map<String, dynamic>.from(changes[i].row!));
          i++;
        }
        await _mergeTableRows(txn, c.table, run);
      }
      if (SyncSafety.enabled) {
        await StockLedger.ensureOpenings(txn);
        await StockLedger.recompute(txn);
        await StockLedger.setPaused(txn, false);
      }
      await ChangeCapture.setPaused(txn, false);
    });
  }

  /// سجلا النشاط والتدقيق: إضافة فقط، بالمعرّف العام (المرحلة 2).
  ///   * سطر موجود هنا بمعرّفه: لا شيء، فالسجل لا يُعدَّل.
  ///   * سطر جديد: يُدرج برقمه إن كان فارغاً هنا، وإلا برقم جديد، فلا يكتب
  ///     فوق سطر آخر أخذ الرقم نفسه على هذا الجهاز.
  ///   * سطر بلا معرّف (جهاز لم يتحدث): يُحسب معرّفه من قيمه الأصلية.
  ///   * تدقيق أقدم من 90 يوماً: لا يعود بعد أن نظّفه هذا الجهاز.
  Future<bool> _mergeLogByGlobalId({
    required Transaction txn,
    required String table,
    required Map<String, dynamic> incomingRaw,
    required Map<String, dynamic> incoming,
  }) async {
    var gid = (incoming['global_id'] ?? '').toString().trim();
    if (gid.isEmpty) gid = LogIdentity.idFor(table, incomingRaw) ?? '';
    if (gid.isEmpty) return false;

    if (table == 'business_audit_events') {
      final at = (incomingRaw['created_at'] ?? '').toString();
      final cutoff = DateTime.now()
          .subtract(const Duration(days: 90))
          .toIso8601String();
      if (at.isNotEmpty && at.compareTo(cutoff) < 0) return true;
    }

    final known = await txn.query(
      table,
      columns: ['id'],
      where: 'global_id = ?',
      whereArgs: [gid],
      limit: 1,
    );
    if (known.isNotEmpty) return true;

    final row = Map<String, dynamic>.from(incoming)
      ..remove('id')
      ..['global_id'] = gid;
    final id = (incoming['id'] as num?)?.toInt();
    if (id != null) {
      final taken = await txn.query(
        table,
        columns: ['id'],
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      if (taken.isEmpty) row['id'] = id;
    }
    try {
      await txn.insert(table, row);
    } on DatabaseException catch (e) {
      AppLogger.warn('CloudSync', 'log insert $table skipped: $e');
    }
    return true;
  }

  /// البطاقة المحذوفة تبقى 90 يوماً ليصل حذفها إلى كل جهاز، ثم تُزال من
  /// الجهاز، فتخرج من لقطته التالية.
  static const cardTombstoneDays = 90;

  /// تنظيف قبل الرفع يجريه كل جهاز بنفسه: شواهد الحذف القديمة، وضغط حركات
  /// المخزون الأقدم من 90 يوماً. لا يُلتقط، وإلا أُرسل حذف آلاف الحركات إلى
  /// كل الأجهزة. داخل معاملة، فلا يضيع التقاط بيع يحدث في اللحظة نفسها.
  @visibleForTesting
  Future<void> runLocalCleanup(Database db) => db.transaction((txn) async {
    await ChangeCapture.setPaused(txn, true);
    await _purgeOldCardTombstones(txn);
    await SyncTombstones.purgeOld(txn);
    await StockLedger.ensureSchema(txn);
    await StockLedger.ensureOpenings(txn);
    await StockLedger.compact(txn);
    await ChangeCapture.setPaused(txn, false);
  });

  Future<void> _purgeOldCardTombstones(DatabaseExecutor txn) async {
    final cutoff = DateTime.now()
        .toUtc()
        .subtract(const Duration(days: cardTombstoneDays))
        .toIso8601String();
    for (final table in const ['service_order_items', 'service_orders']) {
      final cols = await txn.rawQuery('PRAGMA table_info($table)');
      if (!cols.any((c) => c['name'] == 'deletedAt')) continue;
      await txn.delete(
        table,
        where:
            "deletedAt IS NOT NULL AND TRIM(deletedAt) <> '' "
            'AND deletedAt < ?',
        whereArgs: [cutoff],
      );
    }
  }

  /// رقم الفاتورة محلي، فيُربط القيد بفاتورته بعد دمج الفواتير على هذا الجهاز.
  Future<void> _relinkCashRowsToInvoices(
    Transaction txn,
    List<Map<String, dynamic>> incoming,
  ) async {
    final linked = incoming.where(
      (r) => (r['invoice_global_id'] ?? '').toString().isNotEmpty,
    );
    if (linked.isEmpty) return;
    final invoices = await txn.query('invoices', columns: ['id', 'global_id']);
    final invoiceIds = {for (final r in invoices) r['global_id']: r['id']};
    final cash = await txn.query(
      'cash_ledger',
      columns: ['global_id', 'invoiceId'],
    );
    final current = {for (final r in cash) r['global_id']: r['invoiceId']};
    for (final r in linked) {
      final target = invoiceIds[r['invoice_global_id']];
      final gid = r['global_id'];
      if (target == null || !current.containsKey(gid)) continue;
      if (current[gid] == target) continue;
      await txn.update(
        'cash_ledger',
        {'invoiceId': target},
        where: 'global_id = ?',
        whereArgs: [gid],
      );
    }
  }

  /// دمج [cash_ledger] عبر [global_id] (مزامنة لقطة + طابور).
  Future<bool> _mergeCashLedgerByGlobalId({
    required Transaction txn,
    required Map<String, dynamic> incomingRaw,
    required Map<String, dynamic> incoming,
    required Set<String> localCols,
    required DateTime? deletedAt,
    required List<String> pkCols,
  }) async {
    const table = 'cash_ledger';
    var gid = (incoming['global_id'] ?? '').toString().trim();
    if (gid.isEmpty && SyncSafety.enabled) {
      // قيد من نسخة قديمة بلا معرف: كل جهاز جديد يحسب له المعرف نفسه.
      gid = SyncSafety.cashGlobalId(incoming);
      incoming['global_id'] = gid;
    }
    if (gid.isEmpty) return false;

    final localMatches = await txn.query(
      table,
      where: 'global_id = ?',
      whereArgs: [gid],
      limit: 1,
    );

    if (deletedAt != null) {
      await txn.delete(table, where: 'global_id = ?', whereArgs: [gid]);
      return true;
    }

    // المرتجع: الرقم المحلي للأصل يختلف بين الأجهزة — يُعاد ربطه بالمعرّف العالمي.
    if (localCols.contains('originalInvoiceGlobalId')) {
      await remapReturnOriginalInvoiceId(txn, incoming);
    }

    if (localMatches.isEmpty && SyncSafety.enabled) {
      // القيد نفسه بمعرف آخر أعطته نسخة قديمة: لا نضيفه مرة ثانية.
      final twins = await txn.query(
        table,
        where: 'createdAt = ? AND transactionType = ? AND deleted_at IS NULL',
        whereArgs: [incoming['createdAt'], incoming['transactionType']],
      );
      final key = SyncSafety.cashContentKey(incoming);
      // فاتورتان مختلفتان في الثانية نفسها وبالمبلغ نفسه ليستا قيداً واحداً
      // (ضاع قيد 700,000 دينار بهذا في دمج لقطة حقيقية). يبقى توأماً إن لم
      // نستطع التمييز، كما كان.
      final inInvoiceId = incoming['invoiceId'];
      final inInvoiceGid = (incomingRaw['invoice_global_id'] ?? '')
          .toString()
          .trim();
      // يبقى من التوأمين صاحب أصغر معرف، فتحمل كل الأجهزة النسخة نفسها
      // ويصل حذفها لاحقاً إلى الجميع.
      Future<bool> keepSmallerId(Map<String, dynamic> t) async {
        final tGid = (t['global_id'] ?? '').toString();
        if (tGid.isNotEmpty && gid.compareTo(tGid) < 0) {
          await txn.update(
            table,
            {'global_id': gid},
            where: 'id = ?',
            whereArgs: [t['id']],
          );
        }
        return true;
      }

      for (final t in twins.where((t) => SyncSafety.cashContentKey(t) == key)) {
        final tInvoiceId = t['invoiceId'];
        if (tInvoiceId == null || inInvoiceId == null) return keepSmallerId(t);
        if (tInvoiceId.toString() == inInvoiceId.toString()) {
          return keepSmallerId(t);
        }
        if (inInvoiceGid.isEmpty) return keepSmallerId(t);
        final inv = await txn.query(
          'invoices',
          columns: ['global_id'],
          where: 'id = ?',
          whereArgs: [tInvoiceId],
          limit: 1,
        );
        final tGid = inv.isEmpty
            ? ''
            : (inv.first['global_id'] ?? '').toString();
        if (tGid == inInvoiceGid) return keepSmallerId(t);
      }
    }

    if (localMatches.isEmpty) {
      final toInsert = Map<String, dynamic>.from(incoming)..remove('id');
      if (localCols.contains('workShiftId')) {
        final wsg =
            (incomingRaw['work_shift_global_id'] ??
                    incoming['work_shift_global_id'] ??
                    '')
                .toString()
                .trim();
        if (wsg.isNotEmpty) {
          final ws = await txn.query(
            'work_shifts',
            columns: ['id'],
            where: 'global_id = ?',
            whereArgs: [wsg],
            limit: 1,
          );
          if (ws.isNotEmpty) {
            toInsert['workShiftId'] = ws.first['id'];
          }
        }
      }
      await txn.insert(
        table,
        toInsert,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      return true;
    }

    final current = localMatches.first;
    // cash_ledger حركة مالية immutable:
    // لا نسمح لـ LWW باستبدال المبلغ/النوع/الوصف لقيد موجود.
    // المسموح فقط: إكمال حقول الربط الناقصة (مثل workShiftId/actor/shiftOwner).
    final merged = Map<String, dynamic>.from(current);

    // أسماء أعمدة الربط القابلة للإثراء فقط.
    final enrichableCols = <String>{
      'workShiftId',
      'actorUserId',
      'shiftOwnerUserId',
    };

    for (final col in enrichableCols) {
      if (!localCols.contains(col)) continue;
      final currentVal = current[col];
      final incomingVal = incoming[col];
      final canFill =
          currentVal == null || (currentVal is num && currentVal.toInt() == 0);
      if (canFill && incomingVal != null) {
        merged[col] = incomingVal;
      }
    }

    if (localCols.contains('workShiftId')) {
      final wsg =
          (incomingRaw['work_shift_global_id'] ??
                  incoming['work_shift_global_id'] ??
                  '')
              .toString()
              .trim();
      final currentWs = (current['workShiftId'] as num?)?.toInt() ?? 0;
      if (currentWs <= 0 && wsg.isNotEmpty) {
        final ws = await txn.query(
          'work_shifts',
          columns: ['id'],
          where: 'global_id = ?',
          whereArgs: [wsg],
          limit: 1,
        );
        if (ws.isNotEmpty) {
          merged['workShiftId'] = ws.first['id'];
        }
      }
    }

    // لا نسمح لأي تحديثات إن لم تتغير حقول الإثراء.
    var changed = false;
    for (final e in merged.entries) {
      if (current[e.key] != e.value) {
        changed = true;
        break;
      }
    }
    if (!changed) return true;

    merged['id'] = current['id'];
    await txn.insert(
      table,
      merged,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    return true;
  }

  /// أعمدة لا يُسمح لـ LWW باستبدالها بعد إنشاء السجل محلياً (تُشتق من أحداث مالية).
  static const Set<String> _partyBalanceProtectedCols = {
    'balance',
    'loyaltyPoints',
  };

  static const Set<String> _productStockProtectedCols = {'qty', 'store_qty'};

  /// دمج عملاء/موردين: LWW للبيانات الوصفية فقط — لا يُستبدل الرصيد/النقاط محلياً.
  Future<bool> _mergePartyMasterByGlobalId({
    required Transaction txn,
    required String table,
    required Map<String, dynamic> incomingRaw,
    required Map<String, dynamic> incoming,
    required Set<String> localCols,
    required DateTime? deletedAt,
    required List<String> pkCols,
  }) async {
    final gid = (incoming['global_id'] ?? '').toString().trim();
    if (gid.isEmpty) return false;

    final localMatches = await txn.query(
      table,
      where: 'global_id = ?',
      whereArgs: [gid],
      limit: 1,
    );

    if (deletedAt != null) {
      await txn.delete(table, where: 'global_id = ?', whereArgs: [gid]);
      return true;
    }

    if (localMatches.isEmpty) {
      final toInsert = Map<String, dynamic>.from(incoming)..remove('id');
      await txn.insert(
        table,
        toInsert,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      return true;
    }

    final current = localMatches.first;
    if (!_incomingWins(current, incomingRaw)) {
      return true;
    }

    final merged = Map<String, dynamic>.from(incoming);
    for (final c in pkCols) {
      merged[c] = current[c];
    }
    for (final col in _partyBalanceProtectedCols) {
      if (!localCols.contains(col)) continue;
      merged[col] = current[col];
    }
    await txn.insert(
      table,
      merged,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    return true;
  }

  /// دمج منتج: LWW للوصف/الأسعار — لا يُستبدل [qty] لقيد موجود (مخزون عبر حركات).
  Future<bool> _mergeProductsByGlobalId({
    required Transaction txn,
    required Map<String, dynamic> incomingRaw,
    required Map<String, dynamic> incoming,
    required Set<String> localCols,
    required DateTime? deletedAt,
    required List<String> pkCols,
  }) async {
    const table = 'products';
    final gid = (incoming['global_id'] ?? '').toString().trim();
    if (gid.isEmpty) return false;

    final localMatches = await txn.query(
      table,
      where: 'global_id = ?',
      whereArgs: [gid],
      limit: 1,
    );

    if (deletedAt != null) {
      await txn.delete(table, where: 'global_id = ?', whereArgs: [gid]);
      return true;
    }

    if (localMatches.isEmpty) {
      final toInsert = Map<String, dynamic>.from(incoming)..remove('id');
      await txn.insert(
        table,
        toInsert,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      return true;
    }

    final current = localMatches.first;
    if (!_incomingWins(current, incomingRaw)) {
      return true;
    }

    final merged = Map<String, dynamic>.from(incoming);
    for (final c in pkCols) {
      merged[c] = current[c];
    }
    // لا LWW على qty النهائي — يُعاد الاحتساب بعد الاستيراد من خط الأساس + بنود محلية.
    for (final col in _productStockProtectedCols) {
      if (!localCols.contains(col)) continue;
      merged[col] = current[col];
    }
    await txn.insert(
      table,
      merged,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    return true;
  }

  /// دمج جداول Master بسيطة عبر [global_id] + LWW على الطوابع الزمنية.
  Future<bool> _mergeSimpleTableByGlobalId({
    required Transaction txn,
    required String table,
    required Map<String, dynamic> incomingRaw,
    required Map<String, dynamic> incoming,
    required Set<String> localCols,
    required DateTime? deletedAt,
    required List<String> pkCols,
  }) async {
    final gid = (incoming['global_id'] ?? '').toString().trim();
    if (gid.isEmpty) return false;

    final localMatches = await txn.query(
      table,
      where: 'global_id = ?',
      whereArgs: [gid],
      limit: 1,
    );

    if (deletedAt != null) {
      await txn.delete(table, where: 'global_id = ?', whereArgs: [gid]);
      return true;
    }

    if (localMatches.isEmpty) {
      final toInsert = Map<String, dynamic>.from(incoming)..remove('id');
      await txn.insert(
        table,
        toInsert,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      return true;
    }

    final current = localMatches.first;
    if (!_incomingWins(current, incomingRaw)) {
      return true;
    }

    final merged = Map<String, dynamic>.from(incoming);
    for (final c in pkCols) {
      merged[c] = current[c];
    }
    await txn.insert(
      table,
      merged,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    return true;
  }

  Future<bool> _mergeWorkShiftsByGlobalId({
    required Transaction txn,
    required Map<String, dynamic> incomingRaw,
    required Map<String, dynamic> incoming,
    required Set<String> localCols,
    required DateTime? deletedAt,
    required List<String> pkCols,
  }) async {
    return _mergeSimpleTableByGlobalId(
      txn: txn,
      table: 'work_shifts',
      incomingRaw: incomingRaw,
      incoming: incoming,
      localCols: localCols,
      deletedAt: deletedAt,
      pkCols: pkCols,
    );
  }

  /// دمج مصروف/تصنيف عبر [global_id] لتفادي تكرار الصف بعد مزامنة الطابور ثم لقطة لاحقة.
  Future<bool> _mergeExpenseEntityByGlobalId({
    required Transaction txn,
    required String table,
    required Map<String, dynamic> incomingRaw,
    required Map<String, dynamic> incoming,
    required Set<String> localCols,
    required DateTime? deletedAt,
    required List<String> pkCols,
  }) async {
    final gid = (incoming['global_id'] ?? '').toString().trim();
    if (gid.isEmpty) return false;

    final localMatches = await txn.query(
      table,
      where: 'global_id = ?',
      whereArgs: [gid],
      limit: 1,
    );

    if (deletedAt != null) {
      if (table == 'expenses') {
        await txn.delete(
          'cash_ledger',
          where: 'global_id = ?',
          whereArgs: ['${gid}_cash'],
        );
      }
      await txn.delete(table, where: 'global_id = ?', whereArgs: [gid]);
      return true;
    }

    if (localMatches.isEmpty) {
      final toInsert = Map<String, dynamic>.from(incoming);
      toInsert.remove('id');
      if (table == 'expenses') {
        if (localCols.contains('cashLedgerId')) {
          toInsert['cashLedgerId'] = null;
        }
        final cg =
            (incomingRaw['category_global_id'] ??
                    incoming['category_global_id'] ??
                    '')
                .toString()
                .trim();
        if (cg.isNotEmpty && localCols.contains('categoryId')) {
          final cats = await txn.query(
            'expense_categories',
            columns: ['id'],
            where: 'global_id = ?',
            whereArgs: [cg],
            limit: 1,
          );
          if (cats.isNotEmpty) {
            toInsert['categoryId'] = cats.first['id'];
          }
        }
      }
      await txn.insert(
        table,
        toInsert,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      if (table == 'expenses') {
        await _syncExpenseCashLedgerForeignKey(txn, toInsert, localCols);
      }
      return true;
    }

    final current = localMatches.first;
    if (!_incomingWins(current, incomingRaw)) {
      return true;
    }

    final merged = Map<String, dynamic>.from(incoming);
    for (final c in pkCols) {
      merged[c] = current[c];
    }
    if (table == 'expenses') {
      final localStatus = (current['status'] ?? '')
          .toString()
          .trim()
          .toLowerCase();
      if (localStatus == 'paid') {
        for (final col in const [
          'amount',
          'amountFils',
          'status',
          'affectsCash',
        ]) {
          if (localCols.contains(col)) {
            merged[col] = current[col];
          }
        }
      }
      if (localCols.contains('cashLedgerId')) {
        merged['cashLedgerId'] = current['cashLedgerId'];
      }
      final cg =
          (incomingRaw['category_global_id'] ??
                  incoming['category_global_id'] ??
                  '')
              .toString()
              .trim();
      if (cg.isNotEmpty && localCols.contains('categoryId')) {
        final cats = await txn.query(
          'expense_categories',
          columns: ['id'],
          where: 'global_id = ?',
          whereArgs: [cg],
          limit: 1,
        );
        if (cats.isNotEmpty) {
          merged['categoryId'] = cats.first['id'];
        }
      }
    }
    await txn.insert(
      table,
      merged,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    if (table == 'expenses') {
      await _syncExpenseCashLedgerForeignKey(txn, merged, localCols);
    }
    return true;
  }

  // PR-1 (roadmap_phase2_execution_v1 §4): merge محمي للفواتير.
  // يستبدل LWW الأعمى بسياسة freeze على الإجماليات + max على advancePayment.
  // ⚠️ Caveat §2.1: max() حماية تكتيكية — راجع invoice_merge_policy.dart.
  Future<bool> _mergeInvoicesByGlobalId({
    required Transaction txn,
    required Map<String, dynamic> incomingRaw,
    required Map<String, dynamic> incoming,
    required Set<String> localCols,
    required DateTime? deletedAt,
    required List<String> pkCols,
  }) async {
    const table = 'invoices';
    final gid = (incomingRaw['global_id'] ?? incoming['global_id'] ?? '')
        .toString()
        .trim();
    if (gid.isEmpty) return false;

    final localMatches = await txn.query(
      table,
      where: 'global_id = ?',
      whereArgs: [gid],
      limit: 1,
    );

    if (deletedAt != null) {
      await txn.delete(table, where: 'global_id = ?', whereArgs: [gid]);
      return true;
    }

    if (localMatches.isEmpty) {
      final toInsert = Map<String, dynamic>.from(incoming)..remove('id');
      final newId = await txn.insert(
        table,
        toInsert,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      // أصلٌ وصل بعد مرتجعه في السحب نفسه: اربط المرتجعات المعلّقة به.
      if (localCols.contains('originalInvoiceGlobalId')) {
        await txn.rawUpdate(
          'UPDATE invoices SET originalInvoiceId = ? '
          'WHERE lower(originalInvoiceGlobalId) = ? AND isReturned = 1',
          [newId, gid.toLowerCase()],
        );
      }
      return true;
    }

    final current = localMatches.first;
    final incomingWins = _incomingWins(current, incomingRaw);

    final outcome = applyInvoiceMergePolicy(
      current: Map<String, Object?>.from(current),
      incoming: Map<String, Object?>.from(incoming),
      incomingWins: incomingWins,
      localCols: localCols,
    );

    if (!outcome.changed) return true;

    final merged = Map<String, dynamic>.from(outcome.merged);
    for (final c in pkCols) {
      merged[c] = current[c];
    }
    await txn.insert(
      table,
      merged,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    return true;
  }

  /// يضبط `originalInvoiceId` في صف مرتجع وارد على رقم الأصل في هذا الجهاز.
  /// بلا معرّف عالمي للأصل يبقى الصف كما هو (مرتجعات قديمة).
  @visibleForTesting
  static Future<void> remapReturnOriginalInvoiceId(
    DatabaseExecutor txn,
    Map<String, dynamic> incoming,
  ) async {
    final ogid = (incoming['originalInvoiceGlobalId'] ?? '').toString().trim();
    if (ogid.isEmpty) return;
    final rows = await txn.query(
      'invoices',
      columns: ['id'],
      where: 'lower(global_id) = ?',
      whereArgs: [ogid.toLowerCase()],
      limit: 1,
    );
    incoming['originalInvoiceId'] = rows.isEmpty
        ? null
        : (rows.first['id'] as num?)?.toInt();
  }

  Future<bool> _mergeInvoiceItemsByGlobalId({
    required Transaction txn,
    required Map<String, dynamic> incomingRaw,
    required Map<String, dynamic> incoming,
    required Set<String> localCols,
    required DateTime? deletedAt,
    required List<String> pkCols,
  }) async {
    final gid = (incomingRaw['global_id'] ?? incoming['global_id'] ?? '')
        .toString()
        .trim();
    if (gid.isEmpty) return false;

    final invoiceGlobalId =
        (incomingRaw['invoice_global_id'] ??
                incoming['invoice_global_id'] ??
                '')
            .toString()
            .trim();
    if (invoiceGlobalId.isNotEmpty && localCols.contains('invoiceId')) {
      final inv = await txn.query(
        'invoices',
        columns: ['id'],
        where: 'global_id = ?',
        whereArgs: [invoiceGlobalId],
        limit: 1,
      );
      if (inv.isNotEmpty) {
        incoming['invoiceId'] = inv.first['id'];
      }
    }

    final productGlobalId =
        (incomingRaw['product_global_id'] ??
                incoming['product_global_id'] ??
                '')
            .toString()
            .trim();
    if (productGlobalId.isNotEmpty && localCols.contains('productId')) {
      final prod = await txn.query(
        'products',
        columns: ['id'],
        where: 'global_id = ?',
        whereArgs: [productGlobalId],
        limit: 1,
      );
      if (prod.isNotEmpty) {
        incoming['productId'] = prod.first['id'];
      }
    }

    // PR-5 (roadmap_phase2_execution_v1 §4): حماية merge لـ invoice_items —
    // الحقول المالية (price, total, unitCost, quantity) مجمدة.
    const table = 'invoice_items';
    final localMatches = await txn.query(
      table,
      where: 'global_id = ?',
      whereArgs: [gid],
      limit: 1,
    );

    if (deletedAt != null) {
      await txn.delete(table, where: 'global_id = ?', whereArgs: [gid]);
      return true;
    }

    if (localMatches.isEmpty) {
      final toInsert = Map<String, dynamic>.from(incoming)..remove('id');
      await txn.insert(
        table,
        toInsert,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      return true;
    }

    final current = localMatches.first;
    final incomingWins = _incomingWins(current, incomingRaw);

    final outcome = applyInvoiceItemMergePolicy(
      current: Map<String, Object?>.from(current),
      incoming: Map<String, Object?>.from(incoming),
      incomingWins: incomingWins,
      localCols: localCols,
    );

    if (!outcome.changed) return true;

    final merged = Map<String, dynamic>.from(outcome.merged);
    for (final c in pkCols) {
      merged[c] = current[c];
    }
    await txn.insert(
      table,
      merged,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    return true;
  }

  Future<void> _mergeTableRows(
    Transaction txn,
    String table,
    List<Map<String, dynamic>> incomingRows,
  ) async {
    if (incomingRows.isEmpty) return;
    final pkCols = await _primaryKeyColumns(txn, table);

    // اقرأ الأعمدة الموجودة محلياً مرة واحدة لكل الجدول
    final pragmaRows = await txn.rawQuery('PRAGMA table_info($table)');
    final localCols = pragmaRows
        .map((r) => (r['name'] ?? '').toString())
        .where((s) => s.isNotEmpty)
        .toSet();

    for (final incomingRaw in incomingRows) {
      // تجاهل أي عمود غير موجود في السكيما المحلية
      final incoming = Map<String, dynamic>.fromEntries(
        incomingRaw.entries.where((e) => localCols.contains(e.key)),
      );
      if (incoming.isEmpty) continue;

      final deletedAt =
          _rowDate(incomingRaw['deletedAt']) ??
          _rowDate(incomingRaw['deleted_at']);

      if (table == 'user_profiles' && localCols.contains('global_id')) {
        final handled = await _mergeUserProfilesByGlobalId(
          txn: txn,
          incomingRaw: incomingRaw,
          incoming: incoming,
          localCols: localCols,
          deletedAt: deletedAt,
        );
        if (handled) continue;
      }

      if (table == 'user_profiles') {
        final handled = await _mergeUserProfilesByUsername(
          txn: txn,
          incomingRaw: incomingRaw,
          incoming: incoming,
          deletedAt: deletedAt,
        );
        if (handled) continue;
      }

      if (table == 'cash_ledger' && localCols.contains('global_id')) {
        final handled = await _mergeCashLedgerByGlobalId(
          txn: txn,
          incomingRaw: incomingRaw,
          incoming: incoming,
          localCols: localCols,
          deletedAt: deletedAt,
          pkCols: pkCols,
        );
        if (handled) continue;
      }

      if (SyncSafety.enabled &&
          (table == 'service_orders' || table == 'service_order_items') &&
          localCols.contains('global_id')) {
        final handled = await _mergeServiceRowByGlobalId(
          txn: txn,
          table: table,
          incomingRaw: incomingRaw,
          incoming: incoming,
          deletedAt: deletedAt,
        );
        if (handled) continue;
      }

      if (table == StockLedger.table) {
        await StockLedger.mergeIncoming(txn, incomingRaw);
        continue;
      }

      if (table == 'work_shifts' && localCols.contains('global_id')) {
        final handled = await _mergeWorkShiftsByGlobalId(
          txn: txn,
          incomingRaw: incomingRaw,
          incoming: incoming,
          localCols: localCols,
          deletedAt: deletedAt,
          pkCols: pkCols,
        );
        if (handled) continue;
      }

      if ((table == 'customers' || table == 'suppliers') &&
          localCols.contains('global_id')) {
        final handled = await _mergePartyMasterByGlobalId(
          txn: txn,
          table: table,
          incomingRaw: incomingRaw,
          incoming: incoming,
          localCols: localCols,
          deletedAt: deletedAt,
          pkCols: pkCols,
        );
        if (handled) continue;
      }

      if (table == 'products' && localCols.contains('global_id')) {
        final handled = await _mergeProductsByGlobalId(
          txn: txn,
          incomingRaw: incomingRaw,
          incoming: incoming,
          localCols: localCols,
          deletedAt: deletedAt,
          pkCols: pkCols,
        );
        if (handled) continue;
      }

      if ((table == 'expenses' || table == 'expense_categories') &&
          localCols.contains('global_id')) {
        final handled = await _mergeExpenseEntityByGlobalId(
          txn: txn,
          table: table,
          incomingRaw: incomingRaw,
          incoming: incoming,
          localCols: localCols,
          deletedAt: deletedAt,
          pkCols: pkCols,
        );
        if (handled) continue;
      }

      if (table == 'invoices' && localCols.contains('global_id')) {
        final handled = await _mergeInvoicesByGlobalId(
          txn: txn,
          incomingRaw: incomingRaw,
          incoming: incoming,
          localCols: localCols,
          deletedAt: deletedAt,
          pkCols: pkCols,
        );
        if (handled) continue;
      }

      if (table == 'invoice_items' && localCols.contains('global_id')) {
        final handled = await _mergeInvoiceItemsByGlobalId(
          txn: txn,
          incomingRaw: incomingRaw,
          incoming: incoming,
          localCols: localCols,
          deletedAt: deletedAt,
          pkCols: pkCols,
        );
        if (handled) continue;
      }

      if (table == 'installment_plans' && localCols.contains('global_id')) {
        final handled = await _mergeInstallmentPlansByGlobalId(
          txn: txn,
          incomingRaw: incomingRaw,
          incoming: incoming,
          localCols: localCols,
          deletedAt: deletedAt,
          pkCols: pkCols,
        );
        if (handled) continue;
      }

      if (table == 'installments' && localCols.contains('global_id')) {
        final handled = await _mergeInstallmentsByGlobalId(
          txn: txn,
          incomingRaw: incomingRaw,
          incoming: incoming,
          localCols: localCols,
          deletedAt: deletedAt,
          pkCols: pkCols,
        );
        if (handled) continue;
      }

      if (table == 'customer_debt_payments' &&
          localCols.contains('global_id')) {
        final handled = await _mergeCustomerDebtPaymentsByGlobalId(
          txn: txn,
          incomingRaw: incomingRaw,
          incoming: incoming,
          localCols: localCols,
          deletedAt: deletedAt,
          pkCols: pkCols,
        );
        if (handled) continue;
      }

      if ((table == 'supplier_bills' || table == 'supplier_payouts') &&
          localCols.contains('global_id')) {
        final handled = await _mergeSupplierFinancialsByGlobalId(
          txn: txn,
          table: table,
          incomingRaw: incomingRaw,
          incoming: incoming,
          localCols: localCols,
          deletedAt: deletedAt,
          pkCols: pkCols,
        );
        if (handled) continue;
      }

      // سجل السيارات: المعرّف المحلي يختلف بين الأجهزة، فالدمج بالمعرّف العام.
      if (table == VehicleRegistry.table && localCols.contains('global_id')) {
        final handled = await _mergeSimpleTableByGlobalId(
          txn: txn,
          table: table,
          incomingRaw: incomingRaw,
          incoming: incoming,
          localCols: localCols,
          deletedAt: deletedAt,
          pkCols: pkCols,
        );
        if (handled) continue;
      }

      if (SyncSafety.catalogIdentity &&
          CatalogIdentity.covers(table) &&
          localCols.contains('global_id')) {
        final handled = await _mergeCatalogByGlobalId(
          txn: txn,
          table: table,
          incomingRaw: incomingRaw,
          incoming: incoming,
        );
        if (handled) continue;
      }

      if (SyncSafety.catalogIdentity &&
          LogIdentity.covers(table) &&
          localCols.contains('global_id')) {
        final handled = await _mergeLogByGlobalId(
          txn: txn,
          table: table,
          incomingRaw: incomingRaw,
          incoming: incoming,
        );
        if (handled) continue;
      }

      // إذا لا يوجد مفتاح أساسي عملي، fallback على replace.

      if (pkCols.isEmpty || pkCols.any((c) => !incoming.containsKey(c))) {
        if (deletedAt == null) {
          await txn.insert(
            table,
            incoming,
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
        continue;
      }

      final where = pkCols.map((c) => '$c = ?').join(' AND ');
      final args = pkCols.map((c) => incoming[c]).toList();
      final existing = await txn.query(
        table,
        where: where,
        whereArgs: args,
        limit: 1,
      );

      if (deletedAt != null) {
        await txn.delete(table, where: where, whereArgs: args);
        continue;
      }

      if (existing.isEmpty) {
        await txn.insert(
          table,
          incoming,
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        continue;
      }

      final current = existing.first;
      if (_isCashLedgerIdCollision(table, current, incoming)) {
        await _insertCashLedgerWithoutLosingLocal(
          txn: txn,
          incoming: incoming,
          localCols: localCols,
        );
        continue;
      }
      if (table == 'print_settings' &&
          _printSettingsLocalIdentityWins(current, incomingRaw)) {
        // لا تستبدل اسم/شعار/هاتف المحل بصف فارغ أحدث زمنياً (إعادة تثبيت / جهاز جديد).
        continue;
      }
      final localSettingsDefault = singletonSettingsRowIsDefault(table, current);
      if (localSettingsDefault != null) {
        final incomingSettingsDefault =
            singletonSettingsRowIsDefault(table, incomingRaw)!;
        // إعدادات الدين/التقسيط: القيم الافتراضية من جهاز جديد لا تمسح إعدادات حقيقية،
        // والإعدادات الحقيقية تحل محل الافتراضية مهما كان الوقت.
        if (incomingSettingsDefault && !localSettingsDefault) continue;
        if (localSettingsDefault && !incomingSettingsDefault) {
          await txn.insert(
            table,
            incoming,
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
          continue;
        }
      }
      if (_incomingWins(current, incomingRaw)) {
        if (_isGenericLwwBlockedForTable(table)) {
          continue;
        }
        await txn.insert(
          table,
          incoming,
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    }
  }

  /// هل صف [print_settings] بدون هوية متجر مفيدة؟
  bool _printSettingsPayloadIsBlank(Map<String, dynamic> row) {
    final raw = (row['payload'] ?? '').toString();
    if (raw.trim().isEmpty) return true;
    try {
      final m = jsonDecode(raw);
      if (m is! Map) return true;
      final title = (m['storeTitleLine'] ?? '').toString().trim();
      final addr = (m['storeAddress'] ?? '').toString().trim();
      final logo = (m['storeLogoBase64'] ?? '').toString().trim();
      final phonesRaw = m['storePhones'];
      var hasPhone = false;
      if (phonesRaw is List) {
        for (final p in phonesRaw) {
          if (p.toString().trim().isNotEmpty) {
            hasPhone = true;
            break;
          }
        }
      }
      return title.isEmpty && addr.isEmpty && logo.isEmpty && !hasPhone;
    } catch (_) {
      return true;
    }
  }

  /// احتفظ بالمحل المحلي المعبأ أمام لقطة بعيدة فارغة (حتى لو أحدث updatedAt).
  bool _printSettingsLocalIdentityWins(
    Map<String, dynamic> current,
    Map<String, dynamic> incoming,
  ) {
    final localFilled = !_printSettingsPayloadIsBlank(current);
    final remoteBlank = _printSettingsPayloadIsBlank(incoming);
    return localFilled && remoteBlank;
  }

  /// جداول لا يُطبَّق عليها LWW عام عند وجود صف محلي (تعارض id بين أجهزة).
  bool _isGenericLwwBlockedForTable(String table) {
    const blocked = {
      'stock_movements',
      'stock_vouchers',
      'stock_voucher_lines',
      'stock_voucher_items',
    };
    return blocked.contains(table);
  }

  Future<bool> _mergeInstallmentPlansByGlobalId({
    required Transaction txn,
    required Map<String, dynamic> incomingRaw,
    required Map<String, dynamic> incoming,
    required Set<String> localCols,
    required DateTime? deletedAt,
    required List<String> pkCols,
  }) async {
    final gid = (incomingRaw['global_id'] ?? incoming['global_id'] ?? '')
        .toString()
        .trim();
    if (gid.isEmpty) return false;

    if (localCols.contains('customer_global_id')) {
      final cgid =
          (incomingRaw['customer_global_id'] ??
                  incoming['customer_global_id'] ??
                  '')
              .toString()
              .trim();
      if (cgid.isNotEmpty) {
        final c = await txn.query(
          'customers',
          columns: ['id'],
          where: 'global_id = ?',
          whereArgs: [cgid],
          limit: 1,
        );
        if (c.isNotEmpty) {
          incoming['customerId'] = c.first['id'];
        }
      }
    }

    if (localCols.contains('invoice_global_id')) {
      final igid =
          (incomingRaw['invoice_global_id'] ??
                  incoming['invoice_global_id'] ??
                  '')
              .toString()
              .trim();
      if (igid.isNotEmpty) {
        final i = await txn.query(
          'invoices',
          columns: ['id'],
          where: 'global_id = ?',
          whereArgs: [igid],
          limit: 1,
        );
        if (i.isNotEmpty) {
          incoming['invoiceId'] = i.first['id'];
        }
      }
    }

    // PR-5: حماية installment_plans — totalAmount مجمد، paidAmount = max.
    const table = 'installment_plans';
    final localMatches = await txn.query(
      table,
      where: 'global_id = ?',
      whereArgs: [gid],
      limit: 1,
    );

    if (deletedAt != null) {
      await txn.delete(table, where: 'global_id = ?', whereArgs: [gid]);
      return true;
    }

    if (localMatches.isEmpty) {
      final toInsert = Map<String, dynamic>.from(incoming)..remove('id');
      await txn.insert(
        table,
        toInsert,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      return true;
    }

    final current = localMatches.first;
    final incomingWins = _incomingWins(current, incomingRaw);

    final outcome = applyInstallmentPlanMergePolicy(
      current: Map<String, Object?>.from(current),
      incoming: Map<String, Object?>.from(incoming),
      incomingWins: incomingWins,
      localCols: localCols,
    );

    if (!outcome.changed) return true;

    final merged = Map<String, dynamic>.from(outcome.merged);
    for (final c in pkCols) {
      merged[c] = current[c];
    }
    await txn.insert(
      table,
      merged,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    return true;
  }

  Future<bool> _mergeInstallmentsByGlobalId({
    required Transaction txn,
    required Map<String, dynamic> incomingRaw,
    required Map<String, dynamic> incoming,
    required Set<String> localCols,
    required DateTime? deletedAt,
    required List<String> pkCols,
  }) async {
    final gid = (incomingRaw['global_id'] ?? incoming['global_id'] ?? '')
        .toString()
        .trim();
    if (gid.isEmpty) return false;

    if (localCols.contains('plan_global_id')) {
      final pgid =
          (incomingRaw['plan_global_id'] ?? incoming['plan_global_id'] ?? '')
              .toString()
              .trim();
      if (pgid.isNotEmpty) {
        final p = await txn.query(
          'installment_plans',
          columns: ['id'],
          where: 'global_id = ?',
          whereArgs: [pgid],
          limit: 1,
        );
        if (p.isNotEmpty) {
          incoming['planId'] = p.first['id'];
        }
      }
    }

    // PR-5: حماية installments — amount مجمد، paid monotonic.
    const table = 'installments';
    final localMatches = await txn.query(
      table,
      where: 'global_id = ?',
      whereArgs: [gid],
      limit: 1,
    );

    if (deletedAt != null) {
      await txn.delete(table, where: 'global_id = ?', whereArgs: [gid]);
      return true;
    }

    if (localMatches.isEmpty) {
      final toInsert = Map<String, dynamic>.from(incoming)..remove('id');
      await txn.insert(
        table,
        toInsert,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      return true;
    }

    final current = localMatches.first;
    final incomingWins = _incomingWins(current, incomingRaw);

    final outcome = applyInstallmentMergePolicy(
      current: Map<String, Object?>.from(current),
      incoming: Map<String, Object?>.from(incoming),
      incomingWins: incomingWins,
      localCols: localCols,
    );

    if (!outcome.changed) return true;

    final merged = Map<String, dynamic>.from(outcome.merged);
    for (final c in pkCols) {
      merged[c] = current[c];
    }
    await txn.insert(
      table,
      merged,
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    return true;
  }

  Future<bool> _mergeCustomerDebtPaymentsByGlobalId({
    required Transaction txn,
    required Map<String, dynamic> incomingRaw,
    required Map<String, dynamic> incoming,
    required Set<String> localCols,
    required DateTime? deletedAt,
    required List<String> pkCols,
  }) async {
    final gid = (incomingRaw['global_id'] ?? incoming['global_id'] ?? '')
        .toString()
        .trim();
    if (gid.isEmpty) return false;

    if (localCols.contains('customer_global_id')) {
      final cgid =
          (incomingRaw['customer_global_id'] ??
                  incoming['customer_global_id'] ??
                  '')
              .toString()
              .trim();
      if (cgid.isNotEmpty) {
        final c = await txn.query(
          'customers',
          columns: ['id'],
          where: 'global_id = ?',
          whereArgs: [cgid],
          limit: 1,
        );
        if (c.isNotEmpty) {
          incoming['customerId'] = c.first['id'];
        }
      }
    }

    // customer_debt_payments يمثل حركة مالية (event) يجب أن تكون immutable:
    // - إن لم يوجد local row: ندخله كما هو.
    // - إن وجد local row بنفس global_id: لا نطبّق LWW ولا نحدّث القيم المالية.
    // - الحذف الصريح (tombstone) فقط هو الذي يزيل السجل.
    final existing = await txn.query(
      'customer_debt_payments',
      where: 'global_id = ?',
      whereArgs: [gid],
      limit: 1,
    );
    if (deletedAt != null) {
      await txn.delete(
        'customer_debt_payments',
        where: 'global_id = ?',
        whereArgs: [gid],
      );
      return true;
    }
    if (existing.isEmpty) {
      incoming.remove('id');
      await txn.insert(
        'customer_debt_payments',
        incoming,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } else {
      await _applyIncomingVoid(
        txn,
        'customer_debt_payments',
        existing.first,
        incoming,
      );
    }
    return true;
  }

  /// الحركة المالية immutable، والاستثناء الوحيد: إلغاؤها (المرحلة 5 —
  /// الشريحة 3). حقول الإلغاء تُنقل باتجاه واحد: ملغاة لا تعود سارية.
  Future<void> _applyIncomingVoid(
    Transaction txn,
    String table,
    Map<String, Object?> current,
    Map<String, dynamic> incoming,
  ) async {
    final inVoid = (incoming['voidedAt'] ?? '').toString().trim();
    final curVoid = (current['voidedAt'] ?? '').toString().trim();
    if (inVoid.isEmpty || curVoid.isNotEmpty) return;
    await txn.update(
      table,
      {
        'voidedAt': inVoid,
        'voidedByUserName': incoming['voidedByUserName'],
        'voidReason': incoming['voidReason'],
        if (incoming['updatedAt'] != null) 'updatedAt': incoming['updatedAt'],
      },
      where: 'id = ?',
      whereArgs: [current['id']],
    );
  }

  Future<bool> _mergeSupplierFinancialsByGlobalId({
    required Transaction txn,
    required String table,
    required Map<String, dynamic> incomingRaw,
    required Map<String, dynamic> incoming,
    required Set<String> localCols,
    required DateTime? deletedAt,
    required List<String> pkCols,
  }) async {
    final gid = (incomingRaw['global_id'] ?? incoming['global_id'] ?? '')
        .toString()
        .trim();
    if (gid.isEmpty) return false;

    if (localCols.contains('supplier_global_id')) {
      final sgid =
          (incomingRaw['supplier_global_id'] ??
                  incoming['supplier_global_id'] ??
                  '')
              .toString()
              .trim();
      if (sgid.isNotEmpty) {
        final s = await txn.query(
          'suppliers',
          columns: ['id'],
          where: 'global_id = ?',
          whereArgs: [sgid],
          limit: 1,
        );
        if (s.isNotEmpty) {
          incoming['supplierId'] = s.first['id'];
        }
      }
    }

    // supplier_payouts يمثل حركة مالية (event) يجب إبقاؤها immutable:
    // لا نسمح بتحديث السجل الموجود عبر LWW، فقط إدراج جديد أو حذف tombstone.
    if (table == 'supplier_payouts') {
      final existing = await txn.query(
        table,
        where: 'global_id = ?',
        whereArgs: [gid],
        limit: 1,
      );
      if (deletedAt != null) {
        await txn.delete(table, where: 'global_id = ?', whereArgs: [gid]);
        return true;
      }
      if (existing.isEmpty) {
        incoming.remove('id');
        await txn.insert(
          table,
          incoming,
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      } else {
        await _applyIncomingVoid(txn, table, existing.first, incoming);
      }
      return true;
    }

    // supplier_bills قد تحمل تحديثات تشغيلية مشروعة، لذا نبقي سلوك الدمج الحالي.
    await _doMergeWithGlobalId(
      txn: txn,
      table: table,
      gid: gid,
      incomingRaw: incomingRaw,
      incoming: incoming,
      deletedAt: deletedAt,
    );
    return true;
  }

  Future<void> _doMergeWithGlobalId({
    required Transaction txn,
    required String table,
    required String gid,
    required Map<String, dynamic> incomingRaw,
    required Map<String, dynamic> incoming,
    required DateTime? deletedAt,
  }) async {
    final existing = await txn.query(
      table,
      where: 'global_id = ?',
      whereArgs: [gid],
      limit: 1,
    );
    if (deletedAt != null) {
      await txn.delete(table, where: 'global_id = ?', whereArgs: [gid]);
      return;
    }
    if (existing.isEmpty) {
      incoming.remove('id');
      await txn.insert(
        table,
        incoming,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } else {
      final current = existing.first;
      if (_incomingWins(current, incomingRaw)) {
        incoming['id'] = current['id'];
        await txn.insert(
          table,
          incoming,
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    }
  }

  Future<List<String>> _primaryKeyColumns(
    DatabaseExecutor ex,
    String table,
  ) async {
    final pragma = await ex.rawQuery('PRAGMA table_info($table)');
    final cols = <Map<String, dynamic>>[
      ...pragma.whereType<Map<String, dynamic>>(),
    ];
    cols.sort((a, b) {
      final ap = (a['pk'] as num?)?.toInt() ?? 0;
      final bp = (b['pk'] as num?)?.toInt() ?? 0;
      return ap.compareTo(bp);
    });
    return cols
        .where((c) => ((c['pk'] as num?)?.toInt() ?? 0) > 0)
        .map((c) => (c['name'] ?? '').toString())
        .where((s) => s.isNotEmpty)
        .toList();
  }

  bool _incomingWins(
    Map<String, dynamic> current,
    Map<String, dynamic> incoming,
  ) {
    final currTs = _bestTimestamp(current);
    final inTs = _bestTimestamp(incoming);
    if (currTs == null && inTs == null) return false;
    if (currTs == null) return true;
    if (inTs == null) return false;
    return inTs.isAfter(currTs);
  }

  DateTime? _bestTimestamp(Map<String, dynamic> row) {
    return _rowDate(row['updatedAt']) ??
        _rowDate(row['updated_at']) ??
        _rowDate(row['createdAt']) ??
        _rowDate(row['created_at']) ??
        _rowDate(row['date']);
  }

  DateTime? _rowDate(dynamic v) {
    final s = v?.toString();
    if (s == null || s.isEmpty) return null;
    return DateTime.tryParse(s)?.toUtc();
  }

  bool _isCashLedgerIdCollision(
    String table,
    Map<String, dynamic> current,
    Map<String, dynamic> incoming,
  ) {
    if (table != 'cash_ledger') return false;
    final currType = (current['transactionType'] ?? '').toString().trim();
    final inType = (incoming['transactionType'] ?? '').toString().trim();
    final currFils = _cashAmountFils(current);
    final inFils = _cashAmountFils(incoming);
    final currDesc = (current['description'] ?? '').toString().trim();
    final inDesc = (incoming['description'] ?? '').toString().trim();
    final currInv = (current['invoiceId'] as num?)?.toInt() ?? -1;
    final inInv = (incoming['invoiceId'] as num?)?.toInt() ?? -1;
    final currShift = (current['workShiftId'] as num?)?.toInt() ?? -1;
    final inShift = (incoming['workShiftId'] as num?)?.toInt() ?? -1;
    final currCreated = (current['createdAt'] ?? '').toString();
    final inCreated = (incoming['createdAt'] ?? '').toString();

    // إذا نفس المحتوى، ليس تضارباً.
    final same =
        currType == inType &&
        currFils == inFils &&
        currDesc == inDesc &&
        currInv == inInv &&
        currShift == inShift &&
        currCreated == inCreated;
    if (same) return false;

    // نفس PK لكن بيانات مختلفة => غالباً تعارض ids بين جهازين.
    return true;
  }

  int _cashAmountFils(Map<String, dynamic> row) {
    final amountFils = (row['amountFils'] as num?)?.toInt() ?? 0;
    if (amountFils != 0) return amountFils;
    final amount = (row['amount'] as num?)?.toDouble() ?? 0.0;
    return (amount * 1000).round();
  }

  Future<void> _insertCashLedgerWithoutLosingLocal({
    required Transaction txn,
    required Map<String, dynamic> incoming,
    required Set<String> localCols,
  }) async {
    final inType = (incoming['transactionType'] ?? '').toString().trim();
    final inDesc = (incoming['description'] ?? '').toString().trim();
    final inCreated = (incoming['createdAt'] ?? '').toString();
    final inInv = (incoming['invoiceId'] as num?)?.toInt() ?? -1;
    final inShift = (incoming['workShiftId'] as num?)?.toInt() ?? -1;
    final inFils = _cashAmountFils(incoming);

    final candidateCols = <String>[
      'id',
      'transactionType',
      if (localCols.contains('amount')) 'amount',
      if (localCols.contains('amountFils')) 'amountFils',
      'description',
      'invoiceId',
      'workShiftId',
      'createdAt',
    ];
    final candidates = await txn.query(
      'cash_ledger',
      columns: candidateCols,
      where:
          "transactionType = ? AND IFNULL(createdAt, '') = ? "
          "AND IFNULL(invoiceId, -1) = ? AND IFNULL(workShiftId, -1) = ? "
          "AND IFNULL(description, '') = ?",
      whereArgs: [inType, inCreated, inInv, inShift, inDesc],
    );
    final alreadyExists = candidates.any((r) => _cashAmountFils(r) == inFils);
    if (alreadyExists) return;

    final insertMap = Map<String, dynamic>.from(incoming)..remove('id');
    if (localCols.contains('amountFils')) {
      insertMap['amountFils'] = inFils;
    }
    if (localCols.contains('amount') && !insertMap.containsKey('amount')) {
      insertMap['amount'] = inFils / 1000.0;
    }
    await txn.insert(
      'cash_ledger',
      insertMap,
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  /// دمج [user_profiles] عبر [global_id] — [id] محلي وقد يختلف بين الأجهزة.
  Future<bool> _mergeUserProfilesByGlobalId({
    required Transaction txn,
    required Map<String, dynamic> incomingRaw,
    required Map<String, dynamic> incoming,
    required Set<String> localCols,
    required DateTime? deletedAt,
  }) async {
    const table = 'user_profiles';
    final gid = (incoming['global_id'] ?? '').toString().trim();
    if (gid.isEmpty) return false;

    final localMatches = await txn.query(
      table,
      where: 'global_id = ?',
      whereArgs: [gid],
      limit: 1,
    );

    if (deletedAt != null) {
      await txn.delete(table, where: 'global_id = ?', whereArgs: [gid]);
      return true;
    }

    if (localMatches.isEmpty) {
      final toInsert = Map<String, dynamic>.from(incoming)..remove('id');
      final inId = incoming['id'] as int?;
      if (inId != null) {
        final idConflict = await txn.query(
          table,
          where: 'id = ?',
          whereArgs: [inId],
          limit: 1,
        );
        if (idConflict.isNotEmpty &&
            (idConflict.first['global_id'] ?? '').toString().trim() != gid) {
          final maxRow = await txn.rawQuery(
            'SELECT MAX(id) AS m FROM user_profiles',
          );
          toInsert['id'] = ((maxRow.first['m'] as num?)?.toInt() ?? 0) + 1;
        } else {
          toInsert['id'] = inId;
        }
      } else {
        final maxRow = await txn.rawQuery(
          'SELECT MAX(id) AS m FROM user_profiles',
        );
        toInsert['id'] = ((maxRow.first['m'] as num?)?.toInt() ?? 0) + 1;
      }
      await txn.insert(
        table,
        toInsert,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      return true;
    }

    final current = localMatches.first;
    if (!_incomingWins(current, incomingRaw)) {
      return true;
    }

    final merged = Map<String, dynamic>.from(incoming);
    merged['id'] = current['id'];
    _preserveLocalUserProfileExtrasIfNeeded(current, merged);
    await txn.update(table, merged, where: 'global_id = ?', whereArgs: [gid]);
    return true;
  }

  /// دمج legacy [user_profiles] بدون [global_id] — عبر اسم الدخول.
  Future<bool> _mergeUserProfilesByUsername({
    required Transaction txn,
    required Map<String, dynamic> incomingRaw,
    required Map<String, dynamic> incoming,
    required DateTime? deletedAt,
  }) async {
    const table = 'user_profiles';
    final username = (incoming['username'] ?? '')
        .toString()
        .trim()
        .toLowerCase();
    if (username.isEmpty) return false;

    final localMatches = await txn.query(
      table,
      where: 'LOWER(username) = ?',
      whereArgs: [username],
      limit: 1,
    );

    if (deletedAt != null) {
      await txn.delete(
        table,
        where: 'LOWER(username) = ?',
        whereArgs: [username],
      );
      return true;
    }

    if (localMatches.isEmpty) {
      final toInsert = Map<String, dynamic>.from(incoming);
      final inId = incoming['id'] as int?;
      if (inId != null) {
        final idConflict = await txn.query(
          table,
          where: 'id = ?',
          whereArgs: [inId],
          limit: 1,
        );
        if (idConflict.isNotEmpty &&
            (idConflict.first['username'] ?? '')
                    .toString()
                    .trim()
                    .toLowerCase() !=
                username) {
          final maxRow = await txn.rawQuery(
            'SELECT MAX(id) AS m FROM user_profiles',
          );
          toInsert['id'] = ((maxRow.first['m'] as num?)?.toInt() ?? 0) + 1;
        }
      }
      await txn.insert(
        table,
        toInsert,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      return true;
    }

    final current = localMatches.first;
    if (!_incomingWins(current, incomingRaw)) {
      return true;
    }

    final merged = Map<String, dynamic>.from(incoming);
    merged['id'] = current['id'];
    _preserveLocalUserProfileExtrasIfNeeded(current, merged);
    await txn.update(
      table,
      merged,
      where: 'LOWER(username) = ?',
      whereArgs: [username],
    );
    return true;
  }

  /// لقطة قديمة بدون حقول فرع/واجهة الموظف لا تمسح القيم المحلية.
  void _preserveLocalUserProfileExtrasIfNeeded(
    Map<String, dynamic> current,
    Map<String, dynamic> merged,
  ) {
    void keep(String col) {
      final incomingRaw = (merged[col] ?? '').toString().trim();
      if (incomingRaw.isNotEmpty) return;
      final localRaw = (current[col] ?? '').toString().trim();
      if (localRaw.isEmpty) return;
      merged[col] = localRaw;
    }

    keep('branchProfileJson');
    keep('staffUiPrefsJson');
  }

  Future<List<String>> _listSyncTables(Database db) async {
    final rows = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name ASC",
    );
    final list = <String>[];
    for (final r in rows) {
      final name = (r['name'] ?? '').toString();
      if (_shouldSyncTable(name)) list.add(name);
    }
    return list;
  }

  bool _shouldSyncTable(String tableName) => SyncTables.isSynced(tableName);

  String _prefsKeyLastPushedTableSignatures(String userId) =>
      'sync.last_pushed_table_sigs.$userId';
  String _prefsKeyLastImportedRemoteAt(String userId) =>
      'sync.last_imported_remote_at.$userId';
  String _prefsKeyLastRemoteContentVersion(String userId) =>
      '$_prefLastRemoteContentVersionPrefix$userId';

  Future<Map<String, String>> _buildTableSignatures(
    Database db,
    List<String> tableNames,
  ) async {
    final map = <String, String>{};
    for (final t in tableNames) {
      final colsInfo = await db.rawQuery('PRAGMA table_info($t)');
      final cols = colsInfo
          .map((e) => (e['name'] ?? '').toString())
          .where((e) => e.isNotEmpty)
          .toSet();
      final stampCol = [
        'updatedAt',
        'updated_at',
        'createdAt',
        'created_at',
        'date',
        'id',
      ].firstWhere((c) => cols.contains(c), orElse: () => '');
      if (stampCol.isEmpty) {
        final cRows = await db.rawQuery('SELECT COUNT(*) AS c FROM $t');
        final c = (cRows.first['c'] as num?)?.toInt() ?? 0;
        map[t] = 'c:$c|max:';
      } else {
        final rows = await db.rawQuery(
          'SELECT COUNT(*) AS c, MAX($stampCol) AS m FROM $t',
        );
        final c = (rows.first['c'] as num?)?.toInt() ?? 0;
        final m = (rows.first['m'] ?? '').toString();
        map[t] = 'c:$c|max:$m';
      }
    }
    return map;
  }

  Map<String, String> _readSignatureMap(String? raw) {
    if (raw == null || raw.isEmpty) return const {};
    try {
      final data = jsonDecode(raw);
      if (data is! Map) return const {};
      return data.map((k, v) => MapEntry(k.toString(), (v ?? '').toString()));
    } catch (e) {
      AppLogger.warn('CloudSync', 'signature map parse failed: $e');
      return const {};
    }
  }

  /// يعاد `true` فقط إذا طابقت التوقيعات سابقاً (نفس المفاتيح والقيم) ولم يكن السابق فارغاً.
  bool _tableSignaturesUnchanged(
    Map<String, String> current,
    Map<String, String> previous,
  ) {
    if (previous.isEmpty) return false;
    if (current.length != previous.length) return false;
    for (final e in current.entries) {
      if (previous[e.key] != e.value) return false;
    }
    return true;
  }

  Future<Map<String, int>> _localBusinessTableCounts(Database db) async {
    final out = <String, int>{for (final t in kSnapshotBusinessTables) t: 0};
    for (final t in kSnapshotBusinessTables) {
      try {
        final r = await db.rawQuery('SELECT COUNT(*) AS c FROM $t');
        out[t] = (r.first['c'] as num?)?.toInt() ?? 0;
      } catch (e) {
        AppLogger.warn(
          'CloudSync',
          'count local business table "$t" failed: $e',
        );
      }
    }
    return out;
  }

  Future<({bool chunked, Map<String, int> counts})> _remoteBusinessGuardInfo(
    String userId,
  ) async {
    final override = remoteBusinessGuardInfoForTesting;
    if (override != null) return override(userId);

    final client = Supabase.instance.client;
    final row = await client
        .from(_snapshotsTable)
        .select('payload')
        .eq('user_id', userId)
        .maybeSingle();
    if (row == null) {
      return (chunked: false, counts: businessCountsFromSnapshotTables(null));
    }
    final raw = row['payload'];
    if (raw == null) {
      return (chunked: false, counts: businessCountsFromSnapshotTables(null));
    }
    final Map<String, dynamic> p;
    if (raw is Map<String, dynamic>) {
      p = raw;
    } else if (raw is Map) {
      p = Map<String, dynamic>.from(raw);
    } else {
      return (chunked: false, counts: businessCountsFromSnapshotTables(null));
    }
    if (p['chunked'] == true) {
      // لقطة مجزّأة: نفترض غنى بيانات العمل دون فك الأجزاء (فشل مغلق).
      return (chunked: true, counts: businessCountsFromSnapshotTables(null));
    }
    final tables = p['tables'];
    final tableMap = tables is Map<String, dynamic>
        ? tables
        : (tables is Map ? Map<String, dynamic>.from(tables) : null);
    return (chunked: false, counts: businessCountsFromSnapshotTables(tableMap));
  }

  dynamic _normalizeValue(dynamic v) {
    if (v is DateTime) return v.toIso8601String();
    if (v is List || v is Map) return jsonEncode(v);
    return v;
  }
}
