/// ملصق السيارة: رمز QR ثابت للسيارة يُلصق عليها (خطة سجل السيارة،
/// `docs/specs/car_qr_record_plan_ar.md`).
///
/// هذا الملف: تصميم الملصق (يُحفظ مع قوالب المحل ويُزامَن) وطابعة الملصقات
/// (خاصة بهذا الجهاز ولا تُزامَن، مثل طابعة الوصل).
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/widgets.dart' show StringCharacters;
import 'package:shared_preferences/shared_preferences.dart';

import 'car_sticker_templates.dart';
import 'printer_connection.dart';
import 'receipt_design.dart';
import 'receipt_model.dart';

/// مقاس الملصق كما تختاره المحلات: مقاسات لفافات الملصقات الشائعة، ولفافتا
/// الوصل، ومقاس يكتبه المحل بنفسه ([custom]).
enum StickerSize {
  s50x30(50, 30, '50 × 30 مم', 'الأشيع في طابعات الملصقات'),
  s40x30(40, 30, '40 × 30 مم', 'ملصق صغير'),
  s60x40(60, 40, '60 × 40 مم', 'ملصق كبير يُقرأ من بعيد'),
  s50x25(50, 25, '50 × 25 مم', 'شريط عريض'),
  s40x40(40, 40, '40 × 40 مم', 'مربع صغير'),
  s50x50(50, 50, '50 × 50 مم', 'مربع'),
  s30x20(30, 20, '30 × 20 مم', 'صغير جداً'),
  s40x20(40, 20, '40 × 20 مم', 'شريط صغير'),
  s60x30(60, 30, '60 × 30 مم', 'شريط'),
  s70x50(70, 50, '70 × 50 مم', 'كبير'),
  s80x50(80, 50, '80 × 50 مم', 'كبير'),
  s100x50(100, 50, '100 × 50 مم', 'عريض كبير'),
  s100x70(100, 70, '100 × 70 مم', 'كبير جداً'),
  s100x100(100, 100, '100 × 100 مم', 'مربع كبير'),
  s100x150(100, 150, '100 × 150 مم', 'ملصق شحن (طولي)'),
  roll58(48, 40, 'لفافة 58 مم', 'من طابعة الوصل الصغيرة، يُقص باليد'),
  roll80(72, 50, 'لفافة 80 مم', 'من طابعة الوصل الكبيرة، يُقص باليد'),
  custom(50, 30, 'مقاس آخر', 'اكتب العرض والارتفاع بنفسك');

  const StickerSize(this.widthMm, this.heightMm, this.label, this.hint);

  /// عرض منطقة الطباعة بالمم (لفافة 58 تطبع 48 مم، و80 تطبع 72 مم).
  final double widthMm;
  final double heightMm;
  final String label;
  final String hint;

  static const dotsPerMm = 8;

  /// لفافة متصلة بلا فراغ بين الملصقات.
  bool get isRoll => this == roll58 || this == roll80;
}

/// المقاس الفعلي للملصق بعد حلّ «مقاس آخر».
class StickerDims {
  const StickerDims(
    this.widthMm,
    this.heightMm, {
    this.paperWidthMm,
    this.isRoll = false,
  });

  /// حدود المقاس الذي يكتبه المحل.
  static const minMm = 20.0;
  static const maxWidthMm = 110.0;
  static const maxHeightMm = 160.0;

  final double widthMm;
  final double heightMm;

  /// عرض الورقة نفسها (لفافة الوصل أعرض من منطقة الطباعة).
  final double? paperWidthMm;
  final bool isRoll;

  double get paperWidth => paperWidthMm ?? widthMm;
  int get widthDots => (widthMm * StickerSize.dotsPerMm).round();
  int get heightDots => (heightMm * StickerSize.dotsPerMm).round();

