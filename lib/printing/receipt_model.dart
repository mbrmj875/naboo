/// نموذج الإيصال المطبوع، مستقل عن طريقة الطباعة (حرارية أو PDF).
library;

/// نوع العمل الذي يُطبع له الإيصال. لكل نوع قالب خاص.
enum ReceiptKind {
  oilChange('إيصال غيار زيت', 'بطاقة غيار الزيت'),
  directSale('إيصال بيع', 'البيع المباشر'),
  carWash('إيصال غسيل', 'غسيل السيارات'),
  debtPayment('إيصال تسديد دين', 'تسديد دين عميل'),
  expense('سند صرف', 'المصروفات'),
  saleReturn('إيصال استرجاع', 'الاسترجاع'),
  customerStatement('كشف حساب عميل', 'كشف حساب العميل'),
  supplierStatement('كشف حساب مورد', 'كشف حساب المورد'),
  sale('إيصال بيع', 'فاتورة عامة');

  const ReceiptKind(this.title, this.workLabel);

  /// العنوان المطبوع أعلى الإيصال.
  final String title;

  /// اسم العمل في شاشة الإعدادات.
  final String workLabel;

  /// الأعمال التي تظهر في قسم الطباعة لمحل الزيت.
  static const oilShop = [
    oilChange,
    directSale,
    carWash,
    saleReturn,
    debtPayment,
    expense,
    customerStatement,
    supplierStatement,
  ];

  /// أقسام اختيارية يستطيع المالك إخفاءها من هذا القالب.
  List<ReceiptSection> get sections => [
    ..._baseSections,
    if (this != customerStatement && this != supplierStatement)
      ReceiptSection.amountWords,
    ReceiptSection.signature,
  ];

  List<ReceiptSection> get _baseSections => switch (this) {
    oilChange => const [
      ReceiptSection.plate,
      ReceiptSection.car,
      ReceiptSection.odometer,
      ReceiptSection.nextService,
      ReceiptSection.oil,
      ReceiptSection.filters,
      ReceiptSection.technician,
      ReceiptSection.wash,
      ReceiptSection.customer,
      ReceiptSection.payment,
      ReceiptSection.accountBalance,
      ReceiptSection.loyalty,
      ReceiptSection.storeExtras,
    ],
    directSale => const [
      ReceiptSection.customer,
      ReceiptSection.payment,
      ReceiptSection.storeExtras,
    ],
    carWash => const [
      ReceiptSection.plate,
      ReceiptSection.car,
      ReceiptSection.technician,
      ReceiptSection.customer,
      ReceiptSection.payment,
      ReceiptSection.accountBalance,
      ReceiptSection.loyalty,
      ReceiptSection.storeExtras,
    ],
    debtPayment => const [ReceiptSection.cashier, ReceiptSection.storeExtras],
    expense => const [ReceiptSection.cashier],
    saleReturn => const [
      ReceiptSection.customer,
      ReceiptSection.cashier,
      ReceiptSection.storeExtras,
    ],
    customerStatement => const [ReceiptSection.storeExtras],
    supplierStatement => const [],
    sale => const [
      ReceiptSection.customer,
      ReceiptSection.payment,
      ReceiptSection.accountBalance,
      ReceiptSection.storeExtras,
    ],
  };

  /// الطباعة التلقائية بعد الحفظ مفعّلة افتراضياً لأعمال البيع والخدمة فقط.
  bool get autoPrintByDefault =>
      this == oilChange ||
      this == directSale ||
      this == carWash ||
      this == saleReturn;

  /// نسختان للاسترجاع (للزبون وللمحل)، ونسخة لغيره.
  int get defaultCopies => this == saleReturn ? 2 : 1;

  /// اسم قصير لنوع العمل على بطاقة الفاتورة في القوائم.
  String get shortLabel => switch (this) {
    oilChange => 'غيار زيت',
    directSale => 'بيع مباشر',
    carWash => 'غسيل سيارة',
    debtPayment => 'تسديد دين',
    expense => 'مصروف',
    saleReturn => 'استرجاع',
    customerStatement => 'كشف عميل',
    supplierStatement => 'كشف مورد',
    sale => 'بيع',
  };

