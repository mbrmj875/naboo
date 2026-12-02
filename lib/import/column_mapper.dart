import '../utils/arabic_search_match.dart';
import 'entity_schema.dart';
import 'normalizers/numbers.dart';
import 'raw_table.dart';

/// ربط عمود واحد بحقل، مع مدى الثقة وسببه.
class ColumnMatch {
  const ColumnMatch(this.column, this.confidence, this.reasonAr);

  final int column;

  /// 0..1: 1 = عنوان مطابق تماماً، أقل من 0.7 = يحتاج نظرة.
  final double confidence;
  final String reasonAr;

  bool get needsReview => confidence < 0.7;
}

/// الحقل ← العمود. عمود لا يظهر هنا يُتجاهل.
class ColumnMapping {
  ColumnMapping(Map<ProductField, ColumnMatch> fields)
    : fields = Map.unmodifiable(fields);

  final Map<ProductField, ColumnMatch> fields;

  int? columnOf(ProductField f) => fields[f]?.column;

  List<ProductField> get missingRequired => [
    for (final f in ProductField.values)
      if (f.required && !fields.containsKey(f)) f,
  ];

  ColumnMapping withField(ProductField f, int? column) {
    final next = Map<ProductField, ColumnMatch>.from(fields);
    next.remove(f);
    if (column != null) {
      // عمود واحد لحقل واحد.
      next.removeWhere((_, m) => m.column == column);
      next[f] = ColumnMatch(column, 1, 'اختيارك');
    }
    return ColumnMapping(next);
  }

  /// يضع اقتراحاً (من المساعد) لحقل، فيُزال من أي حقل آخر كان على العمود.
  ColumnMapping withMatch(ProductField f, ColumnMatch m) {
    final next = Map<ProductField, ColumnMatch>.from(fields)..remove(f);
    next.removeWhere((_, x) => x.column == m.column);
    next[f] = m;
    return ColumnMapping(next);
  }

  Map<String, int> toJson() => {
    for (final e in fields.entries) e.key.name: e.value.column,
  };

  static ColumnMapping fromJson(Map<String, Object?> j, int columnCount) {
    final out = <ProductField, ColumnMatch>{};
    for (final f in ProductField.values) {
      final c = j[f.name];
      if (c is int && c >= 0 && c < columnCount) {
        out[f] = ColumnMatch(c, 1, 'قالب محفوظ');
      }
    }
    return ColumnMapping(out);
  }
}

/// يقترح ربط الأعمدة من عناوينها (عربي وإنكليزي ولهجة)، ثم من شكل القيم
/// للحقلين الأساسيين إن لم يُعرف عنوانهما. لا يرسل شيئاً لأي خادم.
class ColumnMapper {
  ColumnMapper._();