  static String _n(double v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

  String get label => '${_n(widthMm)} × ${_n(heightMm)} مم';
}

/// ترتيب الملصق.
enum StickerLayout {
  qrSide('الرمز جانباً والكتابة بجانبه'),
  qrCenter('الرمز في الوسط'),
  banner('شريط اسم المحل في الأعلى'),
  framed('داخل إطار'),
  qrOnly('الرمز وحده كبيراً');

  const StickerLayout(this.label);
  final String label;
}

/// لغة أوامر طابعة الملصقات.
enum PrinterLanguage {
  tspl('TSPL', 'أغلب طابعات الملصقات (Xprinter، TSC، HPRT، Gprinter)'),
  escpos('ESC/POS', 'طابعات الوصل، وبعض طابعات الملصقات'),
  zpl('ZPL', 'طابعات Zebra وما يشبهها');

  const PrinterLanguage(this.label, this.hint);
  final String label;
  final String hint;
}

/// نوع ورق الملصقات في الطابعة.
enum LabelMedia {
  auto('تلقائي', 'لفافة إن اخترت مقاس لفافة، وإلا ملصقات بفراغ'),
  gap(
    'ملصقات بينها فراغ',
    'يتقدم الورق بطول الملصق والفراغ بالضبط (طابعة الوصل)',
  ),
  roll('لفافة متصلة', 'بلا فراغ، تغذية قصيرة ثم قص'),
  sensor('حسّاس الطابعة', 'الطابعة تجد بداية الملصق التالي بنفسها');

  const LabelMedia(this.label, this.hint);
  final String label;
  final String hint;
}

/// اتجاه الملصق في الطابعة بأرباع دورة مع عقارب الساعة.
abstract final class StickerTurns {
  static const labels = <int, String>{
    0: 'كما هو',
    1: 'مدوَّر 90° يميناً',
    2: 'مقلوب 180°',
    3: 'مدوَّر 90° يساراً',
  };

  static int clamp(Object? v) => v is num ? v.toInt() % 4 : 0;
}

/// جواب «كيف خرج ملصق القياس؟».
enum CalibrationAnswer {
  ok('صحيح: السهم للأعلى والإطار كامل'),
  pointsRight('السهم يشير لليمين'),
  pointsLeft('السهم يشير لليسار'),
  pointsDown('السهم يشير للأسفل (مقلوب)'),
  spans('يمتد على ملصقين أو منزاح للأعلى/للأسفل'),
  cut('مقصوص من الجانب');

  const CalibrationAnswer(this.label);
  final String label;

  /// الضبط الجديد بعد الجواب، أو null إن احتاج ضبطاً يدوياً.
  static LabelPrinterConnection? apply(
    CalibrationAnswer a,
    LabelPrinterConnection c,
  ) => switch (a) {
    ok => c,
    // السهم لليمين = الرسم دار مع عقارب الساعة؛ نديره ربعاً عكسها.
    pointsRight => c.copyWith(turns: (c.turns + 3) % 4),
    pointsLeft => c.copyWith(turns: (c.turns + 1) % 4),
    pointsDown => c.copyWith(turns: (c.turns + 2) % 4),
    spans =>
      c.media == LabelMedia.auto || c.media == LabelMedia.sensor
          ? c.copyWith(media: LabelMedia.gap)
          : null,
    cut => null,
  };
}

/// تصميم ملصق السيارة.
class CarStickerDesign {
  const CarStickerDesign({
    this.size = StickerSize.s50x30,
    this.layout = StickerLayout.qrSide,
    this.font = ReceiptFont.tajawal,
    this.textSize = ReceiptTextSize.medium,
    this.palette = const ReceiptPalette(),
    this.qrStyle = ReceiptQrStyle.classic,
    this.qrLogo = false,
    this.showLogo = true,
    this.showStoreName = true,
    this.showPlate = true,
    this.showCaption = true,
    this.caption = defaultCaption,
    this.template,
    this.customWidthMm = 50,
    this.customHeightMm = 30,
  });

