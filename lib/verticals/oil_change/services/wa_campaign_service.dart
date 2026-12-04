import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:supabase_flutter/supabase_flutter.dart';

import 'oil_change_whatsapp_gateway_service.dart';
import 'wa_device_cache.dart';

/// الرسائل الجماعية (المرحلة 3): القوالب، اختيار الزبائن، الحملات.
/// القواعد كلها على السيرفر (migrations/20261210_wa_campaigns.sql) — هنا قراءة وطلبات فقط.

// ── نص القالب: نفس قواعد البوابة (lifecycle/campaign_template.ts) ──────────────

const waCampaignTokens = <({String token, String labelAr})>[
  (token: '{الاسم}', labelAr: 'اسم الزبون'),
  (token: '{المحل}', labelAr: 'اسم المحل'),
  (token: '{السيارة}', labelAr: 'السيارة'),
  (token: '{العرض}', labelAr: 'العرض'),
];

const waCampaignFooterAr = 'للإيقاف أرسل: إيقاف';

/// مشكلة في النص تمنع موافقة واتساب، برسالة عربية؛ null = النص مقبول.
String? waCampaignTemplateProblemAr(String arabic) {
  final text = arabic.trim();
  if (text.isEmpty) return 'اكتب نص الرسالة أولاً.';
  if (text.length > 900) return 'النص طويل — 900 حرف كحد أقصى.';
  if (text.contains('{{') || text.contains('}}')) {
    return 'استخدم أزرار الإضافة ({الاسم}، {المحل}…) لا الأقواس الإنجليزية.';
  }
  final known = {for (final t in waCampaignTokens) t.token};
  for (final m in RegExp(r'\{[^{}\n]{1,20}\}').allMatches(text)) {
    if (!known.contains(m.group(0))) {
      return 'في النص متغير غير معروف. المتاح: {الاسم} {المحل} {السيارة} {العرض}.';
    }
  }
  var body = text;
  var i = 0;
  final order = [
    for (final t in waCampaignTokens)
      if (body.contains(t.token)) (t.token, body.indexOf(t.token)),
  ]..sort((a, b) => a.$2.compareTo(b.$2));
  for (final t in order) {
    i++;
    body = body.split(t.$1).join('{{$i}}');
  }
  if (RegExp(r'^\{\{\d+\}\}').hasMatch(body)) {
    return 'واتساب يرفض نصاً يبدأ بمتغير. ابدأ بكلمة، مثل «مرحباً {الاسم}».';
  }
  if (RegExp(r'\{\{\d+\}\}[\s.!،؟?]*$').hasMatch(body)) {
    return 'واتساب يرفض نصاً ينتهي بمتغير. أضف جملة في النهاية، مثل «ننتظر زيارتك».';
  }
  if (RegExp(r'\{\{\d+\}\}\s*\{\{\d+\}\}').hasMatch(body)) {
    return 'ضع كلمة بين كل متغيرين.';
  }
  final words = body
      .replaceAll(RegExp(r'\{\{\d+\}\}'), ' ')
      .split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty)
      .length;
  final vars = RegExp(r'\{\{\d+\}\}').allMatches(body).length;
  if (vars > 0 && words < vars * 2) {
    return 'المتغيرات كثيرة مقارنة بالنص. أضف كلمات أكثر.';
  }
  return null;
}

/// الرسالة كما تصل الزبون (للمعاينة).
String waCampaignRender(
  String arabic, {
  String? customer,
  String? shop,
  String? car,
  String? offer,
}) {
  String v(String? x, String fallback) {
    final t = (x ?? '').replaceAll(RegExp(r'[\n\t]+'), ' ').trim();
    return t.isEmpty ? fallback : t;
  }

  return arabic
      .split('{الاسم}')
      .join(v(customer, 'زبوننا العزيز'))
      .split('{المحل}')
      .join(v(shop, 'المحل'))
      .split('{السيارة}')
      .join(v(car, 'سيارتك'))
      .split('{العرض}')
      .join(v(offer, '…'))
      .trim();
}

// ── النماذج ───────────────────────────────────────────────────────────────────

class WaReadyTemplate {
  const WaReadyTemplate({
    required this.key,
    required this.titleAr,
    required this.bodyAr,
  });

  factory WaReadyTemplate.fromMap(Map<String, dynamic> m) => WaReadyTemplate(
        key: '${m['ready_key'] ?? ''}',
        titleAr: '${m['title_ar'] ?? ''}',
        bodyAr: '${m['body_ar'] ?? ''}',
      );

