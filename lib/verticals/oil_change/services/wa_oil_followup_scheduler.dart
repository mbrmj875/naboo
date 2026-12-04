import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../utils/app_logger.dart';
import 'wa_followup_period.dart';

typedef WaFollowupRpc =
    Future<dynamic> Function(String fn, Map<String, dynamic> params);

/// جدولة تذكير بعد حفظ بطاقة غيار — مستقل عن إرسال البطاقة الفوري.
///
/// انقطاع الشبكة لا يُسقط التذكير: يُحفظ على الجهاز بوقت الحفظ الأصلي
/// فيبقى موعده كما هو، ويُعاد مع البطاقة التالية أو عند فتح نموذج البطاقة.
class WaOilFollowupScheduler {
  WaOilFollowupScheduler._();

  static final WaOilFollowupScheduler instance = WaOilFollowupScheduler._();

  @visibleForTesting
  WaOilFollowupScheduler.forTest(this._rpcOverride, this._uidOverride);

  static const _pendingKey = 'wa_followup_pending_v1';
  static const _pendingCap = 500;

  WaFollowupRpc? _rpcOverride;
  String? _uidOverride;

  SupabaseClient get _client => Supabase.instance.client;

  String? get _uid {
    if (_uidOverride != null) return _uidOverride;
    try {
      return _client.auth.currentUser?.id;
    } catch (_) {
      return null;
    }
  }

  Future<dynamic> _rpc(String fn, Map<String, dynamic> params) {
    final override = _rpcOverride;
    if (override != null) return override(fn, params);
    return _client.rpc(fn, params: params);
  }

  /// [consent]: true بطاقة جديدة (الزبون مشمول؛ لا يلغي طلبه الإيقاف بنفسه)،
  /// false رفض صريح، null تصحيح بطاقة فلا تتغير موافقته.
  ///
  /// [plateKey]: لوحة السيارة الموحّدة — بها يُعرف تذكير الزيارة الأقدم فيُلغى،
  /// وتُقرأ مدة السيارة المحفوظة. [override]: اختيار الموظف في النافذة الآن
  /// (null = لم يغيّر، فيبقى المحفوظ للسيارة أو مدة المحل).
  Future<void> enqueueAfterSave({
    required int? orderId,
    required String customerPhone,
    required Map<String, dynamic> order,
    required String storeTitle,
    bool? consent,
    String? plateKey,
    String? plateDisplay,
    WaFollowupChoice? override,
  }) async {
    final uid = _uid;
    if (uid == null || orderId == null || orderId <= 0) return;
    final phone = customerPhone.trim();
    if (phone.length < 8) return;

    final name = (order['customerNameSnapshot'] ?? '').toString().trim();
    final car = _carLabel(order);
    final odoCur = (order['odometerCurrent'] ?? '').toString().trim();
    final odoNext = (order['odometerNext'] ?? '').toString().trim();
    final visit = _visitDate(order);

    final payload = {
      'customer_name': name.isEmpty ? 'عميلنا الكريم' : name,
      'car': car,
      'shop': storeTitle.trim().isEmpty ? 'المحل' : storeTitle.trim(),
      'odometer_current': odoCur.isEmpty ? '—' : odoCur,
      'odometer_next': odoNext.isEmpty ? '—' : odoNext,
      'visit_date': visit,
    };

    final entry = <String, dynamic>{
      'uid': uid,
      'order_ref': orderId.toString(),
      'phone': phone,
      'payload': payload,
      'saved_at': DateTime.now().toUtc().toIso8601String(),
      'consent': consent,
      if (plateKey != null && plateKey.trim().isNotEmpty) ...{
        'plate_key': plateKey.trim(),
        'plate_display': plateDisplay?.trim(),
        'visit_at': _visitAt(order),
        'override': override?.toJson(),
      },
    };
    await flushPending();
    if (await _deliver(entry)) return;
    await _keepForRetry(entry);
  }

  /// يعيد ما تعذر إرساله سابقًا. مفتاح الطلب ثابت فلا يتكرر التذكير.
  Future<void> flushPending() async {
    final uid = _uid;
    if (uid == null) return;
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(_pendingKey) ?? const <String>[];
    if (raw.isEmpty) return;
    final kept = <String>[];
    var offline = false;
    for (final item in raw) {
      final entry = jsonDecode(item) as Map<String, dynamic>;
      if (offline || entry['uid'] != uid) {
        kept.add(item);
        continue;
      }
      if (!await _deliver(entry)) {
        offline = true;
        kept.add(item);
      }
    }
    await prefs.setStringList(_pendingKey, kept);
  }