  static const defaultCaption = 'امسح لترى سجل سيارتك وموعد غيارك القادم';

  /// أطول نص يُسمح به في سطر الدعوة.
  static const maxCaption = 60;

  final StickerSize size;
  final StickerLayout layout;
  final ReceiptFont font;
  final ReceiptTextSize textSize;

  /// `accent` للشريط والإطار وإطار اللوحة، `ink` للنص، `paper` للخلفية،
  /// و`qr` للرمز.
  final ReceiptPalette palette;
  final ReceiptQrStyle qrStyle;

  /// شعار المحل في وسط الرمز.
  final bool qrLogo;
  final bool showLogo;
  final bool showStoreName;
  final bool showPlate;
  final bool showCaption;
  final String caption;

  /// قالب جاهز من المعرض؛ `null` = الترتيب الحر ([layout]).
  final StickerTemplate? template;

  /// المقاس الذي يكتبه المحل حين يختار [StickerSize.custom].
  final double customWidthMm;
  final double customHeightMm;

  /// المقاس الفعلي للرسم والطباعة.
  StickerDims get dims => switch (size) {
    StickerSize.custom => StickerDims(customWidthMm, customHeightMm),
    StickerSize.roll58 => const StickerDims(
      48,
      40,
      paperWidthMm: 58,
      isRoll: true,
    ),
    StickerSize.roll80 => const StickerDims(
      72,
      50,
      paperWidthMm: 80,
      isRoll: true,
    ),
    _ => StickerDims(size.widthMm, size.heightMm),
  };

  static double _mm(Object? v, double d, double max) {
    final n = v is num ? v.toDouble() : d;
    if (n.isNaN) return d;
    return n.clamp(StickerDims.minMm, max).toDouble();
  }

  factory CarStickerDesign.fromJson(Object? raw) {
    if (raw is! Map) return const CarStickerDesign();
    T pick<T extends Enum>(List<T> values, Object? v, T d) =>
        values.firstWhere((e) => e.name == v, orElse: () => d);
    const d = CarStickerDesign();
    final cap = raw['caption'];
    return CarStickerDesign(
      size: pick(StickerSize.values, raw['size'], d.size),
      layout: pick(StickerLayout.values, raw['layout'], d.layout),
      font: pick(ReceiptFont.values, raw['font'], d.font),
      textSize: pick(ReceiptTextSize.values, raw['textSize'], d.textSize),
      palette: ReceiptPalette.fromJson(raw['palette']),
      qrStyle: pick(ReceiptQrStyle.values, raw['qrStyle'], d.qrStyle),
      qrLogo: raw['qrLogo'] == true,
      showLogo: raw['showLogo'] != false,
      showStoreName: raw['showStoreName'] != false,
      showPlate: raw['showPlate'] != false,
      showCaption: raw['showCaption'] != false,
      caption: cap is String
          ? _clip(cap.trim(), maxCaption)
          : CarStickerDesign.defaultCaption,
      template: StickerTemplate.byName(raw['template']),
      customWidthMm: _mm(raw['customW'], 50, StickerDims.maxWidthMm),
      customHeightMm: _mm(raw['customH'], 30, StickerDims.maxHeightMm),
    );
  }

  static String _clip(String s, int n) =>
      s.characters.length <= n ? s : s.characters.take(n).toString();

  Map<String, dynamic> toJson() => {
    'size': size.name,
    'layout': layout.name,
    'font': font.name,
    'textSize': textSize.name,
    'palette': palette.toJson(),
    'qrStyle': qrStyle.name,
    'qrLogo': qrLogo,
    'showLogo': showLogo,
    'showStoreName': showStoreName,
    'showPlate': showPlate,
    'showCaption': showCaption,
    'caption': caption,
    if (template != null) 'template': template!.name,
    if (size == StickerSize.custom) ...{
      'customW': customWidthMm,
      'customH': customHeightMm,
    },
  };

