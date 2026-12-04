import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'wa_followup_period.dart';
import 'wa_device_cache.dart';

/// عدّ عربي: 1 «تذكير واحد»، 2 «تذكيران»، 3–10 «3 تذكيرات»، غيرها «11 تذكيراً».
String waCountReminders(int n) => _arCount(
  n,
  one: 'تذكير واحد',
  two: 'تذكيران',
  few: 'تذكيرات',
  many: 'تذكيراً',
);

/// عدّ عربي: «سيارة واحدة»، «سيارتان»، «3 سيارات»، «11 سيارة».
String waCountCars(int n) => _arCount(
  n,
  one: 'سيارة واحدة',
  two: 'سيارتان',
  few: 'سيارات',
  many: 'سيارة',
);

String _arCount(
  int n, {
  required String one,
  required String two,
  required String few,
  required String many,
}) {
  if (n == 1) return one;
  if (n == 2) return two;
  final r = n % 100;
  if (r >= 3 && r <= 10) return '$n $few';
  return '$n $many';
}

/// أرقام صفحة «رسائل واتساب» — wa_messages_hub_stats على السيرفر (للمحل نفسه فقط).
class WaMessageKindStats {
  const WaMessageKindStats({this.total = 0, this.ok = 0, this.failed = 0});

  final int total;

  /// أُرسلت أو وصلت أو قُرئت.
  final int ok;

  /// فشلت أو رفضها واتساب.
  final int failed;

  static const empty = WaMessageKindStats();

  factory WaMessageKindStats.fromJson(Object? raw) {
    if (raw is! Map) return empty;
    int n(String k) => int.tryParse('${raw[k] ?? 0}') ?? 0;
    return WaMessageKindStats(
      total: n('total'),
      ok: n('ok'),
      failed: n('failed'),
    );
  }

  WaMessageKindStats operator +(WaMessageKindStats o) => WaMessageKindStats(
    total: total + o.total,
    ok: ok + o.ok,
    failed: failed + o.failed,
  );
}

class WaMessagesHubStats {
  const WaMessagesHubStats({
    this.days = 30,
    this.logs = const {},
    this.followupQueued = 0,
    this.followupNextDue,
    this.followupSent = 0,
    this.followupFailed = 0,
    this.carOverrides = 0,
  });

  final int days;
  final Map<String, WaMessageKindStats> logs;
  final int followupQueued;
  final DateTime? followupNextDue;
  final int followupSent;
  final int followupFailed;

  /// سيارات لها مدة تذكير خاصة (أو «بلا تذكير») من البطاقة.
  final int carOverrides;

  WaMessageKindStats kind(String templateKey) =>
      logs[templateKey] ?? WaMessageKindStats.empty;

  /// بطاقة الغيار وإعادة إرسالها بعد تصحيح الرقم.
  WaMessageKindStats get card => kind('oil_change_card');
  WaMessageKindStats get followup => kind('oil_change_followup');
  WaMessageKindStats get debt => kind('debt_reminder');

  /// الرد على التقييم + ملف PDF البطاقة عند رد الزبون.
  WaMessageKindStats get replies =>
      kind('rating_auto_reply') + kind('oil_change_card_pdf');

  factory WaMessagesHubStats.fromJson(Map<String, dynamic> j) {
    final logs = <String, WaMessageKindStats>{};
    final raw = j['logs'];
    if (raw is Map) {
      raw.forEach((k, v) => logs['$k'] = WaMessageKindStats.fromJson(v));
    }
    final fu = j['followup'] is Map ? j['followup'] as Map : const {};
    int n(Object? v) => int.tryParse('${v ?? 0}') ?? 0;
    return WaMessagesHubStats(
      days: n(j['days']) == 0 ? 30 : n(j['days']),
      logs: logs,
      followupQueued: n(fu['queued']),
      followupNextDue: fu['next_due'] == null
          ? null
          : DateTime.tryParse('${fu['next_due']}')?.toLocal(),
      followupSent: n(fu['sent']),
      followupFailed: n(fu['failed']),
      carOverrides: n(fu['overrides']),
    );
  }
}