  /// false يعني لم يصل الخادم أصلًا فيُعاد لاحقًا. رد الخادم بالرفض لا يُعاد.
  Future<bool> _deliver(Map<String, dynamic> entry) async {
    try {
      final consent = entry['consent'] as bool?;
      if (consent != null) {
        final status = await _setConsent(entry['phone'] as String, consent);
        if (status == 'opted_out') return true;
      }
      final legacy = {
        'p_order_ref': entry['order_ref'],
        'p_phone': entry['phone'],
        'p_payload': entry['payload'],
        'p_saved_at': entry['saved_at'],
      };
      if (entry['plate_key'] == null) {
        await _rpc('wa_followup_schedule_job', legacy);
        return true;
      }
      try {
        await _rpc('wa_followup_schedule_job', {
          ...legacy,
          'p_plate_key': entry['plate_key'],
          'p_plate_display': entry['plate_display'],
          'p_visit_at': entry['visit_at'],
          'p_override': entry['override'],
        });
      } on PostgrestException catch (e) {
        // سيرفر قبل ترحيل 20261208: الحجز بقاعدة المحل أفضل من لا تذكير.
        if (!_isMissingSchema(e)) rethrow;
        AppLogger.warn('wa_followup', 'per-car params missing — legacy call');
        await _rpc('wa_followup_schedule_job', legacy);
      }
      return true;
    } on PostgrestException catch (e) {
      if (_isMissingSchema(e)) {
        AppLogger.warn('wa_followup', 'schema missing — skip schedule');
      } else {
        AppLogger.warn('wa_followup', 'schedule failed: ${e.message}');
      }
      return true;
    } catch (e, st) {
      AppLogger.error('wa_followup', 'schedule will retry', e, st);
      return false;
    }
  }

  /// غياب الدالة قبل نشر الهجرة لا يمنع جدولة التذكير.
  Future<String?> _setConsent(String phone, bool consent) async {
    try {
      final res = await _rpc('wa_recipient_consent_set', {
        'p_phone': phone,
        'p_consented': consent,
      });
      return res?.toString();
    } on PostgrestException catch (e) {
      if (_isMissingSchema(e)) return consent ? null : 'opted_out';
      rethrow;
    }
  }

  Future<void> _keepForRetry(Map<String, dynamic> entry) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = List<String>.of(
      prefs.getStringList(_pendingKey) ?? const <String>[],
    );
    raw.add(jsonEncode(entry));
    await prefs.setStringList(
      _pendingKey,
      raw.length > _pendingCap ? raw.sublist(raw.length - _pendingCap) : raw,
    );
  }

  /// ما يعرضه سطر التذكير في البطاقة. null عند تعذر القراءة (بلا شبكة مثلاً).
  Future<WaFollowupCardInfo?> cardInfo({
    String? plateKey,
    String? phone,
  }) async {
    if (_uid == null) return null;
    try {
      final res = await _rpc('wa_followup_card_info', {
        'p_plate_key': (plateKey ?? '').trim().isEmpty
            ? null
            : plateKey!.trim(),
        'p_phone': (phone ?? '').trim().isEmpty ? null : phone!.trim(),
      }).timeout(const Duration(seconds: 8));
      if (res is! Map) return null;
      return WaFollowupCardInfo.fromJson(Map<String, dynamic>.from(res));
    } catch (e) {
      AppLogger.warn('wa_followup', 'card info failed: $e');
      return null;
    }
  }

  /// موعد التذكير لمدة ما لو حُفظت البطاقة الآن — من دالة الحجز نفسها على السيرفر.
  Future<DateTime?> duePreview(WaFollowupPeriod period) async {
    if (_uid == null) return null;
    try {
      final res = await _rpc('wa_followup_due_preview', {
        'p_value': period.value,
        'p_unit': period.unit,
      }).timeout(const Duration(seconds: 8));
      return res == null ? null : DateTime.tryParse(res.toString())?.toLocal();
    } catch (e) {
      AppLogger.warn('wa_followup', 'due preview failed: $e');
      return null;
    }
  }

  static String _carLabel(Map<String, dynamic> order) {
    final parts = <String>[
      (order['deviceName'] ?? '').toString().trim(),
      (order['carModel'] ?? '').toString().trim(),
    ].where((s) => s.isNotEmpty);
    if (parts.isEmpty) return 'سيارتكم';
    return parts.join(' · ');
  }

  /// وقت الزيارة (UTC) — به تُعرف الزيارة الأحدث لنفس السيارة.
  static String? _visitAt(Map<String, dynamic> order) {
    final raw = order['createdAt'] ?? order['created_at'] ?? order['date'];
    final dt = DateTime.tryParse(raw?.toString() ?? '');
    return (dt ?? DateTime.now()).toUtc().toIso8601String();
  }

  static String _visitDate(Map<String, dynamic> order) {
    final raw = order['createdAt'] ?? order['created_at'] ?? order['date'];
    final dt = DateTime.tryParse(raw?.toString() ?? '');
    if (dt == null) {
      return DateFormat('d MMMM y', 'ar_SA').format(DateTime.now());
    }
    return DateFormat('d MMMM y', 'ar_SA').format(dt.toLocal());
  }

  bool _isMissingSchema(PostgrestException e) {
    final m = (e.message).toLowerCase();
    // PGRST202/205: الدالة أو الجدول غير موجود في PostgREST (رد 404). بدونها
    // ضاعت كل التذكيرات من 17 إلى 4 كانون الأول 2026 لأن غياب دالة الموافقة
    // لم يُعرف كـ«غير موجود» فسقطت الجدولة بصمت.
    return e.code == '42P01' ||
        e.code == '42883' ||
        e.code == 'PGRST202' ||
        e.code == 'PGRST205' ||
        m.contains('could not find') ||
        m.contains('wa_followup') ||
        m.contains('does not exist');
  }
}
