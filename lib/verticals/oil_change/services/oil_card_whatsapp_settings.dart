import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../utils/app_logger.dart';
import '../models/tenant_whatsapp_gateway_record.dart';
import 'wa_device_cache.dart';

/// شكل بطاقة الغيار على واتساب لكل محل — جدول `wa_oil_card_settings`.
///
/// المرحلة 4 من docs/specs/oil_card_whatsapp_shape_plan_ar.md: المحل يختار
/// صورة الإيصال أو النص، ويخفي أسطراً لا يريدها. البوابة تقرأ نفس الصف عند
/// الإرسال الرسمي؛ والتطبيق يقرؤه لرسالة QR الحرة ولقرار رسم الصورة.
enum OilCardWhatsappMode { image, text }

class OilCardWhatsappSettings {
  const OilCardWhatsappSettings({
    this.mode = OilCardWhatsappMode.image,
    this.hiddenFields = const {},
  });

  /// لا صف = صورة، ولا أسطر مخفية.
  static const defaults = OilCardWhatsappSettings();

  final OilCardWhatsappMode mode;
  final Set<String> hiddenFields;

  bool get isImage => mode == OilCardWhatsappMode.image;

  OilCardWhatsappSettings copyWith({
    OilCardWhatsappMode? mode,
    Set<String>? hiddenFields,
  }) => OilCardWhatsappSettings(
    mode: mode ?? this.mode,
    hiddenFields: hiddenFields ?? this.hiddenFields,
  );

  factory OilCardWhatsappSettings.fromRow(Map<String, dynamic>? row) {
    if (row == null) return defaults;
    final raw = row['hidden_fields'];
    return OilCardWhatsappSettings(
      mode: row['mode'] == 'text'
          ? OilCardWhatsappMode.text
          : OilCardWhatsappMode.image,
      hiddenFields: raw is List
          ? raw
                .map((e) => e.toString())
                .where(oilCardHideableFields.containsKey)
                .toSet()
          : const {},
    );
  }

  Map<String, dynamic> toRow(String userId) => {
    'tenant_user_id': userId,
    'mode': mode.name,
    'hidden_fields': [
      for (final k in oilCardHideableFields.keys)
        if (hiddenFields.contains(k)) k,
    ],
    'updated_at': DateTime.now().toUtc().toIso8601String(),
  };

  @override
  bool operator ==(Object other) =>
      other is OilCardWhatsappSettings &&
      other.mode == mode &&
      setEquals(other.hiddenFields, hiddenFields);

  @override
  int get hashCode => Object.hash(mode, Object.hashAllUnordered(hiddenFields));
}

/// الأسطر التي يستطيع صاحب المحل إخفاءها دائماً (بقية الأسطر هي جوهر الزيارة).
/// المفاتيح تطابق `oilCardLineKeys` وقيد الجدول.
const Map<String, String> oilCardHideableFields = {
  'employee': 'اسم الفني',
  'notes': 'الملاحظات',
  'discount': 'السعر قبل التخفيض والخصم',
  'payment': 'الإجمالي والمدفوع والمتبقي',
};

/// حالة قوالب البطاقة عند واتساب لهذا المحل على مزوده الحالي.
class OilCardTemplateStatus {
  const OilCardTemplateStatus({
    required this.imageApproved,
    required this.imagePending,
    required this.approvedLineTemplates,
    required this.pendingLineTemplates,
  });

  final bool imageApproved;
  final bool imagePending;
  final int approvedLineTemplates;
  final int pendingLineTemplates;

  bool get linesApproved => approvedLineTemplates > 0;

  bool readyFor(OilCardWhatsappMode mode) =>
      mode == OilCardWhatsappMode.image ? imageApproved : linesApproved;

  bool pendingFor(OilCardWhatsappMode mode) =>
      mode == OilCardWhatsappMode.image
      ? imagePending
      : pendingLineTemplates > 0;

  static OilCardTemplateStatus fromRows(Iterable<Map<String, dynamic>> rows) {
    var imageOk = false, imageWait = false, linesOk = 0, linesWait = 0;
    for (final r in rows) {
      final name = (r['template_name'] ?? '').toString();
      final status = (r['status'] ?? '').toString();
      final isImage = name == 'oil_card_image_ar';
      final isLine = RegExp(r'^oil_card_l\d+_ar$').hasMatch(name);
      if (status == 'approved') {
        if (isImage) imageOk = true;
        if (isLine) linesOk++;
      } else if (status == 'pending' || status == 'submitted') {
        if (isImage) imageWait = true;
        if (isLine) linesWait++;
      }
    }
    return OilCardTemplateStatus(
      imageApproved: imageOk,
      imagePending: imageWait,
      approvedLineTemplates: linesOk,
      pendingLineTemplates: linesWait,
    );
  }
}

