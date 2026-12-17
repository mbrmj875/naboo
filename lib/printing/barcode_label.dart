/// ملصق باركود المنتج: البيانات، والتصاميم، والرسم بنقاط الطابعة.
///
/// يُرسم صورةً بالأبيض والأسود بنقاط الطابعة (8 نقاط/مم) وبخطوط مدمجة في
/// التطبيق، فيعمل بلا إنترنت ويطبع مباشرة على طابعة الملصقات كملصق السيارة.
/// عرض أصغر خط في الباركود عدد صحيح من النقاط، وحوله فراغ صامت كافٍ.
library;

import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:barcode/barcode.dart' as bc;
import 'package:flutter/painting.dart' show TextAlign, TextDirection;
import 'package:shared_preferences/shared_preferences.dart';

import 'car_sticker.dart' show StickerDims, StickerSize;
import 'receipt_model.dart' show ReceiptTemplates;
import 'receipt_renderer.dart' show RenderedReceipt;

const _sans = 'Cairo';
const _num = 'Rubik';
const _black = ui.Color(0xFF000000);
const _white = ui.Color(0xFFFFFFFF);

/// ما يُكتب على ملصق منتج واحد.
class BarcodeLabelData {
  const BarcodeLabelData({
    required this.name,
    required this.barcode,
    this.spec = '',
    this.price = 0,
    this.byWeight = false,
    this.storeName = '',
    this.logoBytes,
  });

  final String name;
  final String barcode;

  /// اللزوجة أو الحجم، مثل «5W-30 · 4 لتر».
  final String spec;
  final double price;
  final bool byWeight;
  final String storeName;
  final Uint8List? logoBytes;

  String get priceText {
    final n = price.isFinite ? price.round() : 0;
    final s = n.abs().toString();
    final b = StringBuffer(n < 0 ? '-' : '');
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
      b.write(s[i]);
    }
    return byWeight ? '$b د.ع/كغم' : '$b د.ع';
  }
}

/// تصاميم الملصق. كل تصميم يتكيف مع المقاس (عريض، صغير، طولي).
enum BarcodeLabelStyle {
  classic('كلاسيكي', 'الشعار واسم المحل فوق، ثم الاسم والسعر والباركود'),
  priceTag('السعر بارز', 'السعر في مربع أسود كبير بجانب الاسم'),
  band('شريط المحل', 'شريط أسود فيه اسم المحل والشعار في الأعلى'),
  minimal('بسيط', 'الاسم والباركود والسعر فقط، للملصقات الصغيرة');

  const BarcodeLabelStyle(this.label, this.hint);
  final String label;
  final String hint;
}

/// ما يظهر على الملصق. التصميم وما يظهر يُحفظان للمحل ويُزامَنان؛ المقاس
/// من ورق طابعة هذا الجهاز ([BarcodeLabelPaper]).
class BarcodeLabelDesign {
  const BarcodeLabelDesign({
    this.style = BarcodeLabelStyle.priceTag,
    this.widthMm = 50,
    this.heightMm = 30,
    this.showLogo = true,
    this.showStore = true,
    this.showName = true,
    this.showSpec = true,
    this.showPrice = true,
  });

  final BarcodeLabelStyle style;
  final double widthMm;
  final double heightMm;
  final bool showLogo;
  final bool showStore;
  final bool showName;
  final bool showSpec;
  final bool showPrice;

  StickerDims get dims => StickerDims(widthMm, heightMm, paperWidthMm: widthMm);

  BarcodeLabelDesign copyWith({
    BarcodeLabelStyle? style,
    double? widthMm,
    double? heightMm,
    bool? showLogo,
    bool? showStore,
    bool? showName,
    bool? showSpec,
    bool? showPrice,
  }) => BarcodeLabelDesign(
    style: style ?? this.style,
    widthMm: widthMm ?? this.widthMm,
    heightMm: heightMm ?? this.heightMm,
    showLogo: showLogo ?? this.showLogo,
    showStore: showStore ?? this.showStore,
    showName: showName ?? this.showName,
    showSpec: showSpec ?? this.showSpec,
    showPrice: showPrice ?? this.showPrice,
  );

  /// التصميم بمقاس ورق هذا الجهاز.
  BarcodeLabelDesign onPaper(BarcodeLabelPaper p) =>
      copyWith(widthMm: p.widthMm, heightMm: p.heightMm);