  final String key;
  final String titleAr;
  final String bodyAr;
}

class WaCampaignTemplate {
  const WaCampaignTemplate({
    required this.id,
    required this.titleAr,
    required this.bodyAr,
    required this.status,
    this.readyKey,
    this.rejectReason,
  });

  factory WaCampaignTemplate.fromMap(Map<String, dynamic> m) =>
      WaCampaignTemplate(
        id: '${m['id']}',
        titleAr: '${m['title_ar'] ?? ''}',
        bodyAr: '${m['body_ar'] ?? ''}',
        status: '${m['status'] ?? 'draft'}',
        readyKey: m['ready_key'] as String?,
        rejectReason: m['reject_reason'] as String?,
      );

  final String id;
  final String titleAr;
  final String bodyAr;

  /// draft · pending · approved · rejected · paused · disabled
  final String status;
  final String? readyKey;
  final String? rejectReason;

  bool get approved => status == 'approved';
  bool get pending => status == 'pending';
  bool get needsOffer => bodyAr.contains('{العرض}');

  String get statusAr => switch (status) {
        'approved' => 'معتمد',
        'pending' => 'بانتظار موافقة واتساب',
        'rejected' => 'رفضه واتساب',
        'paused' || 'disabled' => 'أوقفه واتساب',
        _ => 'لم يُرسل للمراجعة',
      };
}

class WaAudienceRow {
  const WaAudienceRow({
    required this.phone,
    this.name,
    this.car,
    this.lastVisit,
    this.visits = 0,
  });

  factory WaAudienceRow.fromMap(Map<String, dynamic> m) => WaAudienceRow(
        phone: '${m['phone'] ?? ''}',
        name: (m['customer_name'] as String?)?.trim(),
        car: (m['car'] as String?)?.trim(),
        lastVisit: DateTime.tryParse('${m['last_visit'] ?? ''}')?.toLocal(),
        visits: (m['visits'] as num?)?.toInt() ?? 0,
      );

  final String phone;
  final String? name;
  final String? car;
  final DateTime? lastVisit;
  final int visits;
}

class WaAudiencePreview {
  const WaAudiencePreview({
    required this.allowed,
    this.reason,
    this.count = 0,
    this.rows = const [],
    this.unitsNeeded = 0,
    this.balance = 0,
  });

  factory WaAudiencePreview.fromJson(Map<String, dynamic> m) =>
      WaAudiencePreview(
        allowed: m['allowed'] == true,
        reason: m['reason'] as String?,
        count: (m['count'] as num?)?.toInt() ?? 0,
        rows: [
          for (final r in (m['rows'] as List? ?? const []))
            WaAudienceRow.fromMap(Map<String, dynamic>.from(r as Map)),
        ],
        unitsNeeded: (m['units_needed'] as num?)?.toInt() ?? 0,
        balance: (m['balance'] as num?)?.toInt() ?? 0,
      );

  final bool allowed;
  final String? reason;
  final int count;
  final List<WaAudienceRow> rows;
  final int unitsNeeded;
  final int balance;

  bool get enoughBalance => balance >= unitsNeeded;
}

/// اختيار الزبائن: كلها اختيارية وتُجمع (الكل = لا شيء).
class WaAudienceFilter {
  const WaAudienceFilter({
    this.absentDays,
    this.cars = const [],
    this.phones = const [],
  });

  final int? absentDays;
  final List<String> cars;
  final List<String> phones;

  bool get isAll => absentDays == null && cars.isEmpty && phones.isEmpty;

  Map<String, dynamic> toJson() => {
        if (absentDays != null && absentDays! > 0) 'absent_days': absentDays,
        if (cars.isNotEmpty) 'cars': cars,
        if (phones.isNotEmpty) 'phones': phones,
      };

  String get labelAr {
    if (isAll) return 'كل الزبائن';
    final parts = <String>[
      if (absentDays != null) 'غائبون أكثر من $absentDays يوماً',
      if (cars.isNotEmpty) 'سيارات: ${cars.join('، ')}',
      if (phones.isNotEmpty) '${phones.length} زبون مختار',
    ];
    return parts.join(' · ');
  }
}

class WaCampaign {
  const WaCampaign({
    required this.id,
    required this.titleAr,
    required this.status,
    required this.total,
    required this.sent,
    required this.failed,
    required this.skipped,
    required this.createdAt,
    this.pauseReason,
    this.templateId,
    this.offer,
    this.finishedAt,
  });