  /// الكلمات الأطول أولاً داخل كل حقل لا يهم: يُحسب أفضل تطابق.
  static const _keywords = <ProductField, List<String>>{
    ProductField.name: [
      'اسم المادة',
      'اسم المنتج',
      'اسم الصنف',
      'اسم السلعة',
      'المادة',
      'المنتج',
      'الصنف',
      'السلعة',
      'الاسم',
      'اسم',
      'البيان',
      'المواد',
      'item name',
      'product name',
      'item',
      'product',
      'name',
      'description',
    ],
    ProductField.barcode: [
      'الباركود',
      'باركود',
      'بار كود',
      'الرمز',
      'رمز المادة',
      'كود المادة',
      'الكود',
      'كود',
      'barcode',
      'bar code',
      'ean',
      'upc',
      'sku',
      'code',
      'itemcode',
      'barcodetext',
    ],
    ProductField.brand: [
      'الماركة',
      'ماركة',
      'الماركه',
      'ماركه',
      'العلامة التجارية',
      'العلامه التجاريه',
      'brand',
      'brandname',
      'make',
    ],
    ProductField.category: [
      'التصنيف',
      'تصنيف',
      'القسم',
      'الفئة',
      'المجموعة',
      'مجموعة',
      'النوع',
      'category',
      'group',
      'department',
      'dept',
      'type',
      'groupname',
    ],
    ProductField.buyPrice: [
      'سعر الشراء',
      'سعر الشرا',
      'الشراء',
      'شراء',
      'سعر الكلفة',
      'الكلفة',
      'التكلفة',
      'كلفة',
      'سعر التكلفة',
      'سعر الجملة شراء',
      'buy price',
      'purchase price',
      'cost price',
      'cost',
      'buy',
      'purchase',
      'buyprice',
      'lastbuyprice',
    ],
    ProductField.sellPrice: [
      'سعر البيع',
      'سعر المفرد',
      'سعر بيع',
      'البيع',
      'بيع',
      'المفرد',
      'السعر',
      'سعر',
      'sell price',
      'sale price',
      'retail price',
      'price',
      'sell',
      'retail',
      'saleprice1',
      'saleprice',
    ],
    ProductField.qty: [
      'الكمية',
      'كمية',
      'الرصيد',
      'رصيد',
      'المخزون',
      'مخزون',
      'العدد',
      'الموجود',
      'المتوفر',
      'متوفر',
      'الكمية المتوفرة',
      'quantity',
      'qty',
      'stock',
      'balance',
      'on hand',
    ],
    ProductField.unit: ['الوحدة', 'وحدة', 'وحدة البيع', 'unit', 'uom'],
    ProductField.pack: [
      'العبوة',
      'عبوة',
      'التعبئة',
      'التعبئه',
      'الكارتون',
      'packing',
      'pack',
      'carton',
    ],
    ProductField.packSize: [
      'عدد الحبات',
      'عدد بالكارتون',
      'عدد الكارتون',
      'حبات الكارتون',
      'عدد في الكارتون',
      'عدد بالعبوة',
      'pcs per carton',
      'pack size',
      'units per pack',
    ],
    ProductField.packPrice: [
      'سعر الكارتون',
      'سعر العبوة',
      'سعر الكرتون',
      'سعر الكرتونة',
      'carton price',
      'pack price',
    ],
    ProductField.packBarcode: [
      'باركود العبوة',
      'باركود الكارتون',
      'باركود الكرتون',
      'carton barcode',
    ],
    ProductField.pack2: ['العبوة 2', 'العبوة الثانية', 'التعبئة 2'],
    ProductField.pack2Size: ['عدد الحبات 2', 'عدد العبوة الثانية'],
    ProductField.pack2Price: ['سعر العبوة 2', 'سعر العبوة الثانية'],
    ProductField.pack2Barcode: ['باركود العبوة 2', 'باركود العبوة الثانية'],
    ProductField.wholesalePrice: [
      'سعر الجملة',
      'الجملة',
      'جملة',
      'wholesale',
      'wholesale price',
    ],
    ProductField.privatePrice: ['السعر الخاص', 'سعر خاص', 'الخاص'],
    ProductField.packWholesale: ['جملة العبوة', 'جملة الكارتون'],
    ProductField.packPrivate: ['خاص العبوة', 'خاص الكارتون'],
    ProductField.supplier: [
      'المورد',
      'مورد',
      'الشركة',
      'الوكيل',
      'supplier',
      'vendor',
    ],
    ProductField.minQty: [
      'حد النقص',
      'الحد الادنى',
      'الحد الأدنى',
      'حد الطلب',
      'اقل كمية',
      'أقل كمية',
      'min qty',
      'minimum',
      'reorder',
      'min',
    ],
  };