/// سيارة لها مدة تذكير خاصة.
class WaCarOverride {
  const WaCarOverride({
    required this.plateKey,
    required this.plateDisplay,
    required this.choice,
    this.updatedAt,
  });

  final String plateKey;
  final String plateDisplay;
  final WaFollowupChoice choice;
  final DateTime? updatedAt;

  factory WaCarOverride.fromRow(Map<String, dynamic> r) {
    final key = '${r['plate_key'] ?? ''}';
    final display = '${r['plate_display'] ?? ''}'.trim();
    return WaCarOverride(
      plateKey: key,
      plateDisplay: display.isEmpty ? key : display,
      choice: r['mode'] == 'off'
          ? WaFollowupChoice.off
          : WaFollowupChoice.fromJson({
                  ...r,
                  'mode': 'custom',
                  'value': r['delay_value'],
                  'unit': r['delay_unit'],
                }) ??
                WaFollowupChoice.shopDefault,
      updatedAt: DateTime.tryParse('${r['updated_at'] ?? ''}')?.toLocal(),
    );
  }
}

class WaMessagesHubService {
  WaMessagesHubService._();

  static final WaMessagesHubService instance = WaMessagesHubService._();

  @visibleForTesting
  Future<dynamic> Function(String fn, Map<String, dynamic> params)? rpcOverride;

  SupabaseClient get _client => Supabase.instance.client;

  static String? get currentUserId {
    try {
      return Supabase.instance.client.auth.currentUser?.id;
    } catch (_) {
      return null;
    }
  }

  Future<dynamic> _rpc(String fn, Map<String, dynamic> params) {
    final o = rpcOverride;
    if (o != null) return o(fn, params);
    return _client.rpc(fn, params: params);
  }

  Future<WaMessagesHubStats> loadStats({int days = 30}) async {
    final res = await _rpc('wa_messages_hub_stats', {
      'p_days': days,
    }).timeout(const Duration(seconds: 12));
    if (res is! Map) return const WaMessagesHubStats();
    final m = Map<String, dynamic>.from(res);
    if (rpcOverride == null && days == 30) {
      unawaited(WaDeviceCache.write('hub_stats', m));
    }
    return WaMessagesHubStats.fromJson(m);
  }

  /// آخر أرقام محفوظة على الجهاز (30 يوماً) — للعرض الفوري.
  Future<WaMessagesHubStats?> cachedStats() async {
    final m = WaDeviceCache.asMap(await WaDeviceCache.read('hub_stats'));
    return m == null ? null : WaMessagesHubStats.fromJson(m);
  }

  /// السيارات ذات المدة الخاصة، الأحدث أولاً.
  Future<List<WaCarOverride>> loadCarOverrides() async {
    final uid = _client.auth.currentUser?.id;
    if (uid == null) return const [];
    final rows = await _client
        .from('wa_oil_followup_overrides')
        .select(
          'plate_key, plate_display, mode, delay_value, delay_unit, updated_at',
        )
        .eq('tenant_user_id', uid)
        .order('updated_at', ascending: false)
        .limit(300)
        .timeout(const Duration(seconds: 12));
    return [
      for (final r in (rows as List).cast<Map<String, dynamic>>())
        WaCarOverride.fromRow(r),
    ];
  }

  /// تغيير مدة سيارة من الصفحة؛ السيرفر يعيد حساب تذكيرها المحجوز.
  Future<void> setCarOverride(String plateKey, WaFollowupChoice choice) async {
    await _rpc('wa_followup_override_set', {
      'p_plate_key': plateKey,
      'p_override': choice.toJson(),
    }).timeout(const Duration(seconds: 12));
  }
}