  CarStickerDesign copyWith({
    StickerSize? size,
    StickerLayout? layout,
    ReceiptFont? font,
    ReceiptTextSize? textSize,
    ReceiptPalette? palette,
    ReceiptQrStyle? qrStyle,
    bool? qrLogo,
    bool? showLogo,
    bool? showStoreName,
    bool? showPlate,
    bool? showCaption,
    String? caption,
    StickerTemplate? template,
    bool clearTemplate = false,
    double? customWidthMm,
    double? customHeightMm,
  }) => CarStickerDesign(
    size: size ?? this.size,
    layout: layout ?? this.layout,
    font: font ?? this.font,
    textSize: textSize ?? this.textSize,
    palette: palette ?? this.palette,
    qrStyle: qrStyle ?? this.qrStyle,
    qrLogo: qrLogo ?? this.qrLogo,
    showLogo: showLogo ?? this.showLogo,
    showStoreName: showStoreName ?? this.showStoreName,
    showPlate: showPlate ?? this.showPlate,
    showCaption: showCaption ?? this.showCaption,
    caption: caption == null ? this.caption : _clip(caption, maxCaption),
    template: clearTemplate ? null : (template ?? this.template),
    customWidthMm: customWidthMm == null
        ? this.customWidthMm
        : _mm(customWidthMm, 50, StickerDims.maxWidthMm),
    customHeightMm: customHeightMm == null
        ? this.customHeightMm
        : _mm(customHeightMm, 30, StickerDims.maxHeightMm),
  );

  /// تصميم الإيصال الذي يرسم به [ReceiptRenderer.qrImage] رمز الملصق.
  ReceiptDesign get qrDesign =>
      ReceiptDesign(qrStyle: qrStyle, qrLogo: qrLogo, palette: palette);

  /// تباين الرمز مع الخلفية: أقل من 3 يصعب على الكاميرا قراءته.
  double get qrContrast => ReceiptDesign.contrast(
    palette.of(ReceiptColorSlot.qr),
    palette.of(ReceiptColorSlot.paper),
  );

  @override
  bool operator ==(Object other) =>
      other is CarStickerDesign &&
      jsonEncode(other.toJson()) == jsonEncode(toJson());

  @override
  int get hashCode => jsonEncode(toJson()).hashCode;
}

/// إعداد «سجل السيارة برمز QR» للمحل كله (خطة سجل السيارة 3.5 و3.7).
/// يُحفظ مع قوالب المحل فيُزامَن بين أجهزته، والميزة مطفأة في البداية.
class CarRecordSettings {
  const CarRecordSettings({this.enabled = false, this.autoFirstVisit = true});

  /// الطباعة التلقائية والسؤال بعد حفظ بطاقة الغيار.
  final bool enabled;

  /// سيارة بلا ملصق: يُطبع ملصقها تلقائياً. مطفأ = يُسأل الموظف.
  final bool autoFirstVisit;

  factory CarRecordSettings.fromJson(Object? raw) => raw is Map
      ? CarRecordSettings(
          enabled: raw['enabled'] == true,
          autoFirstVisit: raw['autoFirstVisit'] != false,
        )
      : const CarRecordSettings();

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'autoFirstVisit': autoFirstVisit,
  };

  CarRecordSettings copyWith({bool? enabled, bool? autoFirstVisit}) =>
      CarRecordSettings(
        enabled: enabled ?? this.enabled,
        autoFirstVisit: autoFirstVisit ?? this.autoFirstVisit,
      );
}

/// قراءة تصميم الملصق وحفظه في قوالب المحل (`receiptTemplates._sticker`).
extension CarStickerTemplates on ReceiptTemplates {
  static const _key = '_sticker';

  CarStickerDesign get stickerDesign => CarStickerDesign.fromJson(rawMap[_key]);

  static const _recordKey = '_carRecord';

  CarRecordSettings get carRecord =>
      CarRecordSettings.fromJson(rawMap[_recordKey]);