  /// له إيصال خاص بنوع العمل (لا «إيصال بيع» العام).
  bool get isWorkSpecific =>
      this == oilChange ||
      this == directSale ||
      this == carWash ||
      this == saleReturn;
}

/// قسم اختياري في القالب.
enum ReceiptSection {
  plate('رقم اللوحة'),
  car('السيارة'),
  odometer('العداد'),
  nextService('موعد الغيار القادم'),
  oil('الزيت المستخدم'),
  filters('الفلاتر'),
  technician('الفني / العامل'),
  wash('الغسيل داخل البطاقة'),
  customer('اسم العميل'),
  payment('المدفوع والمتبقي'),
  accountBalance('رصيد حساب العميل (الدين)'),
  cashier('المستلم / المسجِّل'),
  storeExtras('معلومات المحل الإضافية'),
  loyalty('العروض والزيارات'),
  amountWords('المبلغ كتابةً (الورق الكبير)'),
  signature('الختم والتوقيع');

  const ReceiptSection(this.label);
  final String label;
}

/// شكل الطباعة على الورق الكبير (A5 وA4).
enum ReceiptSheetStyle {
  /// تخطيط صفحة: رأس بعمودين، جدول بالسعر، المبلغ كتابةً، الختم والتوقيع.
  formal('فاتورة رسمية'),

  /// الإيصال نفسه بشكله الطويل، مكبَّراً على عرض الصفحة.
  enlarged('إيصال مكبَّر');

  const ReceiptSheetStyle(this.label);
  final String label;
}

/// إعدادات قالب نوع واحد. تُحفظ في إعدادات الطباعة المشتركة للمحل.
class ReceiptTemplate {
  const ReceiptTemplate({
    required this.autoPrint,
    this.copies = 1,
    this.showLogo = true,
    this.showStoreContact = true,
    this.showQr = true,
    this.hidden = const {},
    this.footer = '',
    this.showThanks,
    this.nextServiceMonths = 0,
    this.sheetStyle = ReceiptSheetStyle.formal,
  });

  factory ReceiptTemplate.defaultsFor(ReceiptKind kind) => ReceiptTemplate(
    autoPrint: kind.autoPrintByDefault,
    copies: kind.defaultCopies,
  );

  factory ReceiptTemplate.fromJson(ReceiptKind kind, Object? raw) {
    final d = ReceiptTemplate.defaultsFor(kind);
    if (raw is! Map) return d;
    final hidden = <ReceiptSection>{};
    final h = raw['hidden'];
    if (h is List) {
      for (final name in h) {
        for (final s in ReceiptSection.values) {
          if (s.name == name) hidden.add(s);
        }
      }
    }
    final copies = raw['copies'];
    return ReceiptTemplate(
      autoPrint: raw['autoPrint'] is bool
          ? raw['autoPrint'] as bool
          : d.autoPrint,
      copies: copies is num ? copies.toInt().clamp(1, 3) : d.copies,
      showLogo: raw['showLogo'] is bool ? raw['showLogo'] as bool : d.showLogo,
      showStoreContact: raw['showStoreContact'] is bool
          ? raw['showStoreContact'] as bool
          : d.showStoreContact,
      showQr: raw['showQr'] is bool ? raw['showQr'] as bool : d.showQr,
      hidden: hidden,
      footer: raw['footer'] is String ? (raw['footer'] as String) : d.footer,
      showThanks: raw['showThanks'] is bool ? raw['showThanks'] as bool : null,
      nextServiceMonths: raw['nextServiceMonths'] is num
          ? (raw['nextServiceMonths'] as num).toInt().clamp(0, 24)
          : 0,
      sheetStyle: ReceiptSheetStyle.values.firstWhere(
        (e) => e.name == raw['sheetStyle'],
        orElse: () => ReceiptSheetStyle.formal,
      ),
    );
  }

  /// طباعة تلقائية بعد حفظ العمل.
  final bool autoPrint;

  /// عدد النسخ (1 إلى 3).
  final int copies;
  final bool showLogo;
  final bool showStoreContact;
  final bool showQr;

  /// الأقسام المخفية.
  final Set<ReceiptSection> hidden;

  /// نص أسفل الإيصال خاص بهذا العمل (يُضاف بعد النص العام).
  final String footer;

