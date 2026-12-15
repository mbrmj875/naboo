import 'dart:async';

import 'package:flutter/foundation.dart';
import 'oil_change_whatsapp_gateway_service.dart';
import 'wa_device_cache.dart';

/// قوالب المحل لرسائل واتساب التلقائية: لكل نوع قوالب جاهزة وقوالب يبنيها
/// صاحب المحل (حتى [waCustomTextMaxPerKind])، كل واحد يمر بموافقة ميتا،
/// والإرسال بما يختاره المالك فقط — لا انتقال تلقائي. يطابق
/// `supabase/functions/whatsapp-gateway/lifecycle/custom_text.ts`.
/// الخطة: docs/specs/oil_card_text_custom_plan_ar.md (§10).
enum WaCustomTextKind {
  oilCard('oil_card', 'بطاقة الغيار'),
  debt('debt', 'تذكير الدين'),
  followup('followup', 'تذكير الغيار');

  const WaCustomTextKind(this.id, this.titleAr);
  final String id;
  final String titleAr;

  static WaCustomTextKind? fromId(String? id) {
    for (final k in values) {
      if (k.id == id) return k;
    }
    return null;
  }
}

class WaCustomTextToken {
  const WaCustomTextToken(this.token, this.key, this.example, this.hintAr);
  final String token;
  final String key;
  final String example;
  final String hintAr;
}

const Map<WaCustomTextKind, List<WaCustomTextToken>> waCustomTextTokens = {
  WaCustomTextKind.oilCard: [
    WaCustomTextToken('{الاسم}', 'customer', 'أحمد', 'اسم الزبون'),
    WaCustomTextToken('{المحل}', 'shop', 'مركز النور', 'اسم محلك'),
    WaCustomTextToken('{السيارة}', 'car', 'تويوتا كامري', 'السيارة'),
    WaCustomTextToken('{اللوحة}', 'plate', '12345 بغداد', 'رقم اللوحة'),
    WaCustomTextToken('{العداد}', 'odo_current', '148000 كم', 'قراءة العداد'),
    WaCustomTextToken('{الغيار_القادم}', 'odo_next', '153000 كم', 'موعد الغيار القادم'),
    WaCustomTextToken('{الزيت}', 'oil', 'توتال 10W40 4 لتر', 'الزيت'),
    WaCustomTextToken('{الإجمالي}', 'total', '35,000 د.ع', 'المبلغ الكلي'),
    WaCustomTextToken('{المتبقي}', 'remaining', 'لا شيء', 'المتبقي على الزبون'),
    WaCustomTextToken('{الفني}', 'employee', 'علي', 'اسم الفني'),
    WaCustomTextToken(
      '{التفاصيل}',
      'details',
      '🛢️ *الزيت:* توتال 10W40 · 🔧 *الفلتر:* فلتر تويوتا',
      'كل أسطر الزيارة بترتيبك',
    ),
  ],
  WaCustomTextKind.debt: [
    WaCustomTextToken('{الاسم}', 'customer', 'أحمد', 'اسم الزبون'),
    WaCustomTextToken('{المحل}', 'shop', 'مركز النور', 'اسم محلك'),
    WaCustomTextToken('{المبلغ}', 'amount', '75,000 د.ع', 'مبلغ الدين'),
    WaCustomTextToken('{منذ}', 'since', '1/10/2026', 'تاريخ أقدم فاتورة'),
  ],
  WaCustomTextKind.followup: [
    WaCustomTextToken('{الاسم}', 'customer', 'أحمد', 'اسم الزبون'),
    WaCustomTextToken('{المحل}', 'shop', 'مركز النور', 'اسم محلك'),
    WaCustomTextToken('{السيارة}', 'car', 'تويوتا', 'السيارة'),
    WaCustomTextToken('{آخر_قراءة}', 'odo_current', '148000 كم', 'آخر قراءة عداد'),
    WaCustomTextToken('{القراءة_اللاحقة}', 'odo_next', '153000 كم', 'موعد الغيار القادم'),
    WaCustomTextToken('{تاريخ_الغيار}', 'visit_date', '22-10-2026', 'تاريخ آخر غيار'),
  ],
};

/// حد قوالب المحل لكل نوع (حد قوالب ميتا على الرقم المشترك) — قرار المالك 2026-12-15.
const int waCustomTextMaxPerKind = 5;

/// نص مقترح يبدأ منه صاحب المحل.
const Map<WaCustomTextKind, String> waCustomTextStarter = {
  WaCustomTextKind.oilCard: 'أهلاً {الاسم}، شكراً لزيارتكم {المحل} 🙏\n\n'
      'تفاصيل خدمة سيارتك {السيارة}:\n{التفاصيل}\n\n'
      'الغيار القادم عند {الغيار_القادم}. ننتظركم دائماً.',
  WaCustomTextKind.debt: 'مرحباً {الاسم}،\n'
      'نذكّرك بمبلغ {المبلغ} لدى {المحل} منذ {منذ}.\n'
      'نرجو التسديد بأقرب وقت، وشكراً لك.',
  WaCustomTextKind.followup: 'مرحباً {الاسم}،\n'
      'تحية طيبة من {المحل}.\n\n'
      'سيارتكم {السيارة} صار وقت صيانة غيار الزيت.\n'
      'آخر قراءة سجّلناها {آخر_قراءة}، والموعد التقريبي {القراءة_اللاحقة}.\n\n'
      'إذا مناسب، نرتّب لكم موعد بالمحل. أهلاً وسهلاً.',
};