  Map<String, dynamic> toJson() => {
    'style': style.name,
    'logo': showLogo,
    'store': showStore,
    'name': showName,
    'spec': showSpec,
    'price': showPrice,
  };

  factory BarcodeLabelDesign.fromJson(Object? raw) {
    final m = raw is Map ? raw : const {};
    bool b(String k) => m[k] is bool ? m[k] as bool : true;
    return BarcodeLabelDesign(
      style: BarcodeLabelStyle.values.firstWhere(
        (e) => e.name == m['style'],
        orElse: () => BarcodeLabelStyle.priceTag,
      ),
      showLogo: b('logo'),
      showStore: b('store'),
      showName: b('name'),
      showSpec: b('spec'),
      showPrice: b('price'),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is BarcodeLabelDesign &&
      other.style == style &&
      other.widthMm == widthMm &&
      other.heightMm == heightMm &&
      other.showLogo == showLogo &&
      other.showStore == showStore &&
      other.showName == showName &&
      other.showSpec == showSpec &&
      other.showPrice == showPrice;

  @override
  int get hashCode => Object.hash(
    style,
    widthMm,
    heightMm,
    showLogo,
    showStore,
    showName,
    showSpec,
    showPrice,
  );
}

/// تصميم ملصق الباركود في قوالب المحل (`receiptTemplates._barcodeLabel`).
extension BarcodeLabelTemplates on ReceiptTemplates {
  static const _key = '_barcodeLabel';

  BarcodeLabelDesign get barcodeLabelDesign =>
      BarcodeLabelDesign.fromJson(rawMap[_key]);

  Map<String, dynamic> withBarcodeLabelDesign(BarcodeLabelDesign d) => {
    ...rawMap,
    _key: d.toJson(),
  };
}

/// ورق ملصقات الباركود في طابعة هذا الجهاز: المقاس، وكم ملصقاً في الصف.
/// لا يُزامَن: كل جهاز له لفّته. الاتصال والاتجاه والفراغ من
/// [LabelPrinterConnection] المشتركة مع ملصق السيارة.
class BarcodeLabelPaper {
  const BarcodeLabelPaper({
    this.widthMm = 50,
    this.heightMm = 30,
    this.perRow = 1,
    this.columnGapMm = 2,
  });

  final double widthMm;
  final double heightMm;

  /// ملصقات جنباً إلى جنب في صف اللفّة (1–3).
  final int perRow;

  /// الفراغ بين عمودين من الملصقات.
  final double columnGapMm;

  static const minMm = 15.0;
  static const maxMm = 110.0;
  static const maxColumnGapMm = 10.0;

  /// المقاسات الشائعة لملصقات الباركود.
  static const presets = <(double, double)>[
    (50, 30),
    (40, 30),
    (40, 25),
    (38, 25),
    (40, 20),
    (30, 20),
    (58, 40),
    (60, 40),
    (30, 50),
  ];

  bool get isPreset => presets.any((p) => p.$1 == widthMm && p.$2 == heightMm);

  /// عرض الصف كله على اللفّة.
  double get rowWidthMm => widthMm * perRow + columnGapMm * (perRow - 1);

  /// مقاس الصفحة التي تُرسل للطابعة: صف كامل.
  StickerDims get rowDims =>
      StickerDims(rowWidthMm, heightMm, paperWidthMm: rowWidthMm);

  String get label => '${_n(widthMm)} × ${_n(heightMm)} مم';

  static String _n(double v) =>
      v == v.roundToDouble() ? '${v.toInt()}' : v.toStringAsFixed(1);

  BarcodeLabelPaper copyWith({
    double? widthMm,
    double? heightMm,
    int? perRow,
    double? columnGapMm,
  }) => BarcodeLabelPaper.fromJson({
    ...toJson(),
    'w': ?widthMm,
    'h': ?heightMm,
    'row': ?perRow,
    'gap': ?columnGapMm,
  });

  Map<String, dynamic> toJson() => {
    'w': widthMm,
    'h': heightMm,
    'row': perRow,
    'gap': columnGapMm,
  };

  factory BarcodeLabelPaper.fromJson(Object? raw) {
    final m = raw is Map ? raw : const {};
    double d(String k, double def, double lo, double hi) {
      final v = m[k];
      final x = v is num && v.isFinite ? v.toDouble() : def;
      return (x.clamp(lo, hi) * 2).round() / 2;
    }

    final row = m['row'];
    return BarcodeLabelPaper(
      widthMm: d('w', 50, minMm, maxMm),
      heightMm: d('h', 30, minMm, maxMm),
      perRow: row is num ? row.toInt().clamp(1, 3) : 1,
      columnGapMm: d('gap', 2, 0, maxColumnGapMm),
    );
  }

  static const _prefsKey = 'naboo.barcode_label_paper.v1';

  static Future<BarcodeLabelPaper> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      return BarcodeLabelPaper.fromJson(raw == null ? null : jsonDecode(raw));
    } catch (_) {
      return const BarcodeLabelPaper();
    }
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsKey, jsonEncode(toJson()));
  }

  @override
  bool operator ==(Object other) =>
      other is BarcodeLabelPaper &&
      other.widthMm == widthMm &&
      other.heightMm == heightMm &&
      other.perRow == perRow &&
      other.columnGapMm == columnGapMm;

  @override
  int get hashCode => Object.hash(widthMm, heightMm, perRow, columnGapMm);
}

