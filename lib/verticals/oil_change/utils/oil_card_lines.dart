import '../../../utils/iqd_money.dart';
import '../../../utils/iraqi_currency_format.dart';
import 'oil_change_filter_format.dart';
import 'oil_odometer_unit.dart';

/// أسطر بطاقة الغيار على واتساب — سطر لكل ما حدث فعلاً في الزيارة.
///
/// ما لم يُنفَّذ (لا هيدروليك، لا فلتر، بيع منتج فقط…) لا سطر له أبداً،
/// فلا تظهر في الرسالة شرطة ولا عنوان فارغ. نفس الأسطر تُرسل للقالب الرسمي
/// (كل سطر خانة) وتُكتب في الرسالة الحرة لربط QR، فالشكل واحد على الطريقتين.
///
/// خطة: docs/specs/oil_card_whatsapp_shape_plan_ar.md (المرحلة 2).

/// مفاتيح الأسطر بترتيبها الثابت. تطابق `hidden_fields` في `wa_oil_card_settings`
/// و`OIL_CARD_LINE_KEYS` في البوابة.
const List<String> oilCardLineKeys = [
  'car',
  'odometer',
  'oil',
  'hyd_gear',
  'hyd_power',
  'filters',
  'products',
  'services',
  'discount',
  'payment',
  'employee',
  'notes',
];

/// بادئة مفتاح السطر داخل معاملات القالب المرسلة للبوابة (`line_car` …).
const String oilCardLineParamPrefix = 'line_';

/// أطول سطر — ميتا تحد نص القالب بعد التعبئة بـ 1024 حرفاً.
const int oilCardLineMaxLength = 160;

const int _minMeaningfulFils = 500;
const String _sep = ' · ';
const String _listSep = '، ';

class OilCardLine {
  const OilCardLine(this.key, this.text);

  /// أحد [oilCardLineKeys].
  final String key;

  /// السطر كاملاً بعنوانه ورمزه، سطر واحد بلا أسطر جديدة.
  final String text;

  @override
  String toString() => '$key: $text';
}

/// أطول عنوان يكتبه صاحب المحل لحقل.
const int oilCardLabelMaxLength = 30;

/// الترتيب الفعلي: ترتيب المحل أولاً (مفاتيح معروفة بلا تكرار)، ثم الباقي
/// بالترتيب الثابت حتى لا يضيع حقل جديد لم يرتبه المحل.
List<String> resolveOilCardFieldOrder(List<String> custom) {
  final out = <String>[];
  for (final k in custom) {
    if (oilCardLineKeys.contains(k) && !out.contains(k)) out.add(k);
  }
  for (final k in oilCardLineKeys) {
    if (!out.contains(k)) out.add(k);
  }
  return out;
}

/// عنوان صاحب المحل منظَّفاً: سطر واحد، بلا نجوم ولا نقطتين في آخره.
String cleanOilCardLabel(String raw) {
  var t = raw
      .replaceAll(RegExp(r'[\r\n\t*_~]+'), ' ')
      .replaceAll(RegExp(r' {2,}'), ' ')
      .trim();
  while (t.endsWith(':') || t.endsWith('：')) {
    t = t.substring(0, t.length - 1).trim();
  }
  if (t.length > oilCardLabelMaxLength) {
    t = t.substring(0, oilCardLabelMaxLength).trim();
  }
  return t;
}

/// يضع عنوان المحل مكان الرمز والعنوان الافتراضيين في أول السطر.
String _applyLabel(String key, String text, String label) {
  final l = cleanOilCardLabel(label);
  if (l.isEmpty) return text;
  if (key == 'payment') return text.replaceFirst('💰', '*$l:*');
  final head = RegExp(r'^\S+ \*[^*]+:\*');
  return head.hasMatch(text)
      ? text.replaceFirst(head, '*$l:*')
      : '*$l:* $text';
}