/// قيمة المزود كما في قاعدة البيانات.
String tenantWhatsappProviderDbValue(TenantWhatsappProvider p) =>
    p == TenantWhatsappProvider.cloudApi ? 'cloud_api' : p.name;

class OilCardWhatsappSettingsService {
  OilCardWhatsappSettingsService._();

  static final OilCardWhatsappSettingsService instance =
      OilCardWhatsappSettingsService._();

  static const _ttl = Duration(minutes: 10);
  /// أثناء الإرسال: قصير حتى لا تتأخر البطاقة. في الشاشة: أطول لشبكة ضعيفة.
  static const _readTimeout = Duration(seconds: 4);
  static const _screenTimeout = Duration(seconds: 12);

  OilCardWhatsappSettings? _cached;
  String? _cachedFor;
  DateTime? _cachedAt;

  @visibleForTesting
  Future<Map<String, dynamic>?> Function(String userId) readRow = _readRow;

  @visibleForTesting
  Future<void> Function(Map<String, dynamic> row) writeRow = _writeRow;

  @visibleForTesting
  void resetForTest() {
    _cached = null;
    _cachedFor = null;
    _cachedAt = null;
    readRow = _readRow;
    writeRow = _writeRow;
  }

  /// الإعدادات (من الذاكرة 10 دقائق). [fresh] لشاشة الإعدادات.
  /// أي فشل يعيد آخر قيمة معروفة أو الافتراضي — لا يوقف الإرسال أبداً.
  Future<OilCardWhatsappSettings> load(
    String userId, {
    bool fresh = false,
  }) async {
    if (userId.isEmpty) return OilCardWhatsappSettings.defaults;
    final at = _cachedAt;
    if (!fresh &&
        _cached != null &&
        _cachedFor == userId &&
        at != null &&
        DateTime.now().difference(at) < _ttl) {
      return _cached!;
    }
    try {
      final row = await readRow(
        userId,
      ).timeout(fresh ? _screenTimeout : _readTimeout);
      unawaited(WaDeviceCache.write('card_settings', {'row': row}));
      return _remember(userId, OilCardWhatsappSettings.fromRow(row));
    } catch (e) {
      AppLogger.warn('oil_card_wa_settings', 'load failed: $e');
      if (fresh) rethrow;
      return _cachedFor == userId && _cached != null
          ? _cached!
          : OilCardWhatsappSettings.defaults;
    }
  }

  /// يحفظ على السيرفر (البوابة تقرأ نفس الصف) ويحدّث الذاكرة.
  Future<void> save(String userId, OilCardWhatsappSettings settings) async {
    await writeRow(settings.toRow(userId));
    _remember(userId, settings);
  }

  OilCardWhatsappSettings _remember(String userId, OilCardWhatsappSettings s) {
    _cached = s;
    _cachedFor = userId;
    _cachedAt = DateTime.now();
    return s;
  }

  /// حالة قوالب البطاقة لهذا المحل على [provider].
  Future<OilCardTemplateStatus> loadTemplateStatus(
    String userId,
    TenantWhatsappProvider provider,
  ) async {
    final rows = await Supabase.instance.client
        .from('tenant_whatsapp_templates')
        .select('template_name, status')
        .eq('tenant_user_id', userId)
        .eq('provider', tenantWhatsappProviderDbValue(provider))
        .like('template_name', 'oil_card_%');
    final list = (rows as List).cast<Map<String, dynamic>>();
    unawaited(WaDeviceCache.write('card_templates_${provider.name}', list));
    return OilCardTemplateStatus.fromRows(list);
  }

  /// آخر حالة قوالب محفوظة على الجهاز — للعرض الفوري.
  Future<OilCardTemplateStatus?> loadTemplateStatusCached(
    TenantWhatsappProvider provider,
  ) async {
    final v = await WaDeviceCache.read('card_templates_${provider.name}');
    if (v is! List) return null;
    return OilCardTemplateStatus.fromRows([
      for (final r in v)
        if (r is Map) Map<String, dynamic>.from(r),
    ]);
  }

  /// آخر إعدادات محفوظة على الجهاز (أو في الذاكرة) — للعرض الفوري.
  Future<OilCardWhatsappSettings?> loadCachedLocal(String userId) async {
    if (_cachedFor == userId && _cached != null) return _cached;
    final m = WaDeviceCache.asMap(await WaDeviceCache.read('card_settings'));
    if (m == null) return null;
    return OilCardWhatsappSettings.fromRow(WaDeviceCache.asMap(m['row']));
  }

  static Future<Map<String, dynamic>?> _readRow(String userId) =>
      Supabase.instance.client
          .from('wa_oil_card_settings')
          .select('mode, hidden_fields')
          .eq('tenant_user_id', userId)
          .maybeSingle();

  static Future<void> _writeRow(Map<String, dynamic> row) async {
    await Supabase.instance.client
        .from('wa_oil_card_settings')
        .upsert(row, onConflict: 'tenant_user_id');
  }
}