/// الرمز الداخلي للمنتج الذي بلا باركود: EAN-13 يبدأ بـ 2 (نطاق الاستعمال
/// الداخلي): 2 + رقم المحل (4) + رقم المنتج (7) + رقم التحقق.
abstract final class InternalEan13 {
  static String forProduct({required int tenantId, required int productId}) {
    final t = (tenantId % 10000).toString().padLeft(4, '0');
    final p = (productId % 10000000).toString().padLeft(7, '0');
    final body = '2$t$p';
    return '$body${checkDigit(body)}';
  }

  /// الرمز الداخلي من المعرّف العام للمنتج (ثابت على كل الأجهزة، بلا تصادم
  /// أرقام محلية بين جهازين): 2 + 11 رقماً من بصمة المعرّف + رقم التحقق.
  /// [salt] يغيّر الرمز إن صادف رمزاً موجوداً.
  static String forGlobalId(String globalId, {int salt = 0}) {
    var h = 0xcbf29ce484222325;
    for (final b in utf8.encode(salt == 0 ? globalId : '$globalId#$salt')) {
      h ^= b;
      h = (h * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
    }
    final body =
        '2${(h.toUnsigned(63) % 100000000000).toString().padLeft(11, '0')}';
    return '$body${checkDigit(body)}';
  }

  static int checkDigit(String twelve) {
    var sum = 0;
    for (var i = 0; i < 12; i++) {
      final d = twelve.codeUnitAt(i) - 48;
      sum += i.isOdd ? d * 3 : d;
    }
    return (10 - sum % 10) % 10;
  }

  static bool isValid(String s) =>
      RegExp(r'^\d{13}$').hasMatch(s) &&
      checkDigit(s.substring(0, 12)) == s.codeUnitAt(12) - 48;
}

/// قياس الباركود بنقاط الطابعة.
class BarcodeFit {
  const BarcodeFit(this.symbology, this.modules, this.moduleDots);

  final bc.Barcode symbology;

  /// عدد الوحدات (أصغر خط) في الباركود بلا الفراغ الصامت.
  final int modules;

  /// عرض أصغر خط بالنقاط؛ 0 = لا يتسع.
  final int moduleDots;

  static const quietModules = 10;

  bool get fits => moduleDots >= 1;

  /// خط بنقطة واحدة يُقرأ بصعوبة على الطابعات الحرارية.
  bool get weak => moduleDots < 2;

  int get barsDots => modules * moduleDots;
  int get totalDots => (modules + 2 * quietModules) * moduleDots;

  static bc.Barcode symbologyFor(String code) =>
      InternalEan13.isValid(code) ? bc.Barcode.ean13() : bc.Barcode.code128();