/// يبني أسطر البطاقة المعبأة فقط، بترتيب المحل [fieldOrder] (أو الثابت)،
/// وبعناوينه [fieldLabels]، ويتخطى [hiddenFields].
List<OilCardLine> buildOilCardLines({
  required Map<String, dynamic> order,
  String productsSummary = '',
  int priorOpenDebtFils = 0,
  Set<String> hiddenFields = const {},
  List<String> fieldOrder = const [],
  Map<String, String> fieldLabels = const {},
}) {
  String s(String key) => (order[key] ?? '').toString().trim();
  String join(Iterable<String> parts, [String sep = _sep]) =>
      parts.map((p) => p.trim()).where((p) => p.isNotEmpty).join(sep);
  String fmt(int fils) =>
      IraqiCurrencyFormat.formatIqd(IqdMoney.fromFils(fils));

  final values = <String, String>{};

  // 1. السيارة
  final plate = s('deviceSerial');
  final car = join([
    s('deviceName'),
    s('carModel'),
    s('engineSize'),
    if (plate.isNotEmpty) 'لوحة $plate',
  ]);
  if (car.isNotEmpty) values['car'] = '🚗 *السيارة:* $car';

  // 2. العداد
  final unit = OilOdometerUnit.labelOf(order);
  final odoCur = s('odometerCurrent');
  final odoNext = s('odometerNext');
  if (odoCur.isNotEmpty && odoNext.isNotEmpty) {
    values['odometer'] =
        '🔢 *العداد:* $odoCur $unit$_sep*الغيار القادم:* $odoNext $unit';
  } else if (odoCur.isNotEmpty) {
    values['odometer'] = '🔢 *العداد:* $odoCur $unit';
  } else if (odoNext.isNotEmpty) {
    values['odometer'] = '📍 *الغيار القادم:* $odoNext $unit';
  }

  // 3. الزيت
  final oil = join([s('oilType'), s('oilViscosity'), s('oilSize')]);
  if (oil.isNotEmpty) {
    values['oil'] = '🛢️ *الزيت:* $oil';
  } else if (_flag(order['oilCustomerProvided'])) {
    values['oil'] = '🛢️ *الزيت:* من العميل';
  }

  // 4–5. الهيدروليك
  String hydraulic(String prefix) {
    if (_flag(order['${prefix}CustomerProvided'])) return 'من العميل';
    return join([s('${prefix}Type'), s('${prefix}Grade'), s('${prefix}Size')]);
  }

  final gear = hydraulic('hydraulic');
  if (gear.isNotEmpty) values['hyd_gear'] = '🧴 *هيدروليك القير:* $gear';
  final power = hydraulic('powerHydraulic');
  if (power.isNotEmpty) values['hyd_power'] = '🧴 *هيدروليك الباور:* $power';

  // 6. الفلاتر
  final filters = oilFilterLinesFromRow(
    order,
  ).map((f) => f.trim()).where((f) => f.isNotEmpty).toList();
  if (filters.isNotEmpty) {
    final label = filters.length == 1 ? 'الفلتر' : 'الفلاتر';
    values['filters'] = '🔧 *$label:* ${filters.join(_listSep)}';
  }

  // 7. المنتجات
  final products = productsSummary.trim();
  if (products.isNotEmpty) values['products'] = '🛒 *المنتجات:* $products';

  // 8. الخدمات
  final services = s(
    'requestedServices',
  ).split(',').map((e) => e.trim()).where((e) => e.isNotEmpty).toList();
  if (services.isNotEmpty) {
    values['services'] = '📋 *الخدمات:* ${services.join(_listSep)}';
  }

  // 9–10. السعر والدفع
  final agreedF = (order['agreedPriceFils'] as num?)?.toInt();
  final estF = (order['estimatedPriceFils'] as num?)?.toInt() ?? 0;
  final totalF = agreedF ?? estF;
  final paidF = (order['advancePaymentFils'] as num?)?.toInt() ?? 0;
  final remF = totalF > 0 ? (totalF - paidF).clamp(0, totalF) : 0;
  final discountF =
      (estF > _minMeaningfulFils &&
          agreedF != null &&
          agreedF > _minMeaningfulFils &&
          agreedF < estF)
      ? estF - agreedF
      : 0;
  final priorF = priorOpenDebtFils > _minMeaningfulFils ? priorOpenDebtFils : 0;

  if (discountF > _minMeaningfulFils) {
    values['discount'] =
        '🏷️ *قبل التخفيض:* ${fmt(estF)}$_sep*الخصم:* ${fmt(discountF)}';
  }

  final hasTotal = totalF > _minMeaningfulFils;
  final hasPaid = paidF > _minMeaningfulFils;
  final hasRem = remF > _minMeaningfulFils;
  if (hasTotal || priorF > 0) {
    final parts = <String>[
      if (hasTotal) '*الإجمالي:* ${fmt(totalF)}',
      if (hasTotal) hasPaid ? '*المدفوع:* ${fmt(paidF)}' : '*المدفوع:* لا شيء',
      if (hasRem && priorF == 0) '*المتبقي:* ${fmt(remF)}',
      if (hasRem && priorF > 0)
        '*المتبقي:* ${fmt(remF)} + دين سابق ${fmt(priorF)} = ${fmt(remF + priorF)}',
      if (!hasRem && priorF > 0) '*دين سابق:* ${fmt(priorF)}',
      if (hasTotal && !hasRem && priorF == 0 && hasPaid) 'مدفوع بالكامل ✅',
    ];
    values['payment'] = '💰 ${parts.join(_sep)}';
  }

  // 11. الموظف
  final tech = s('technicianName');
  if (tech.isNotEmpty) values['employee'] = '👨‍🔧 *الفني:* $tech';

  // 12. ملاحظات
  final notes = s('issueDescription');
  if (notes.isNotEmpty) values['notes'] = '📝 *ملاحظات:* $notes';

  return [
    for (final key in resolveOilCardFieldOrder(fieldOrder))
      if (values.containsKey(key) && !hiddenFields.contains(key))
        OilCardLine(
          key,
          _oneLine(_applyLabel(key, values[key]!, fieldLabels[key] ?? '')),
        ),
  ];
}