  factory WaCampaign.fromMap(Map<String, dynamic> m) {
    final params = m['params'];
    return WaCampaign(
      id: '${m['id']}',
      titleAr: '${m['title_ar'] ?? ''}',
      status: '${m['status'] ?? ''}',
      total: (m['total'] as num?)?.toInt() ?? 0,
      sent: (m['sent'] as num?)?.toInt() ?? 0,
      failed: (m['failed'] as num?)?.toInt() ?? 0,
      skipped: (m['skipped'] as num?)?.toInt() ?? 0,
      createdAt:
          DateTime.tryParse('${m['created_at'] ?? ''}')?.toLocal() ??
              DateTime.now(),
      finishedAt: DateTime.tryParse('${m['finished_at'] ?? ''}')?.toLocal(),
      pauseReason: m['pause_reason'] as String?,
      templateId: m['template_id'] as String?,
      offer: params is Map ? params['offer'] as String? : null,
    );
  }

  final String id;
  final String titleAr;

  /// queued · sending · paused · done · cancelled
  final String status;
  final int total;
  final int sent;
  final int failed;
  final int skipped;
  final DateTime createdAt;
  final DateTime? finishedAt;
  final String? pauseReason;
  final String? templateId;
  final String? offer;

  bool get active => status == 'queued' || status == 'sending';
  bool get paused => status == 'paused';
  bool get open => active || paused;
  int get remaining => (total - sent - failed - skipped).clamp(0, total);

  String get statusAr => switch (status) {
        'queued' => 'تنتظر وقت الإرسال',
        'sending' => 'يُرسل الآن',
        'paused' => 'متوقفة مؤقتاً',
        'done' => 'انتهت',
        'cancelled' => 'أُلغيت',
        _ => status,
      };

  /// لماذا توقفت، وماذا يفعل صاحب المحل.
  String? get pauseReasonAr => switch (pauseReason) {
        null => null,
        'insufficient_balance' =>
          'نفد رصيد الرسائل. اشحن المحفظة ثم اضغط «أكمل».',
        'payment_issue' =>
          'واتساب أوقف الإرسال لمشكلة في الدفع بحساب ميتا للمحل. أصلح وسيلة الدفع في ميتا ثم «أكمل».',
        'send_blocked' =>
          'الإرسال متوقف مؤقتاً بسبب مشكلة في حساب واتساب. افتح «ربط واتساب المحل».',
        'gateway_disconnected' =>
          'انقطع ربط واتساب المحل. أعد الربط ثم اضغط «أكمل».',
        'template_not_approved' =>
          'القالب لم يعد معتمداً من واتساب. اختر قالباً معتمداً.',
        'shared_number' =>
          'الرسائل الجماعية تحتاج رقم واتساب خاصاً بمحلك.',
        _ => 'توقفت مؤقتاً ($pauseReason).',
      };
}

/// سطر مستلم واحد: لمن أُرسلت وما حدث.
class WaCampaignRecipient {
  const WaCampaignRecipient({
    required this.phone,
    required this.status,
    this.name,
    this.car,
    this.error,
  });

  factory WaCampaignRecipient.fromMap(Map<String, dynamic> m) =>
      WaCampaignRecipient(
        phone: '${m['phone'] ?? ''}',
        status: '${m['status'] ?? ''}',
        name: m['customer_name'] as String?,
        car: m['car'] as String?,
        error: m['error'] as String?,
      );

  final String phone;
  final String status;
  final String? name;
  final String? car;
  final String? error;

  String get statusAr => switch (status) {
        'sent' => 'أُرسلت',
        'failed' => 'لم تصل',
        'skipped' => error == 'opted_out' ? 'أوقف الرسائل' : 'لم تُرسل',
        'sending' => 'تُرسل الآن',
        _ => 'بالانتظار',
      };

  String? get reasonAr {
    final e = error ?? '';
    if (status == 'sent' || e.isEmpty) return null;
    if (e.contains('131049')) {
      return 'حد واتساب: الزبون وصلته رسائل تسويق كثيرة مؤخراً.';
    }
    if (e.contains('131026') || e.contains('invalid') || e.contains('1013')) {
      return 'الرقم ليس على واتساب أو غير صحيح.';
    }
    if (e.contains('131042')) return 'مشكلة دفع في حساب ميتا للمحل.';
    if (e == 'opted_out') return 'طلب إيقاف الرسائل.';
    if (e == 'cancelled') return 'أُلغيت الحملة قبل الإرسال له.';
    if (e.contains('meta_failed')) return 'قبلها واتساب ثم لم تصل.';
    return 'تعذّر الإرسال.';
  }
}

