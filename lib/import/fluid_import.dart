// استيراد الزيوت لمحل تبديل الزيت (تقرير المربع 2026-12-02، القسم 5-ب).
//
// في المربع وفي ملفات المحلات يُكتب الزيت قطعاً: «زيت كاسترول 5W-30 4 لتر»
// × 10. في نابو الزيت باللتر، وكل زيت عائلة (منتج أب) ولزوجات تحتها، وكل
// عبوة (جالون، علبة، كارتون) وحدة بيع بسعرها وباركودها.
//
// هنا القراءة والتحويل فقط، في المعاينة: النوع واللزوجة واللترات من الاسم.
// ما لم يُفهم يبقى مادة عادية بتنبيه «راجعه». لا يُكتب شيء هنا.

import 'normalizers/packs.dart';

enum FluidKind { engineOil, hydraulic, coolant, filter, none }

extension FluidKindAr on FluidKind {
  String get labelAr => switch (this) {
    FluidKind.engineOil => 'زيت محرك',
    FluidKind.hydraulic => 'هيدروليك',
    FluidKind.coolant => 'ماء راديتر',
    FluidKind.filter => 'فلتر',
    FluidKind.none => 'مادة عادية',
  };

  /// عائلة بلزوجات/درجات (product_oil_grades).
  bool get isFamily =>
      this == FluidKind.engineOil || this == FluidKind.hydraulic;
}

/// ما فُهم من اسم المادة.
class FluidRead {
  const FluidRead(this.kind, {this.viscosity, this.liters, this.family = ''});

  final FluidKind kind;

  /// بشكل شاشة «إضافة منتج»: «5W30» للمحرك، «ISO VG 68» للهيدروليك.
  final String? viscosity;

  /// لترات القطعة الواحدة (الجالون 4، البرميل 208).
  final double? liters;

  /// اسم العائلة بلا اللزوجة والحجم: «زيت كاسترول».
  final String family;
}

/// وحدة بيع للزيت باللتر.
class FluidUnit {
  const FluidUnit(this.name, this.factor, {this.price, this.barcode});

  final String name;

  /// كم لتراً فيها.
  final double factor;
  final double? price;
  final String? barcode;
}

/// خطة المادة بعد التحويل إلى اللتر.
class FluidPlan {
  FluidPlan({
    required this.kind,
    required this.family,
    required this.viscosity,
    required this.liters,
    required this.sellPerLiter,
    required this.buyPerLiter,
    required this.units,
    required this.sourceRows,
    required this.pieceLiters,
    this.baseBarcode,
    this.assumedLiter = false,
  });

  final FluidKind kind;

  /// تُعدَّل من بطاقة المعاينة قبل الحفظ.
  String family;
  String? viscosity;

  /// المخزون باللتر.
  double liters;
  double sellPerLiter;
  double? buyPerLiter;
  List<FluidUnit> units;

  /// أسطر الملف التي دُمجت هنا (عبوات أخرى للزيت نفسه).
  final List<int> sourceRows;

  /// لترات أصغر قطعة (منها سعر اللتر).
  double pieceLiters;

  /// باركود اللتر نفسه (علبة لتر واحد، أو مادة باللتر أصلاً).
  String? baseBarcode;

  /// الاسم بلا حجم: عُدّ السعر سعر لتر والكمية لترات (قرار المالك
  /// 2026-12-02)، مع تنبيه «تأكد».
  final bool assumedLiter;

  /// اسم صنف المخزون في نابو: «زيت كاسترول — 5W30».
  String get productName => viscosity == null ? family : '$family — $viscosity';

  String get summaryAr {
    final u = units.map((x) => '${x.name}=${_n(x.factor)} لتر').join('، ');
    return '${kind.labelAr}${viscosity == null ? '' : ' $viscosity'}: '
        '${_n(liters)} لتر، سعر اللتر ${_n(sellPerLiter)}'
        '${u.isEmpty ? '' : ' — $u'}';
  }
}