  /// سطر «شكراً لزيارتكم». `null` = السلوك القديم: يُطبع فقط إن لم يوجد
  /// نص تذييل؛ بعد أن يلمس المالك المفتاح يصير اختياره صريحاً.
  final bool? showThanks;

  /// هل يُطبع سطر الشكر، مع [hasFooterText] = يوجد نص تذييل (عام أو خاص).
  bool thanksShown({required bool hasFooterText}) =>
      showThanks ?? !hasFooterText;

  /// غيار الزيت: تاريخ تقريبي للغيار القادم بعد هذا العدد من الأشهر
  /// (0 = لا يُطبع).
  final int nextServiceMonths;

  /// شكل الطباعة على A5 وA4: فاتورة رسمية أو الإيصال نفسه مكبَّراً.
  final ReceiptSheetStyle sheetStyle;

  bool shows(ReceiptSection s) => !hidden.contains(s);

  @override
  bool operator ==(Object other) =>
      other is ReceiptTemplate &&
      other.autoPrint == autoPrint &&
      other.copies == copies &&
      other.showLogo == showLogo &&
      other.showStoreContact == showStoreContact &&
      other.showQr == showQr &&
      other.footer == footer &&
      other.showThanks == showThanks &&
      other.nextServiceMonths == nextServiceMonths &&
      other.sheetStyle == sheetStyle &&
      other.hidden.length == hidden.length &&
      other.hidden.containsAll(hidden);

  @override
  int get hashCode => Object.hash(
    autoPrint,
    copies,
    showLogo,
    showStoreContact,
    showQr,
    footer,
    showThanks,
    nextServiceMonths,
    sheetStyle,
    Object.hashAllUnordered(hidden),
  );

  Map<String, dynamic> toJson() => {
    'autoPrint': autoPrint,
    'copies': copies,
    'showLogo': showLogo,
    'showStoreContact': showStoreContact,
    'showQr': showQr,
    'hidden': [for (final s in hidden) s.name],
    'footer': footer,
    if (showThanks != null) 'showThanks': showThanks,
    if (nextServiceMonths > 0) 'nextServiceMonths': nextServiceMonths,
    if (sheetStyle != ReceiptSheetStyle.formal) 'sheetStyle': sheetStyle.name,
  };

  ReceiptTemplate copyWith({
    bool? autoPrint,
    int? copies,
    bool? showLogo,
    bool? showStoreContact,
    bool? showQr,
    Set<ReceiptSection>? hidden,
    String? footer,
    bool? showThanks,
    int? nextServiceMonths,
    ReceiptSheetStyle? sheetStyle,
  }) => ReceiptTemplate(
    autoPrint: autoPrint ?? this.autoPrint,
    copies: copies ?? this.copies,
    showLogo: showLogo ?? this.showLogo,
    showStoreContact: showStoreContact ?? this.showStoreContact,
    showQr: showQr ?? this.showQr,
    hidden: hidden ?? this.hidden,
    footer: footer ?? this.footer,
    showThanks: showThanks ?? this.showThanks,
    nextServiceMonths: nextServiceMonths ?? this.nextServiceMonths,
    sheetStyle: sheetStyle ?? this.sheetStyle,
  );
}

/// كل القوالب، مقروءة من حقل `receiptTemplates` في إعدادات الطباعة.
class ReceiptTemplates {
  const ReceiptTemplates(this._raw);

  final Map<String, dynamic> _raw;

  Map<String, dynamic> get _rawMap => _raw;

  /// الحقل كما حُفظ (للتصميم في `receipt_design.dart`).
  Map<String, dynamic> get rawMap => _raw;

  ReceiptTemplate of(ReceiptKind kind) =>
      ReceiptTemplate.fromJson(kind, _raw[kind.name]);

  /// يحفظ إعدادات القالب ويُبقي تصميمه الخاص (`design`) إن وُجد.
  Map<String, dynamic> withTemplate(ReceiptKind kind, ReceiptTemplate t) {
    final old = _raw[kind.name];
    final design = old is Map ? old['design'] : null;
    return {
      ..._raw,
      kind.name: {...t.toJson(), if (design is Map) 'design': design},
    };
  }
}