  /// أكبر عرض خط (حتى 4 نقاط) يتسع مع الفراغ الصامت في [availDots].
  static BarcodeFit measure(String code, int availDots) {
    final sym = symbologyFor(code);
    final els = sym
        .make(code, width: 10000, height: 1)
        .whereType<bc.BarcodeBar>();
    var minW = double.infinity;
    for (final e in els) {
      if (e.width > 0.0001) minW = math.min(minW, e.width);
    }
    final modules = minW.isFinite ? (10000 / minW).round() : 0;
    if (modules == 0) return BarcodeFit(sym, 0, 0);
    final dots = (availDots / (modules + 2 * quietModules)).floor().clamp(0, 4);
    return BarcodeFit(sym, modules, dots);
  }
}

abstract final class BarcodeLabelRenderer {
  /// عزل العبارات اللاتينية في السطر العربي (للاختبار).
  static String isolateLatin(String t) => _Painter.isolateLatin(t);

  /// يرسم ملصقاً واحداً. [scale] نقاط الصورة لكل نقطة طابعة (1 للطباعة).
  static Future<RenderedReceipt> render(
    BarcodeLabelData data,
    BarcodeLabelDesign design, {
    double scale = 1,
  }) async {
    final logo = design.showLogo ? await _decode(data.logoBytes) : null;
    try {
      return await _Painter(data, design, scale, logo).paint();
    } finally {
      logo?.dispose();
    }
  }

  static Future<ui.Image?> _decode(Uint8List? b) async {
    if (b == null || b.isEmpty) return null;
    try {
      final codec = await ui.instantiateImageCodec(b, targetHeight: 160);
      return (await codec.getNextFrame()).image;
    } catch (_) {
      return null;
    }
  }
}

class _Painter {
  _Painter(this.data, this.d, this.s, this.logo)
    : w = d.dims.widthDots * s,
      h = d.dims.heightDots * s,
      mm = StickerSize.dotsPerMm * s;

  final BarcodeLabelData data;
  final BarcodeLabelDesign d;
  final double s;
  final ui.Image? logo;
  final double w;
  final double h;
  final double mm;
  ui.Rect? logoRect;

  double get wMm => d.widthMm;
  double get hMm => d.heightMm;
  bool get tall => hMm > wMm * 1.15;
  bool get small => hMm < 27 || wMm < 36;

  /// حجم الخط الأساسي (مم): يكبر مع الملصق ويصغر في الصغير.
  double get k =>
      (tall ? wMm / 30 : math.min(wMm / 50, hMm / 30)).clamp(0.72, 1.7);

  double get pad => (small ? 1.2 : 1.8) * mm;

  String get store => d.showStore ? data.storeName.trim() : '';
  String get name => d.showName ? data.name.trim() : '';
  String get spec {
    final sp = data.spec.trim();
    if (!d.showSpec || sp.isEmpty) return '';
    // اللزوجة مكتوبة في الاسم أصلاً («موبيل – 20W50»): لا تتكرر بسطر.
    String flat(String v) =>
        v.toLowerCase().replaceAll(RegExp(r'[\s\-–—_/]'), '');
    final first = sp.split('·').first;
    if (d.showName && flat(data.name).contains(flat(first))) {
      final rest = sp.split('·').skip(1).map((e) => e.trim()).join(' · ');
      return rest;
    }
    return sp;
  }

  String get price => d.showPrice ? data.priceText : '';
  String get code => data.barcode.trim();

  ui.Paragraph para(
    String text, {
    required double size,
    required double width,
    ui.Color color = _black,
    String family = _sans,
    bool bold = false,
    TextAlign align = TextAlign.right,
    TextDirection dir = TextDirection.rtl,
    int maxLines = 1,
  }) {
    final b =
        ui.ParagraphBuilder(
            ui.ParagraphStyle(
              textDirection: dir,
              textAlign: align,
              maxLines: maxLines,
              ellipsis: '…',
              fontFamily: family,
              fontSize: size,
              height: 1.1,
            ),
          )
          ..pushStyle(
            ui.TextStyle(
              color: color,
              fontFamily: family,
              fontFamilyFallback: const ['Cairo', 'Tajawal', 'Rubik'],
              fontSize: size,
              fontWeight: bold ? ui.FontWeight.w700 : ui.FontWeight.w400,
            ),
          )
          ..addText(dir == TextDirection.rtl ? isolateLatin(text) : text);
    return b.build()
      ..layout(ui.ParagraphConstraints(width: math.max(1, width)));
  }