String _n(double v) {
  if (v == v.truncateToDouble()) return v.toInt().toString();
  return v.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');
}

String _digits(String s) {
  final b = StringBuffer();
  for (final c in s.runes) {
    if (c >= 0x660 && c <= 0x669) {
      b.writeCharCode(c - 0x660 + 0x30);
    } else if (c >= 0x6F0 && c <= 0x6F9) {
      b.writeCharCode(c - 0x6F0 + 0x30);
    } else {
      b.writeCharCode(c);
    }
  }
  return b.toString();
}

final _filter = RegExp(r'فلتر|فلاتر|filter|سفايه|سفاية');
final _hydraulic = RegExp(r'هيدروليك|هيدرولك|hydraulic');
final _coolant = RegExp(
  r'راديتر|رديتر|راديتير|مبرد|كولانت|coolant|antifreeze|انتي ?فريز',
);
final _oil = RegExp(r'زيت|زيوت|دهن|\boil\b|motor oil|engine oil');

final _visc = RegExp(
  r'(\d{1,2})\s*w\s*[-_/ ]?\s*(\d{2})',
  caseSensitive: false,
);
final _iso = RegExp(r'(?:iso\s*)?vg\s*(\d{2,3})', caseSensitive: false);
final _hydGrade = RegExp(
  r'(?<![\d.])(10|22|32|46|68|100|150)(?![\d.]|\s*(?:لتر|l\b))',
);
final _litersRx = RegExp(
  r'(\d+(?:\.\d+)?)\s*(?:لتر|ليتر|لتير|ltr|lt|liter|litre|l)(?![a-z])',
  caseSensitive: false,
);
final _barrelRx = RegExp(r'برميل\D{0,8}(\d{2,3})');
final _gallon = RegExp(r'جالون|جالن|جلن|gallon|gal\b', caseSensitive: false);