const int waCustomTextMaxLength = 900;

const _promoWords = ['خصم', 'تخفيض', 'مجان', 'هدية', 'هدايا', 'تنزيلات'];

bool waCustomTextHasPromo(String text) {
  final words = text
      .replaceAll(RegExp(r'[{}*_~.,،!؟?:\n]'), ' ')
      .split(RegExp(r'\s+'))
      .where((w) => w.isNotEmpty);
  for (final w in words) {
    final bare = w.replaceFirst(RegExp(r'^(وال|بال|فال|لل|ال|و|ب|ف)'), '');
    if (bare == 'عرض' || bare == 'عروض') return true;
    if (_promoWords.any(bare.contains)) return true;
  }
  return false;
}

/// نفس فحص البوابة: سبب رفض بالعربي قبل الرفع، أو null.
String? waCustomTextProblemAr(WaCustomTextKind kind, String raw) {
  final text = raw.trim();
  final tokens = waCustomTextTokens[kind]!;
  if (text.isEmpty) return 'اكتب نص الرسالة أولاً.';
  if (text.length > waCustomTextMaxLength) {
    return 'النص طويل — $waCustomTextMaxLength حرف كحد أقصى.';
  }
  if (text.contains('{{') || text.contains('}}')) {
    return 'استخدم أزرار الإضافة لا الأقواس الإنجليزية.';
  }
  final known = tokens.map((t) => t.token).toSet();
  for (final m in RegExp(r'\{[^{}\n]{1,24}\}').allMatches(text)) {
    if (!known.contains(m.group(0))) {
      return 'في النص متغير غير معروف: ${m.group(0)}. استعمل الأزرار.';
    }
  }
  var body = text;
  var n = 0;
  for (final t in tokens) {
    if (body.contains(t.token)) body = body.replaceAll(t.token, '{{${++n}}}');
  }
  if (RegExp(r'^\{\{\d+\}\}').hasMatch(body)) {
    return 'واتساب يرفض نصاً يبدأ بمتغير. ابدأ بكلمة، مثل «مرحباً {الاسم}».';
  }
  if (RegExp(r'\{\{\d+\}\}[\s.!،؟?✨🙏]*$').hasMatch(body)) {
    return 'واتساب يرفض نصاً ينتهي بمتغير. أضف جملة في النهاية، مثل «شكراً لكم».';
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
  if (waCustomTextHasPromo(text)) {
    return 'احذف كلمات الترويج (خصم، عرض، تخفيض، مجاناً، هدية): واتساب '
        'يحوّل الرسالة لإعلان فتتوقف أو يغلو سعرها. للعروض استعمل الرسائل الجماعية.';
  }
  return null;
}

/// يملأ النص بالقيم للمعاينة. القيمة الغائبة → مثالها
/// في المعاينة [useExamples]، أو شرطة.
String renderWaCustomText(
  WaCustomTextKind kind,
  String body,
  Map<String, String> values, {
  bool useExamples = false,
}) {
  var out = body;
  for (final t in waCustomTextTokens[kind]!) {
    final v = (values[t.key] ?? '').trim();
    out = out.replaceAll(
      t.token,
      v.isNotEmpty && v != '-' ? v : (useExamples ? t.example : '-'),
    );
  }
  return out.trim();
}

class WaCustomText {
  const WaCustomText({
    required this.id,
    required this.kind,
    required this.body,
    required this.status,
    this.title,
    this.lastError,
  });

  final String id;
  final WaCustomTextKind kind;
  final String? title;
  final String body;

  /// حالته عند ميتا: pending | approved | rejected | paused | disabled
  final String status;
  final String? lastError;

  bool get approved => status == 'approved';
  bool get waiting => status == 'pending' || status == 'paused';

  String get statusAr {
    switch (status) {
      case 'approved':
        return 'وافقت ميتا ✅';
      case 'pending':
        return 'بانتظار موافقة ميتا ⏳';
      case 'rejected':
        return 'رفضته ميتا ✖';
      case 'paused':
      case 'disabled':
        return 'أوقفته ميتا ✖';
      default:
        return status;
    }
  }

  static WaCustomText? fromRow(Map<String, dynamic> m) {
    final kind = WaCustomTextKind.fromId(m['kind']?.toString());
    final id = m['id']?.toString() ?? '';
    if (kind == null || id.isEmpty) return null;
    final title = (m['title'] ?? '').toString().trim();
    return WaCustomText(
      id: id,
      kind: kind,
      title: title.isEmpty ? null : title,
      body: (m['body_ar'] ?? '').toString(),
      status: (m['status'] ?? 'pending').toString(),
      lastError: m['last_error']?.toString(),
    );
  }
}

/// قوالب المحل واختياراته لكل نوع.
class WaCustomTextState {
  const WaCustomTextState({
    this.texts = const [],
    this.choices = const {},
    this.official = true,
  });

  final List<WaCustomText> texts;

  /// المستعمل لكل نوع: id قالب، أو غائب = الجاهز.
  final Map<WaCustomTextKind, String> choices;
  final bool official;

  List<WaCustomText> of(WaCustomTextKind kind) =>
      texts.where((t) => t.kind == kind).toList();

  WaCustomText? chosen(WaCustomTextKind kind) {
    final id = choices[kind];
    if (id == null) return null;
    for (final t in texts) {
      if (t.id == id) return t;
    }
    return null;
  }

  bool full(WaCustomTextKind kind) => of(kind).length >= waCustomTextMaxPerKind;

  static WaCustomTextState fromJson(Object? v) {
    if (v is List) return WaCustomTextState(texts: _texts(v)); // نسخة جهاز قديمة
    if (v is! Map) return const WaCustomTextState();
    final choices = <WaCustomTextKind, String>{};
    for (final c in (v['choices'] as List?) ?? const []) {
      if (c is! Map) continue;
      final k = WaCustomTextKind.fromId(c['kind']?.toString());
      final id = c['custom_text_id']?.toString() ?? '';
      if (k != null && id.isNotEmpty) choices[k] = id;
    }
    return WaCustomTextState(
      texts: _texts((v['texts'] as List?) ?? const []),
      choices: choices,
      official: v['official'] != false,
    );
  }

  static List<WaCustomText> _texts(List<dynamic> rows) => [
        for (final r in rows)
          if (r is Map) WaCustomText.fromRow(Map<String, dynamic>.from(r)),
      ].whereType<WaCustomText>().toList();
}

typedef WaCustomTextResult = ({bool ok, String? status, String messageAr});

/// قراءة قوالب المحل (من الجهاز أولاً ثم الخادم) وإدارتها عبر البوابة.
class WaCustomTextService {
  WaCustomTextService._();
  static final WaCustomTextService instance = WaCustomTextService._();

  static const _cacheKey = 'custom_texts_v2';

  WaCustomTextState? _memory;

  @visibleForTesting
  Future<Map<String, dynamic>?> Function()? readOverride;

  @visibleForTesting
  void resetForTest() {
    _memory = null;
    readOverride = null;
  }

  /// آخر ما حُفظ على الجهاز — للعرض الفوري.
  Future<WaCustomTextState> cached() async {
    if (_memory != null) return _memory!;
    return WaCustomTextState.fromJson(await WaDeviceCache.read(_cacheKey));
  }

  /// من الخادم (البوابة تسأل ميتا عن المنتظر منها).
  Future<WaCustomTextState> load() async {
    final r = readOverride != null
        ? await readOverride!()
        : await OilChangeWhatsappGatewayService.instance.customTextStatus();
    if (r == null || r['ok'] != true) return cached();
    final json = {
      'texts': r['texts'] ?? const [],
      'choices': r['choices'] ?? const [],
      'official': r['official'] != false,
    };
    unawaited(WaDeviceCache.write(_cacheKey, json));
    return _memory = WaCustomTextState.fromJson(json);
  }

  WaCustomTextResult _result(Map<String, dynamic> r, String fail) {
    _memory = null;
    return (
      ok: r['ok'] == true,
      status: r['status']?.toString(),
      messageAr: (r['message_ar'] ?? (r['ok'] == true ? 'تم.' : fail)).toString(),
    );
  }

  /// يبني قالباً جديداً ويرفعه لميتا. لا يغيّر ما يُرسل الآن.
  Future<WaCustomTextResult> submit(
    WaCustomTextKind kind,
    String body, {
    String? title,
  }) async {
    final problem = waCustomTextProblemAr(kind, body);
    if (problem != null) return (ok: false, status: null, messageAr: problem);
    final r = await OilChangeWhatsappGatewayService.instance.submitCustomText(
      kind: kind.id,
      body: body.trim(),
      title: title,
    );
    return _result(r, 'تعذّر الإرسال.');
  }

  /// يختار قالب الإرسال: [customTextId] لقالب وافقت عليه ميتا، أو null = الجاهز.
  Future<WaCustomTextResult> choose(
    WaCustomTextKind kind,
    String? customTextId,
  ) async {
    final r = await OilChangeWhatsappGatewayService.instance.chooseCustomText(
      kind: kind.id,
      id: customTextId,
    );
    return _result(r, 'تعذّر الحفظ.');
  }

  Future<WaCustomTextResult> delete(String customTextId) async {
    final r = await OilChangeWhatsappGatewayService.instance.deleteCustomText(
      id: customTextId,
    );
    return _result(r, 'تعذّر الحذف.');
  }
}