  /// يعزل كل عبارة لاتينية (مثل 5W-30 أو «MOBILX – 20W50») حتى لا يقلب
  /// اتجاه السطر العربي ترتيبها. الكلمات اللاتينية المتتالية بينها مسافة أو
  /// شَرطة تبقى عبارة واحدة، وإلا انقلب ترتيبها حول الشَرطة.
  static String isolateLatin(String t) => t.replaceAllMapped(
    RegExp(
      r'(?:[A-Za-z][A-Za-z0-9\-./+]*|[0-9]+[A-Za-z][A-Za-z0-9\-./+]*)'
      r'(?:[ \-–—/&+]+[A-Za-z0-9][A-Za-z0-9\-./+]*)*',
    ),
    (m) => '\u2066${m[0]}\u2069',
  );

  /// أكبر خط حتى [size] يتسع في [width] بلا قطع (سطر واحد).
  ui.Paragraph fit(
    String text, {
    required double size,
    required double width,
    ui.Color color = _black,
    String family = _sans,
    bool bold = false,
    TextAlign align = TextAlign.right,
    TextDirection dir = TextDirection.rtl,
  }) {
    var sz = size;
    while (true) {
      final p = para(
        text,
        size: sz,
        width: width,
        color: color,
        family: family,
        bold: bold,
        align: align,
        dir: dir,
      );
      if (!p.didExceedMaxLines || sz <= 1.4 * mm) return p;
      sz *= 0.92;
    }
  }

  void drawLogo(ui.Canvas c, ui.Rect r) {
    final img = logo;
    if (img == null) return;
    final ar = img.width / img.height;
    var dw = r.width;
    var dh = dw / ar;
    if (dh > r.height) {
      dh = r.height;
      dw = dh * ar;
    }
    final dst = ui.Rect.fromCenter(center: r.center, width: dw, height: dh);
    c.drawImageRect(
      img,
      ui.Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
      dst,
      ui.Paint()..filterQuality = ui.FilterQuality.medium,
    );
    logoRect = dst;
  }

  /// الباركود والرقم تحته داخل [r]. يرجع false إن لم يتسع.
  bool drawBarcode(ui.Canvas c, ui.Rect r, {bool digits = true}) {
    if (code.isEmpty) return false;
    final avail = (r.width / s).floor();
    final f = BarcodeFit.measure(code, avail);
    if (!f.fits) {
      final p = para(
        'الباركود لا يتسع في هذا المقاس',
        size: 2.2 * mm,
        width: r.width,
        align: TextAlign.center,
        maxLines: 2,
      );
      c.drawParagraph(p, ui.Offset(r.left, r.center.dy - p.height / 2));
      return false;
    }
    final txtH = digits ? 2.9 * k * mm : 0.0;
    // باركود أطول من 15 مم لا يفيد الماسح؛ الزائد يوزَّع فوقه وتحته.
    final barMax = 15 * math.max(k, 1) * mm;
    final barH = math.min(math.max(r.height - txtH, 3 * mm), barMax);
    final spare = math.max(0.0, r.height - txtH - barH);
    r = ui.Rect.fromLTWH(r.left, r.top + spare / 2, r.width, barH + txtH);
    final bw = f.barsDots * s;
    // يبدأ على حد نقطة كاملة حتى تبقى الخطوط حادة.
    final left = ((r.left + (r.width - bw) / 2) / s).floorToDouble() * s;
    final paint = ui.Paint()..color = _black;
    for (final e
        in f.symbology
            .make(code, width: bw, height: barH)
            .whereType<bc.BarcodeBar>()) {
      if (!e.black) continue;
      c.drawRect(ui.Rect.fromLTWH(left + e.left, r.top, e.width, barH), paint);
    }
    if (digits) {
      final shown = InternalEan13.isValid(code)
          ? '${code[0]} ${code.substring(1, 7)} ${code.substring(7)}'
          : code;
      final p = fit(
        shown,
        size: 2.4 * k * mm,
        width: r.width,
        family: _num,
        align: TextAlign.center,
        dir: TextDirection.ltr,
      );
      c.drawParagraph(p, ui.Offset(r.left, r.top + barH + 0.4 * mm));
    }
    return true;
  }