  Map<String, dynamic> withCarRecord(CarRecordSettings r) => {
    ...rawMap,
    _recordKey: r.toJson(),
  };

  Map<String, dynamic> withStickerDesign(CarStickerDesign d) => {
    ...rawMap,
    _key: d.toJson(),
  };
}

/// طابعة الملصقات على هذا الجهاز. لا تُزامَن: كل جهاز له طابعته.
///
/// الأنواع نفسها التي لطابعة الوصل:
/// - بلوتوث (Classic).
/// - شبكة: Wi-Fi أو كابل شبكة، على المنفذ 9100.
/// - النظام: طابعة مثبّتة بتعريفها على الحاسوب، ومنها طابعات كابل USB.
class LabelPrinterConnection {
  const LabelPrinterConnection({
    this.type = PrinterType.none,
    this.language = PrinterLanguage.tspl,
    this.btAddress = '',
    this.btName = '',
    this.lanHost = '',
    this.lanPort = 9100,
    this.turns = 0,
    this.media = LabelMedia.auto,
    this.gapMm = 2,
    this.shiftXMm = 0,
    this.shiftYMm = 0,
    this.headMm = 0,
  });

  static const _key = 'naboo.label_printer.v1';

  /// عروض رؤوس طابعات الوصل المعروفة (0 = بلا حد).
  static const headOptions = <int, String>{
    0: 'تلقائي',
    48: '48 مم (لفافة 58)',
    72: '72 مم (لفافة 80)',
    104: '104 مم (4 إنش)',
  };
  static const maxGapMm = 10.0;
  static const maxShiftMm = 8.0;

  /// اتجاه الملصق في هذه الطابعة ([StickerTurns]).
  final int turns;
  final LabelMedia media;

  /// الفراغ بين ملصقين على اللفّة.
  final double gapMm;

  /// إزاحة الرسم داخل الملصق (موجب = يمين / أسفل كما يخرج من الطابعة).
  final double shiftXMm;
  final double shiftYMm;

  /// عرض رأس طابعة الوصل بالمم لـ ESC/POS؛ 0 = بلا حد.
  final int headMm;

  /// اللفافة المتصلة فعلاً بعد «تلقائي».
  bool continuousFor(StickerDims dims) => switch (media) {
    LabelMedia.auto => dims.isRoll,
    LabelMedia.roll => true,
    _ => false,
  };

  /// مقاس الملصق كما هو على اللفّة: (عبر الطابعة، باتجاه الخروج).
  (double across, double along) physicalFor(StickerDims dims) => turns.isOdd
      ? (dims.heightMm, dims.widthMm)
      : (dims.paperWidth, dims.heightMm);

  static double _clampD(Object? v, double d, double lo, double hi) {
    final n = v is num ? v.toDouble() : d;
    if (n.isNaN) return d;
    return n.clamp(lo, hi).toDouble();
  }

  final PrinterType type;
  final PrinterLanguage language;
  final String btAddress;
  final String btName;
  final String lanHost;
  final int lanPort;

  /// تُرسل لها أوامر مباشرة (بلوتوث أو شبكة)، فتطبع أبيض وأسود.
  bool get isDirect => type == PrinterType.bluetooth || type == PrinterType.lan;

  bool get isConfigured => switch (type) {
    PrinterType.none => false,
    PrinterType.bluetooth => btAddress.isNotEmpty,
    PrinterType.lan => lanHost.trim().isNotEmpty,
    PrinterType.system => true,
  };

  String get summary => switch (type) {
    PrinterType.none => 'لم تُربط طابعة ملصقات',
    PrinterType.bluetooth =>
      btAddress.isEmpty
          ? 'بلوتوث — اختر الطابعة'
          : 'بلوتوث: ${btName.isEmpty ? btAddress : btName} · ${language.label}',
    PrinterType.lan =>
      lanHost.isEmpty
          ? 'شبكة — أدخل العنوان'
          : 'شبكة: $lanHost:$lanPort · ${language.label}',
    PrinterType.system => 'طابعة النظام (بتعريفها) · PDF',
  };