/// النوع واللزوجة واللترات من الاسم والتصنيف. الفلتر يُفحص أولاً حتى لا
/// يُحسب «فلتر زيت» زيتاً.
FluidRead readFluid(String name, {String category = ''}) {
  final s = _digits(name).toLowerCase();
  final all = '$s ${_digits(category).toLowerCase()}';
  final FluidKind kind;
  if (_filter.hasMatch(all)) {
    kind = FluidKind.filter;
  } else if (_hydraulic.hasMatch(all)) {
    kind = FluidKind.hydraulic;
  } else if (_coolant.hasMatch(all)) {
    kind = FluidKind.coolant;
  } else if (_oil.hasMatch(all) || _visc.hasMatch(s)) {
    // «كستول 20w30» بلا كلمة «زيت»: اللزوجة وحدها تكفي.
    kind = FluidKind.engineOil;
  } else {
    return const FluidRead(FluidKind.none);
  }
  if (kind == FluidKind.filter) return const FluidRead(FluidKind.filter);

  var rest = s;
  String? visc;
  final v = _visc.firstMatch(s);
  if (v != null) {
    // كما في قوالب «إضافة منتج» (kCommonOilViscosities): 5W30 بلا شرطة.
    visc = '${int.parse(v.group(1)!)}W${v.group(2)}';
    rest = rest.replaceFirst(v.group(0)!, ' ');
  } else if (kind == FluidKind.hydraulic) {
    final iso = _iso.firstMatch(s);
    if (iso != null) {
      visc = 'ISO VG ${iso.group(1)}';
      rest = rest.replaceFirst(iso.group(0)!, ' ');
    } else {
      final g = _hydGrade.firstMatch(s);
      if (g != null) {
        visc = 'ISO VG ${g.group(1)}';
        rest = rest.replaceFirst(g.group(0)!, ' ');
      }
    }
  }

  double? liters;
  final b = _barrelRx.firstMatch(s);
  final l = _litersRx.firstMatch(s);
  if (b != null) {
    liters = double.parse(b.group(1)!);
  } else if (l != null) {
    liters = double.parse(l.group(1)!);
  } else if (_gallon.hasMatch(s)) {
    liters = 4;
  }
  if (liters != null && liters <= 0) liters = null;

  // اسم العائلة: بلا اللزوجة والحجم وكلمات العبوة والأقواس.
  rest = rest
      .replaceAll(_barrelRx, ' ')
      .replaceAll(_litersRx, ' ')
      .replaceAll(_gallon, ' ')
      .replaceAll(
        RegExp(r'برميل|فرط|لتر|ليتر|عبوه|عبوة|علبه|علبة|دبه|دبة|كارتون|كرتون'),
        ' ',
      )
      .replaceAll(RegExp(r'[()\[\]\-–—_/×x*]+'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
  final family = rest.isEmpty ? name.trim() : _restoreCase(name, rest);
  return FluidRead(kind, viscosity: visc, liters: liters, family: family);
}

/// الاسم صُغّر للبحث؛ نعيد الأحرف اللاتينية كما كُتبت في الأصل إن وُجدت.
String _restoreCase(String original, String lowered) {
  final words = lowered.split(' ');
  final orig = _digits(original).split(RegExp(r'\s+'));
  return [
    for (final w in words)
      orig.firstWhere((o) => o.toLowerCase() == w, orElse: () => w),
  ].join(' ');
}

/// اسم العبوة باللترات كما في قوالب «إضافة منتج» (kOilPackPresets):
/// «لتر»، «لتران»، «4 لترات»، «20 لتر».
String litersLabel(double liters) {
  if (liters == 1) return 'لتر';
  if (liters == 2) return 'لتران';
  if (liters == liters.truncateToDouble() && liters >= 3 && liters <= 10) {
    return '${liters.toInt()} لترات';
  }
  return '${_n(liters)} لتر';
}

/// اسم عبوة القطعة كما في «إضافة منتج»: «4 لترات»، والبرميل «برميل 208 لتر».
String pieceUnitName(String? unit, double liters) {
  if (liters >= 150) return 'برميل ${_n(liters)} لتر';
  return litersLabel(liters);
}

/// نوع الفلتر في بطاقة تبديل الزيت (رموز OilChangeFilterKind): «engine»
/// و«air» و«gear»، أو null لفلتر آخر (مكيف، بنزين، ديزل…).
String? filterKindCode(String name) {
  final s = _digits(name).toLowerCase();
  if (RegExp(
    r'مكيف|كابين|cabin|بنزين|ديزل|سولار|وقود|fuel|ماء|مياه',
  ).hasMatch(s)) {
    return null;
  }
  if (RegExp(r'كير|جير|قير|gear|ناقل|اوتوماتيك|أوتوماتيك|atf').hasMatch(s)) {
    return 'gear';
  }
  if (RegExp(r'هواء|هوا(?=\s|$)|air').hasMatch(s)) return 'air';
  if (RegExp(r'زيت|محرك|مكينه|مكينة|oil|engine').hasMatch(s)) return 'engine';
  return null;
}

/// اسم تصنيف الفلتر كما تعرفه بطاقة تبديل الزيت حين تأخذ من المخزون.
String filterCategoryFor(String? kindCode) => switch (kindCode) {
  'engine' => 'فلتر المحرك',
  'air' => 'فلتر الهواء',
  'gear' => 'فلتر الكير',
  _ => 'فلتر',
};

/// يحوّل سطراً إلى خطة لتر، أو null مع السبب إن لم يكتمل الفهم.
///
/// [unit] وحدة المادة في الملف («لتر» = هي أصلاً باللتر). [pack] و[pack2]
/// عبوتا الملف بعدد القطع.
({FluidPlan? plan, FluidRead read, String? needsReviewAr}) planFluid({
  required String name,
  required String category,
  required String? unit,
  required double sellPrice,
  required double? buyPrice,
  required double? qty,
  required String barcode,
  ParsedPack? pack,
  double? packPrice,
  String? packBarcode,
  ParsedPack? pack2,
  double? pack2Price,
  String? pack2Barcode,
  required int sourceRow,
}) {
  final read = readFluid(name, category: category);
  if (read.kind == FluidKind.none || read.kind == FluidKind.filter) {
    return (plan: null, read: read, needsReviewAr: null);
  }
  final u = (unit ?? '').trim().toLowerCase();
  final alreadyLiters = RegExp(r'^(لتر|ليتر|l|ltr|liter|litre)$').hasMatch(u);
  // بلا حجم في الاسم: السعر سعر لتر والكمية لترات («توتال أزولا ISO VG 22»
  // بسعر 2,500)، مع تنبيه.
  final assumed = !alreadyLiters && read.liters == null;
  final perPiece = alreadyLiters || assumed ? 1.0 : read.liters!;
  if (read.kind.isFamily && read.viscosity == null) {
    return (
      plan: null,
      read: read,
      needsReviewAr:
          'لم نجد اللزوجة في الاسم — تدخل مادة عادية بالقطعة، راجعها',
    );
  }
  final units = <FluidUnit>[];
  if (!alreadyLiters && perPiece != 1) {
    units.add(
      FluidUnit(
        pieceUnitName(unit, perPiece),
        perPiece,
        price: sellPrice,
        barcode: barcode.isEmpty ? null : barcode,
      ),
    );
  }
  if (pack != null) {
    units.add(
      FluidUnit(
        '${pack.unitName} ${litersLabel(pack.factor * perPiece)}',
        pack.factor * perPiece,
        price: packPrice,
        barcode: packBarcode,
      ),
    );
  }
  if (pack2 != null) {
    units.add(
      FluidUnit(
        pack2.unitName.contains(RegExp(r'\d'))
            ? pack2.unitName
            : '${pack2.unitName} ${litersLabel(pack2.factor * perPiece)}',
        pack2.factor * perPiece,
        price: pack2Price,
        barcode: pack2Barcode,
      ),
    );
  }
  return (
    plan: FluidPlan(
      kind: read.kind,
      family: read.family,
      viscosity: read.kind.isFamily ? read.viscosity : null,
      liters: (qty ?? 0) * perPiece,
      sellPerLiter: sellPrice / perPiece,
      buyPerLiter: buyPrice == null ? null : buyPrice / perPiece,
      units: units,
      sourceRows: [sourceRow],
      pieceLiters: perPiece,
      baseBarcode: (alreadyLiters || perPiece == 1) && barcode.isNotEmpty
          ? barcode
          : null,
      assumedLiter: assumed,
    ),
    read: read,
    needsReviewAr: null,
  );
}

/// يدمج خطة [other] (عبوة أخرى للزيت نفسه) في [into]: اللترات تُجمع، وسعر
/// اللتر من العبوة الأصغر، والشراء متوسط موزون، والعبوات بلا تكرار.
void mergeFluid(FluidPlan into, FluidPlan other) {
  final total = into.liters + other.liters;
  if (into.buyPerLiter != null && other.buyPerLiter != null && total > 0) {
    into.buyPerLiter =
        (into.buyPerLiter! * into.liters + other.buyPerLiter! * other.liters) /
        total;
  } else {
    into.buyPerLiter ??= other.buyPerLiter;
  }
  if (other.pieceLiters < into.pieceLiters) {
    into.sellPerLiter = other.sellPerLiter;
    into.pieceLiters = other.pieceLiters;
  }
  into.liters = total;
  into.baseBarcode ??= other.baseBarcode;
  for (final u in other.units) {
    final same = into.units.indexWhere(
      (x) => (x.factor - u.factor).abs() < 1e-9,
    );
    if (same < 0) {
      into.units.add(u);
    } else if (into.units[same].barcode == null && u.barcode != null) {
      final x = into.units[same];
      into.units[same] = FluidUnit(
        x.name,
        x.factor,
        price: x.price ?? u.price,
        barcode: u.barcode,
      );
    }
  }
  into.units.sort((a, b) => a.factor.compareTo(b.factor));
  into.sourceRows.addAll(other.sourceRows);
}