  static ColumnMapping suggest(RawTable t) {
    final headers = [for (final h in t.headers) normalizeArabicSearchText(h)];
    final candidates =
        <({ProductField f, int col, double score, String why})>[];
    for (final e in _keywords.entries) {
      for (var c = 0; c < headers.length; c++) {
        final s = headerScore(headers[c], e.value);
        if (s > 0) {
          candidates.add((
            f: e.key,
            col: c,
            score: s,
            why: s >= 0.95
                ? 'العنوان «${t.headers[c]}»'
                : 'العنوان يشبه «${t.headers[c]}»',
          ));
        }
      }
    }
    candidates.sort((a, b) => b.score.compareTo(a.score));
    final fields = <ProductField, ColumnMatch>{};
    final usedCols = <int>{};
    for (final c in candidates) {
      if (fields.containsKey(c.f) || usedCols.contains(c.col)) continue;
      fields[c.f] = ColumnMatch(c.col, c.score, c.why);
      usedCols.add(c.col);
    }

    // بلا عنوان مفهوم: من شكل القيم، بثقة منخفضة تطلب نظرة.
    if (!fields.containsKey(ProductField.barcode)) {
      final c = _bestColumn(t, usedCols, _looksLikeBarcode);
      if (c != null) {
        fields[ProductField.barcode] = ColumnMatch(
          c,
          0.5,
          'قيمه أرقام طويلة مثل الباركود',
        );
        usedCols.add(c);
      }
    }
    if (!fields.containsKey(ProductField.name)) {
      final c = _bestColumn(t, usedCols, _looksLikeName);
      if (c != null) {
        fields[ProductField.name] = ColumnMatch(
          c,
          0.5,
          'قيمه نصوص مثل الأسماء',
        );
        usedCols.add(c);
      }
    }
    if (!fields.containsKey(ProductField.sellPrice)) {
      final c = _bestColumn(t, usedCols, _looksLikePrice);
      if (c != null) {
        fields[ProductField.sellPrice] = ColumnMatch(
          c,
          0.4,
          'قيمه أرقام مثل الأسعار',
        );
      }
    }
    return ColumnMapping(fields);
  }

  /// 1 = تطابق تام، 0.6..0.9 = العنوان يحتوي الكلمة (الأطول أفضل)، 0 = لا.
  static double headerScore(String header, List<String> keywords) {
    if (header.isEmpty) return 0;
    var best = 0.0;
    for (final raw in keywords) {
      final k = normalizeArabicSearchText(raw);
      if (k.isEmpty) continue;
      if (header == k) return 1;
      final padded = ' $header ';
      if (padded.contains(' $k ')) {
        final s = 0.6 + 0.3 * (k.length / header.length);
        if (s > best) best = s;
      }
    }
    return best;
  }

  static int? _bestColumn(
    RawTable t,
    Set<int> used,
    bool Function(String) test,
  ) {
    final sample = t.rows.take(50).toList();
    if (sample.isEmpty) return null;
    int? best;
    var bestRatio = 0.0;
    for (var c = 0; c < t.columnCount; c++) {
      if (used.contains(c)) continue;
      var filled = 0;
      var hits = 0;
      for (final r in sample) {
        final v = r.cell(c)?.trim() ?? '';
        if (v.isEmpty) continue;
        filled++;
        if (test(v)) hits++;
      }
      if (filled < 3) continue;
      final ratio = hits / filled;
      if (ratio >= 0.8 && ratio > bestRatio) {
        best = c;
        bestRatio = ratio;
      }
    }
    return best;
  }

  static bool _looksLikeBarcode(String v) =>
      RegExp(r'^\d{8,14}$').hasMatch(normalizeBarcode(v));

  static bool _looksLikeName(String v) =>
      RegExp(r'[ء-يa-zA-Z]{2,}').hasMatch(v) &&
      parseImportNumber(v).value == null;

  static bool _looksLikePrice(String v) {
    final n = parseImportNumber(v).value;
    return n != null && n >= 50;
  }

  /// بصمة عناوين الملف: ملف بنفس العناوين يأخذ القالب المحفوظ.
  static String headerSignature(RawTable t) =>
      [for (final h in t.headers) normalizeArabicSearchText(h)].join('|');
}