  Future<RenderedReceipt> paint() async {
    final rec = ui.PictureRecorder();
    final c = ui.Canvas(rec);
    c.drawRect(ui.Rect.fromLTWH(0, 0, w, h), ui.Paint()..color = _white);
    final area = ui.Rect.fromLTWH(pad, pad, w - 2 * pad, h - 2 * pad);
    switch (d.style) {
      case BarcodeLabelStyle.classic:
        _classic(c, area);
      case BarcodeLabelStyle.priceTag:
        _priceTag(c, area);
      case BarcodeLabelStyle.band:
        _band(c, area);
      case BarcodeLabelStyle.minimal:
        _minimal(c, area);
    }
    final img = await rec.endRecording().toImage(w.ceil(), h.ceil());
    return RenderedReceipt(img, logoRect);
  }

  /// أصغر ارتفاع للباركود قبل أن نحذف عناصر أخرى.
  double get minBar => (small ? 6.5 : 8.5) * mm;

  /// سطر: الشعار يساراً واسم المحل يميناً. يرجع ارتفاعه.
  double _storeRow(
    ui.Canvas c,
    ui.Rect a, {
    ui.Color color = _black,
    double scale = 1,
  }) {
    final hasLogo = logo != null && d.showLogo;
    if (store.isEmpty && !hasLogo) return 0;
    final rowH = 3.6 * k * scale * mm;
    var textW = a.width;
    if (hasLogo) {
      drawLogo(c, ui.Rect.fromLTWH(a.left, a.top, rowH * 1.4, rowH));
      textW -= rowH * 1.4 + 0.8 * mm;
    }
    if (store.isNotEmpty) {
      final p = fit(
        store,
        size: 2.5 * k * scale * mm,
        width: textW,
        bold: true,
        color: color,
      );
      c.drawParagraph(
        p,
        ui.Offset(a.right - textW, a.top + (rowH - p.height) / 2),
      );
    }
    return rowH;
  }

  ui.Paragraph _name(double width, {double size = 3.0, int lines = 2}) => para(
    name,
    size: size * k * mm,
    width: width,
    bold: true,
    maxLines: lines,
  );

  void _classic(ui.Canvas c, ui.Rect a) {
    var y = a.top;
    final room = a.height;
    // الصغير: بلا سطر المحل إن كان سيضغط الباركود.
    final wantStore = !small || room > 22 * mm;
    if (wantStore) {
      final rh = _storeRow(c, a);
      if (rh > 0) {
        y += rh + 0.5 * mm;
        c.drawLine(
          ui.Offset(a.left, y),
          ui.Offset(a.right, y),
          ui.Paint()
            ..color = _black
            ..strokeWidth = math.max(1, 0.25 * mm),
        );
        y += 0.7 * mm;
      }
    }
    final infoBottom = a.bottom - minBar;
    if (name.isNotEmpty) {
      final lines = tall
          ? 3
          : (infoBottom - y) > 8 * k * mm
          ? 2
          : 1;
      final p = _name(a.width, lines: lines);
      c.drawParagraph(p, ui.Offset(a.left, y));
      y += p.height + 0.3 * mm;
    }
    final row = [spec, price].where((e) => e.isNotEmpty).toList();
    if (tall) {
      // الطولي: الوصف سطر، والسعر كبير بخط عريض تحته.
      if (spec.isNotEmpty) {
        final sp = fit(spec, size: 2.6 * k * mm, width: a.width);
        c.drawParagraph(sp, ui.Offset(a.left, y));
        y += sp.height + 0.6 * mm;
      }
      if (price.isNotEmpty) {
        final pp = fit(price, size: 4.6 * k * mm, width: a.width, bold: true);
        c.drawParagraph(pp, ui.Offset(a.left, y));
        y += pp.height + 0.6 * mm;
      }
    } else if (row.isNotEmpty && y + 3 * k * mm < infoBottom + 2 * mm) {
      final rowH = 3.2 * k * mm;
      if (price.isNotEmpty) {
        final pp = fit(
          price,
          size: 3.0 * k * mm,
          width: a.width * 0.55,
          bold: true,
          align: TextAlign.left,
        );
        c.drawParagraph(pp, ui.Offset(a.left, y + (rowH - pp.height) / 2));
      }
      if (spec.isNotEmpty) {
        final sp = fit(
          spec,
          size: 2.5 * k * mm,
          width: a.width * (price.isEmpty ? 1 : 0.45),
        );
        c.drawParagraph(
          sp,
          ui.Offset(
            a.right - a.width * (price.isEmpty ? 1 : 0.45),
            y + (rowH - sp.height) / 2,
          ),
        );
      }
      y += rowH + 0.5 * mm;
    }
    drawBarcode(c, ui.Rect.fromLTRB(a.left, y, a.right, a.bottom));
  }