/// الأسطر كمعاملات قالب: `line_car` → السطر. البوابة ترتبها بالترتيب الثابت
/// وتدمجها وتختار القالب حسب عددها؛ المحل القديم بلا هذه المفاتيح يبقى على قالبه.
///
/// [hiddenFields]: لترتيب المحل الخاص. البوابة الحية ترتّب بالمفاتيح الثابتة
/// وتخفي `hidden_fields` بنفسها، فنضع السطر رقم i (بترتيب المحل) في الخانة
/// غير المخفية رقم i (بالترتيب الثابت). هكذا يصل الترتيب كما رتّبه المحل بلا
/// تعديل البوابة، ولا تُسقط البوابة سطراً لأن خانته «مخفية».
Map<String, String> oilCardLinesAsTemplateParams(
  List<OilCardLine> lines, {
  Set<String>? hiddenFields,
}) {
  if (hiddenFields == null) {
    return {
      for (final line in lines) '$oilCardLineParamPrefix${line.key}': line.text,
    };
  }
  final slots = [
    for (final k in oilCardLineKeys)
      if (!hiddenFields.contains(k)) k,
  ];
  return {
    for (var i = 0; i < lines.length && i < slots.length; i++)
      '$oilCardLineParamPrefix${slots[i]}': lines[i].text,
  };
}

bool _flag(Object? raw) {
  if (raw is bool) return raw;
  if (raw is num) return raw != 0;
  final t = (raw ?? '').toString().trim().toLowerCase();
  return t == '1' || t == 'true';
}

/// سطر واحد صالح لمعامل قالب ميتا: بلا أسطر جديدة ولا مسافات طويلة، بطول معقول.
String _oneLine(String raw) {
  var t = raw
      .replaceAll(RegExp(r'[\r\n\t]+'), _listSep)
      .replaceAll(RegExp(r' {2,}'), ' ')
      .trim();
  if (t.length > oilCardLineMaxLength) {
    t = '${t.substring(0, oilCardLineMaxLength - 1)}…';
  }
  return t;
}