String waCampaignCreateErrorAr(String? error, Map<String, dynamic> res) =>
    switch (error) {
      'shared_number' => 'الرسائل الجماعية تحتاج رقم واتساب خاصاً بمحلك.',
      'template_not_found' => 'القالب غير موجود.',
      'template_not_approved' => 'القالب لم يعتمده واتساب بعد.',
      'offer_required' => 'اكتب العرض (يظهر مكان {العرض}).',
      'offer_invalid' =>
        'العرض: سطر واحد بلا مسافات كثيرة، 300 حرف كحد أقصى.',
      'campaign_running' =>
        'عندك رسالة جماعية لم تنتهِ بعد. انتظرها أو ألغِها أولاً.',
      'no_recipients' => 'لا يوجد زبائن بهذا الاختيار.',
      'too_many' => 'العدد كبير (${res['count']}). الحد ${res['max']} زبون للمرة الواحدة.',
      'insufficient_balance' =>
        'الرصيد لا يكفي: تحتاج ${res['units_needed']} رسالة ورصيدك ${res['balance']}.',
      _ => 'تعذّر الإرسال الآن. تأكد من الإنترنت وأعد المحاولة.',
    };

// ── الخدمة ────────────────────────────────────────────────────────────────────

class WaCampaignService {
  WaCampaignService._();

  static final WaCampaignService instance = WaCampaignService._();

  SupabaseClient get _db => Supabase.instance.client;

  @visibleForTesting
  Future<dynamic> Function(String fn, Map<String, dynamic> params)? rpcOverride;

  Future<dynamic> _rpc(String fn, [Map<String, dynamic> params = const {}]) {
    final o = rpcOverride;
    if (o != null) return o(fn, params);
    return _db.rpc(fn, params: params).timeout(const Duration(seconds: 20));
  }

  String? get _uid => _db.auth.currentUser?.id;

  Future<WaAudiencePreview> preview(
    WaAudienceFilter filter, {
    int limit = 50,
    int offset = 0,
  }) async {
    final res = await _rpc('wa_campaign_audience_preview', {
      'p_filters': filter.toJson(),
      'p_limit': limit,
      'p_offset': offset,
    });
    final m = Map<String, dynamic>.from(res as Map);
    if (filter.isAll && offset == 0) {
      unawaited(WaDeviceCache.write('campaign_audience_all', m));
    }
    return WaAudiencePreview.fromJson(m);
  }

  Future<WaAudiencePreview?> cachedAllPreview() async {
    final m = WaDeviceCache.asMap(
      await WaDeviceCache.read('campaign_audience_all'),
    );
    return m == null ? null : WaAudiencePreview.fromJson(m);
  }

  Future<List<({String car, int count})>> carList() async {
    final res = await _rpc('wa_campaign_car_list');
    return [
      for (final r in (res as List? ?? const []))
        (car: '${(r as Map)['car']}', count: (r['count'] as num?)?.toInt() ?? 0),
    ];
  }

  Future<List<WaReadyTemplate>> readyCatalog() async {
    final rows = await _db
        .from('wa_campaign_ready_catalog')
        .select('ready_key, title_ar, body_ar')
        .order('sort_order')
        .timeout(const Duration(seconds: 15));
    unawaited(WaDeviceCache.write('campaign_ready', rows));
    return [
      for (final r in rows) WaReadyTemplate.fromMap(Map<String, dynamic>.from(r)),
    ];
  }

  Future<List<WaCampaignTemplate>> templates() async {
    final uid = _uid;
    if (uid == null) return const [];
    final rows = await _db
        .from('wa_campaign_templates')
        .select('id, title_ar, body_ar, status, ready_key, reject_reason')
        .eq('tenant_user_id', uid)
        .isFilter('archived_at', null)
        .order('created_at')
        .timeout(const Duration(seconds: 15));
    unawaited(WaDeviceCache.write('campaign_templates', rows));
    return [
      for (final r in rows) WaCampaignTemplate.fromMap(Map<String, dynamic>.from(r)),
    ];
  }

  Future<List<WaCampaign>> campaigns({int limit = 20}) async {
    final uid = _uid;
    if (uid == null) return const [];
    final rows = await _db
        .from('wa_campaigns')
        .select(
          'id, title_ar, status, pause_reason, total, sent, failed, skipped, '
          'created_at, finished_at, template_id, params',
        )
        .eq('tenant_user_id', uid)
        .order('created_at', ascending: false)
        .limit(limit)
        .timeout(const Duration(seconds: 15));
    unawaited(WaDeviceCache.write('campaigns', rows));
    return [for (final r in rows) WaCampaign.fromMap(Map<String, dynamic>.from(r))];
  }