  void _priceTag(ui.Canvas c, ui.Rect a) {
    // السعر في مربع أسود: يمين الملصق العريض، أو شريط تحت الاسم في الطولي.
    var y = a.top;
    final showBox = price.isNotEmpty;
    final topH = math.min(a.height - minBar, (tall ? 15 : 10.5) * k * mm);
    if (tall) {
      final rh = _storeRow(c, a, scale: 0.85);
      if (rh > 0) y += rh + 0.5 * mm;
      if (name.isNotEmpty) {
        final p = _name(a.width, lines: 2);
        c.drawParagraph(p, ui.Offset(a.left, y));
        y += p.height + 0.3 * mm;
      }
      if (spec.isNotEmpty) {
        final sp = fit(spec, size: 2.5 * k * mm, width: a.width);
        c.drawParagraph(sp, ui.Offset(a.left, y));
        y += sp.height + 0.6 * mm;
      }
      if (showBox) {
        final bh = 6 * k * mm;
        final box = ui.Rect.fromLTWH(a.left, y, a.width, bh);
        c.drawRRect(
          ui.RRect.fromRectAndRadius(box, ui.Radius.circular(1.2 * mm)),
          ui.Paint()..color = _black,
        );
        final pp = fit(
          price,
          size: 4 * k * mm,
          width: box.width - 2 * mm,
          bold: true,
          color: _white,
          align: TextAlign.center,
        );
        c.drawParagraph(
          pp,
          ui.Offset(box.left + mm, box.center.dy - pp.height / 2),
        );
        y += bh + 0.8 * mm;
      }
      drawBarcode(c, ui.Rect.fromLTRB(a.left, y, a.right, a.bottom));
      return;
    }
    final boxW = showBox ? a.width * 0.42 : 0.0;
    if (showBox) {
      final box = ui.Rect.fromLTWH(a.left, y, boxW, topH);
      c.drawRRect(
        ui.RRect.fromRectAndRadius(box, ui.Radius.circular(1.2 * mm)),
        ui.Paint()..color = _black,
      );
      final parts = price.split(' ');
      final num = parts.first;
      final unit = parts.skip(1).join(' ');
      final np = fit(
        num,
        size: 4.6 * k * mm,
        width: boxW - 1.6 * mm,
        bold: true,
        color: _white,
        family: _num,
        align: TextAlign.center,
        dir: TextDirection.ltr,
      );
      final up = fit(
        unit,
        size: 2.2 * k * mm,
        width: boxW - 1.6 * mm,
        color: _white,
        align: TextAlign.center,
      );
      final th = np.height + up.height;
      c.drawParagraph(
        np,
        ui.Offset(box.left + 0.8 * mm, box.center.dy - th / 2),
      );
      c.drawParagraph(
        up,
        ui.Offset(box.left + 0.8 * mm, box.center.dy - th / 2 + np.height),
      );
    }
    final tw = a.width - boxW - (showBox ? 1.2 * mm : 0);
    var ty = y;
    if (!small) {
      // سطر المحل: الشعار الصغير واسم المحل فوق اسم المنتج.
      final rh = _storeRow(
        c,
        ui.Rect.fromLTWH(a.right - tw, ty, tw, topH),
        scale: 0.8,
      );
      if (rh > 0) ty += rh + 0.3 * mm;
    }
    if (name.isNotEmpty) {
      // اترك للزوجة سطراً إن وُجدت: اسم بسطر واحد أفضل من لزوجة مخفية.
      final room = topH - (ty - y);
      final two = spec.isEmpty ? room > 7 * k * mm : room > 9.8 * k * mm;
      final p = _name(tw, size: 2.8, lines: two ? 2 : 1);
      c.drawParagraph(p, ui.Offset(a.right - tw, ty));
      ty += p.height;
    }
    if (spec.isNotEmpty && ty + 2.6 * k * mm <= y + topH + 0.5 * mm) {
      final sp = fit(spec, size: 2.4 * k * mm, width: tw);
      c.drawParagraph(sp, ui.Offset(a.right - tw, ty));
    }
    y += topH + 0.8 * mm;
    drawBarcode(c, ui.Rect.fromLTRB(a.left, y, a.right, a.bottom));
  }