/// سطر معلومة في رأس الإيصال: «اللوحة: بصرة 12345».
class ReceiptField {
  const ReceiptField(this.label, this.value, {this.section, this.bold = false});

  final String label;
  final String value;
  final ReceiptSection? section;
  final bool bold;
}

/// صنف أو خدمة.
class ReceiptLine {
  const ReceiptLine({
    required this.name,
    required this.totalFils,
    this.quantity,
    this.unitPriceFils,
    this.unit,
  });

  final String name;
  final double? quantity;
  final int? unitPriceFils;
  final String? unit;
  final int totalFils;
}

/// سطر في قسم المجاميع.
class ReceiptTotal {
  const ReceiptTotal(
    this.label,
    this.fils, {
    this.emphasis = false,
    this.section,
  });

  final String label;
  final int fils;
  final ReceiptSection? section;

  /// المبلغ الرئيسي: يُطبع بخط كبير داخل إطار.
  final bool emphasis;
}

/// معلومة بارزة تُطبع داخل صندوق معكوس (أبيض على أسود).
class ReceiptHighlight {
  const ReceiptHighlight(this.label, this.value, {this.section});

  final String label;
  final String value;
  final ReceiptSection? section;
}

/// الإيصال الجاهز للرسم.
class ReceiptDocument {
  const ReceiptDocument({
    required this.kind,
    required this.date,
    this.number,
    this.status,
    this.fields = const [],
    this.lines = const [],
    this.totals = const [],
    this.highlights = const [],
    this.notes = const [],
    this.qrData,
    this.titleOverride,
    this.loyalty,
  });

  final ReceiptKind kind;
  final DateTime date;

  /// رقم الفاتورة أو السند.
  final String? number;

  /// حالة تُطبع تحت العنوان: «نقدي»، «آجل»، «مرتجع».
  final String? status;
  final List<ReceiptField> fields;
  final List<ReceiptLine> lines;
  final List<ReceiptTotal> totals;
  final List<ReceiptHighlight> highlights;
  final List<String> notes;
  final String? qrData;
  final String? titleOverride;

  /// العروض والزيارات (قسم [ReceiptSection.loyalty]).
  final ReceiptLoyalty? loyalty;

  String get title => titleOverride ?? kind.title;

  /// الإيصال نفسه بأسطر معلومات أخرى.
  ReceiptDocument withFields(List<ReceiptField> f) => ReceiptDocument(
    kind: kind,
    date: date,
    number: number,
    status: status,
    fields: f,
    lines: lines,
    totals: totals,
    highlights: highlights,
    notes: notes,
    qrData: qrData,
    titleOverride: titleOverride,
    loyalty: loyalty,
  );

  /// الإيصال نفسه برمز QR آخر (رابط صفحة الفاتورة على naboo.fun).
  ReceiptDocument withQr(String? qr) => ReceiptDocument(
    kind: kind,
    date: date,
    number: number,
    status: status,
    fields: fields,
    lines: lines,
    totals: totals,
    highlights: highlights,
    notes: notes,
    qrData: qr,
    titleOverride: titleOverride,
    loyalty: loyalty,
  );
}

/// سطر العروض والزيارات: نص العرض ونقاط تقدّمه، وعدد زيارات السيارة.
class ReceiptLoyalty {
  const ReceiptLoyalty({this.line, this.done, this.total, this.visit});

  /// «غسلتان من 3 — الغسلة القادمة مجانية».
  final String? line;

  /// التقدّم في العرض: [done] من [total] (نقاط ●●○).
  final int? done;
  final int? total;

  /// رقم زيارة السيارة لتبديل الزيت (1 = أول زيارة).
  final int? visit;

  bool get hasProgress =>
      done != null && total != null && total! >= 2 && total! <= 20;
}

// ------------------------------------------------------------- نمط الإيصال

/// خطوط عربية مضمّنة في التطبيق (لا تحتاج إنترنت).
enum ReceiptFont {
  tajawal('Tajawal', 'تجوال'),
  cairo('Cairo', 'القاهرة'),
  almarai('Almarai', 'المراعي'),
  plex('IBMPlexSansArabic', 'بلكس'),
  naskh('NotoNaskhArabic', 'نسخ'),
  amiri('Amiri', 'أميري'),
  reemKufi('ReemKufi', 'ريم كوفي'),
  changa('Changa', 'شنغا');