  /// آخر نسخة محفوظة على الجهاز من القوالب والحملات — للعرض الفوري.
  Future<
      ({
        List<WaReadyTemplate> ready,
        List<WaCampaignTemplate> templates,
        List<WaCampaign> campaigns,
      })?> cached() async {
    final ready = await WaDeviceCache.read('campaign_ready');
    final tpls = await WaDeviceCache.read('campaign_templates');
    final camps = await WaDeviceCache.read('campaigns');
    if (ready is! List && tpls is! List && camps is! List) return null;
    List<Map<String, dynamic>> rows(Object? v) => [
          if (v is List)
            for (final r in v)
              if (r is Map) Map<String, dynamic>.from(r),
        ];
    return (
      ready: rows(ready).map(WaReadyTemplate.fromMap).toList(),
      templates: rows(tpls).map(WaCampaignTemplate.fromMap).toList(),
      campaigns: rows(camps).map(WaCampaign.fromMap).toList(),
    );
  }

  Future<List<WaCampaignRecipient>> recipients(
    String campaignId, {
    bool problemsOnly = false,
    int limit = 200,
  }) async {
    var q = _db
        .from('wa_campaign_recipients')
        .select('phone, customer_name, car, status, error')
        .eq('campaign_id', campaignId);
    if (problemsOnly) q = q.inFilter('status', ['failed', 'skipped']);
    final rows = await q
        .order('updated_at', ascending: false)
        .limit(limit)
        .timeout(const Duration(seconds: 15));
    return [
      for (final r in rows)
        WaCampaignRecipient.fromMap(Map<String, dynamic>.from(r)),
    ];
  }

  /// نسخ قالب جاهز للمحل ثم رفعه لواتساب.
  Future<({bool ok, String? templateId, String? messageAr})> useReady(
    String readyKey,
  ) async {
    final id = await _rpc('wa_campaign_template_save', {'p_ready_key': readyKey});
    final sub = await OilChangeWhatsappGatewayService.instance
        .submitCampaignTemplate('$id');
    return (ok: sub.ok, templateId: '$id', messageAr: sub.messageAr);
  }

  /// حفظ قالب يكتبه المحل (جديد أو تعديل) ثم رفعه لواتساب.
  Future<({bool ok, String? templateId, String? messageAr})> saveAndSubmit({
    String? id,
    required String title,
    required String body,
  }) async {
    final problem = waCampaignTemplateProblemAr(body);
    if (problem != null) return (ok: false, templateId: id, messageAr: problem);
    final saved = await _rpc('wa_campaign_template_save', {
      'p_id': id,
      'p_title': title,
      'p_body': body,
    });
    final sub = await OilChangeWhatsappGatewayService.instance
        .submitCampaignTemplate('$saved');
    return (ok: sub.ok, templateId: '$saved', messageAr: sub.messageAr);
  }

  Future<({bool ok, String? messageAr})> submit(String templateId) async {
    final sub = await OilChangeWhatsappGatewayService.instance
        .submitCampaignTemplate(templateId);
    return (ok: sub.ok, messageAr: sub.messageAr);
  }

  Future<void> archiveTemplate(String id) =>
      _rpc('wa_campaign_template_archive', {'p_id': id});

  Future<int> refreshTemplateStatuses() =>
      OilChangeWhatsappGatewayService.instance.refreshCampaignTemplates();

  Future<Map<String, dynamic>> create({
    required String templateId,
    required WaAudienceFilter filter,
    String? offer,
    String? title,
  }) async {
    final res = await _rpc('wa_campaign_create', {
      'p_template_id': templateId,
      'p_filters': filter.toJson(),
      'p_params': {if ((offer ?? '').trim().isNotEmpty) 'offer': offer!.trim()},
      'p_title': title,
    });
    return Map<String, dynamic>.from(res as Map);
  }

  Future<Map<String, dynamic>> cancel(String id) async =>
      Map<String, dynamic>.from(
        await _rpc('wa_campaign_cancel', {'p_campaign_id': id}) as Map,
      );

  Future<Map<String, dynamic>> resume(String id) async =>
      Map<String, dynamic>.from(
        await _rpc('wa_campaign_resume', {'p_campaign_id': id}) as Map,
      );
}