  void _band(ui.Canvas c, ui.Rect a) {
    // شريط أسود على عرض الملصق كله في الأعلى.
    final bandH = (store.isEmpty && logo == null) ? 0.0 : 4.4 * k * mm;
    var y = a.top;
    if (bandH > 0) {
      final band = ui.Rect.fromLTWH(0, 0, w, pad + bandH);
      c.drawRect(band, ui.Paint()..color = _black);
      final hasLogo = logo != null && d.showLogo;
      var textW = a.width;
      if (hasLogo) {
        // لوح أبيض صغير للشعار حتى يبقى ظاهراً فوق الأسود.
        final plate = ui.Rect.fromLTWH(a.left, pad * 0.5, bandH * 1.2, bandH);
        c.drawRRect(
          ui.RRect.fromRectAndRadius(plate, ui.Radius.circular(0.8 * mm)),
          ui.Paint()..color = _white,
        );
        drawLogo(c, plate.deflate(0.4 * mm));
        textW -= plate.width + mm;
      }
      if (store.isNotEmpty) {
        final p = fit(
          store,
          size: 2.8 * k * mm,
          width: textW,
          bold: true,
          color: _white,
        );
        c.drawParagraph(
          p,
          ui.Offset(a.right - textW, pad * 0.5 + (bandH - p.height) / 2),
        );
      }
      y = pad + bandH + 0.8 * mm;
    }
    final bottomRowH = price.isNotEmpty ? 3.6 * k * mm : 0.0;
    final infoBottom = a.bottom - minBar - bottomRowH;
    if (name.isNotEmpty) {
      final lines = (infoBottom - y) > 7 * k * mm ? 2 : 1;
      final p = _name(a.width, size: 2.8, lines: lines);
      c.drawParagraph(p, ui.Offset(a.left, y));
      y += p.height;
    }
    if (spec.isNotEmpty && y + 2.6 * k * mm <= infoBottom + 1.5 * mm) {
      final sp = fit(spec, size: 2.4 * k * mm, width: a.width);
      c.drawParagraph(sp, ui.Offset(a.left, y));
      y += sp.height;
    }
    y += 0.5 * mm;
    final codeBottom = a.bottom - bottomRowH;
    drawBarcode(
      c,
      ui.Rect.fromLTRB(a.left, y, a.right, codeBottom),
      digits: false,
    );
    if (price.isNotEmpty) {
      final pp = fit(
        price,
        size: 3.2 * k * mm,
        width: a.width * 0.6,
        bold: true,
        align: TextAlign.right,
      );
      c.drawParagraph(
        pp,
        ui.Offset(
          a.right - a.width * 0.6,
          codeBottom + (bottomRowH - pp.height) / 2,
        ),
      );
      final dp = fit(
        code,
        size: 2.2 * k * mm,
        width: a.width * 0.4,
        family: _num,
        align: TextAlign.left,
        dir: TextDirection.ltr,
      );
      c.drawParagraph(
        dp,
        ui.Offset(a.left, codeBottom + (bottomRowH - dp.height) / 2),
      );
    }
  }

  void _minimal(ui.Canvas c, ui.Rect a) {
    var y = a.top;
    if (name.isNotEmpty) {
      final p = fit(
        name,
        size: 2.8 * k * mm,
        width: a.width,
        bold: true,
        align: TextAlign.center,
      );
      c.drawParagraph(p, ui.Offset(a.left, y));
      y += p.height + 0.3 * mm;
    }
    final rowH = price.isNotEmpty ? 3.6 * k * mm : 0.0;
    drawBarcode(c, ui.Rect.fromLTRB(a.left, y, a.right, a.bottom - rowH));
    if (price.isNotEmpty) {
      final pp = fit(
        price,
        size: 3.2 * k * mm,
        width: a.width,
        bold: true,
        align: TextAlign.center,
      );
      c.drawParagraph(
        pp,
        ui.Offset(a.left, a.bottom - rowH + (rowH - pp.height) / 2),
      );
    }
  }
}