  const ReceiptFont(this.family, this.label);
  final String family;
  final String label;
}

/// حجم الخط.
enum ReceiptTextSize {
  small(0.88, 'صغير'),
  medium(1.0, 'متوسط'),
  large(1.14, 'كبير');

  const ReceiptTextSize(this.scale, this.label);
  final double scale;
  final String label;
}

/// شكل العنوان والإجمالي.
enum ReceiptHeaderShape {
  filled('شريط ممتلئ'),
  outlined('إطار'),
  plain('خط تحت النص'),
  ribbon('شريطة بأطراف مشقوقة');

  const ReceiptHeaderShape(this.label);
  final String label;
}

/// لون من لوحة ثابتة (تضمن تبايناً واضحاً على الورق الأبيض).
enum ReceiptColor {
  black(0xFF000000, 'أسود'),
  charcoal(0xFF374151, 'رمادي داكن'),
  navy(0xFF1E3A5F, 'كحلي'),
  blue(0xFF1D4ED8, 'أزرق'),
  green(0xFF166534, 'أخضر'),
  maroon(0xFF881337, 'عنابي'),
  brown(0xFF7C4A12, 'بني ذهبي');

  const ReceiptColor(this.argb, this.label);
  final int argb;
  final String label;
}

/// مظهر الإيصال لكل المحل. الألوان تظهر في الطابعات الملوّنة (طابعة النظام)
/// فقط؛ الطابعة الحرارية تطبع بالأسود دائماً.
class ReceiptStyle {
  const ReceiptStyle({
    this.font = ReceiptFont.tajawal,
    this.size = ReceiptTextSize.medium,
    this.shape = ReceiptHeaderShape.filled,
    this.accent = ReceiptColor.black,
    this.ink = ReceiptColor.black,
  });

  factory ReceiptStyle.fromJson(Object? raw) {
    if (raw is! Map) return const ReceiptStyle();
    T pick<T extends Enum>(List<T> values, Object? v, T d) =>
        values.firstWhere((e) => e.name == v, orElse: () => d);
    return ReceiptStyle(
      font: pick(ReceiptFont.values, raw['font'], ReceiptFont.tajawal),
      size: pick(ReceiptTextSize.values, raw['size'], ReceiptTextSize.medium),
      shape: pick(
        ReceiptHeaderShape.values,
        raw['shape'],
        ReceiptHeaderShape.filled,
      ),
      accent: pick(ReceiptColor.values, raw['accent'], ReceiptColor.black),
      ink: pick(ReceiptColor.values, raw['ink'], ReceiptColor.black),
    );
  }

  final ReceiptFont font;
  final ReceiptTextSize size;
  final ReceiptHeaderShape shape;

  /// لون العنوان والإجمالي والإطارات.
  final ReceiptColor accent;

  /// لون النص.
  final ReceiptColor ink;

  Map<String, dynamic> toJson() => {
    'font': font.name,
    'size': size.name,
    'shape': shape.name,
    'accent': accent.name,
    'ink': ink.name,
  };

  ReceiptStyle copyWith({
    ReceiptFont? font,
    ReceiptTextSize? size,
    ReceiptHeaderShape? shape,
    ReceiptColor? accent,
    ReceiptColor? ink,
  }) => ReceiptStyle(
    font: font ?? this.font,
    size: size ?? this.size,
    shape: shape ?? this.shape,
    accent: accent ?? this.accent,
    ink: ink ?? this.ink,
  );

  @override
  bool operator ==(Object other) =>
      other is ReceiptStyle &&
      other.font == font &&
      other.size == size &&
      other.shape == shape &&
      other.accent == accent &&
      other.ink == ink;

  @override
  int get hashCode => Object.hash(font, size, shape, accent, ink);
}

extension ReceiptTemplatesStyle on ReceiptTemplates {
  static const _key = '_style';

  ReceiptStyle get style => ReceiptStyle.fromJson(_rawMap[_key]);

  Map<String, dynamic> withStyle(ReceiptStyle s) => {
    ..._rawMap,
    _key: s.toJson(),
  };
}