  Map<String, dynamic> toJson() => {
    'type': type.name,
    'language': language.name,
    'btAddress': btAddress,
    'btName': btName,
    'lanHost': lanHost,
    'lanPort': lanPort,
    'turns': turns,
    'media': media.name,
    'gapMm': gapMm,
    'shiftXMm': shiftXMm,
    'shiftYMm': shiftYMm,
    'headMm': headMm,
  };

  factory LabelPrinterConnection.fromJson(Map<String, dynamic> m) =>
      LabelPrinterConnection(
        type: PrinterType.values.firstWhere(
          (e) => e.name == m['type'],
          orElse: () => PrinterType.none,
        ),
        language: PrinterLanguage.values.firstWhere(
          (e) => e.name == m['language'],
          orElse: () => PrinterLanguage.tspl,
        ),
        btAddress: (m['btAddress'] ?? '').toString(),
        btName: (m['btName'] ?? '').toString(),
        lanHost: (m['lanHost'] ?? '').toString().trim(),
        lanPort: (m['lanPort'] as num?)?.toInt() ?? 9100,
        turns: StickerTurns.clamp(m['turns']),
        media: LabelMedia.values.firstWhere(
          (e) => e.name == m['media'],
          orElse: () => LabelMedia.auto,
        ),
        gapMm: _clampD(m['gapMm'], 2, 0, maxGapMm),
        shiftXMm: _clampD(m['shiftXMm'], 0, -maxShiftMm, maxShiftMm),
        shiftYMm: _clampD(m['shiftYMm'], 0, -maxShiftMm, maxShiftMm),
        headMm: headOptions.containsKey(m['headMm']) ? m['headMm'] as int : 0,
      );

  LabelPrinterConnection copyWith({
    PrinterType? type,
    PrinterLanguage? language,
    String? btAddress,
    String? btName,
    String? lanHost,
    int? lanPort,
    int? turns,
    LabelMedia? media,
    double? gapMm,
    double? shiftXMm,
    double? shiftYMm,
    int? headMm,
  }) => LabelPrinterConnection(
    type: type ?? this.type,
    language: language ?? this.language,
    btAddress: btAddress ?? this.btAddress,
    btName: btName ?? this.btName,
    lanHost: lanHost ?? this.lanHost,
    lanPort: lanPort ?? this.lanPort,
    turns: turns == null ? this.turns : StickerTurns.clamp(turns),
    media: media ?? this.media,
    gapMm: gapMm == null ? this.gapMm : _clampD(gapMm, 2, 0, maxGapMm),
    shiftXMm: shiftXMm == null
        ? this.shiftXMm
        : _clampD(shiftXMm, 0, -maxShiftMm, maxShiftMm),
    shiftYMm: shiftYMm == null
        ? this.shiftYMm
        : _clampD(shiftYMm, 0, -maxShiftMm, maxShiftMm),
    headMm: headMm == null
        ? this.headMm
        : (headOptions.containsKey(headMm) ? headMm : 0),
  );

  static Future<LabelPrinterConnection> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw != null && raw.isNotEmpty) {
        return LabelPrinterConnection.fromJson(
          Map<String, dynamic>.from(jsonDecode(raw) as Map),
        );
      }
    } catch (_) {}
    return const LabelPrinterConnection();
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(toJson()));
  }
}

/// ما يُكتب على الملصق.
class CarStickerData {
  const CarStickerData({
    required this.url,
    this.storeName = '',
    this.plate = '',
    this.logoBytes,
  });

  final String url;
  final String storeName;
  final String plate;
  final Uint8List? logoBytes;

  /// للمعاينة والطباعة التجريبية.
  static const sampleUrl = 'https://naboo.fun/c/SampleCarRecord000000';
  static const samplePlate = 'بصرة 123456 أ';
}
