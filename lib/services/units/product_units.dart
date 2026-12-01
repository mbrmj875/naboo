import 'package:sqflite/sqflite.dart';

import '../../utils/stock_quantity_kind.dart';

/// وحدات الصنف: الكرتون والدبّة طرق كتابة وعرض لرقم واحد في القاعدة
/// (المخزون والكلفة بالقطعة أو اللتر دائماً). سيناريو الوحدات، و3 إلى و7.
class UnitDef {
  const UnitDef({
    this.id,
    required this.name,
    required this.factor,
    this.sellPrice,
    this.barcode,
    this.isDefault = false,
  });

  final int? id;
  final String name;

  /// كم فيها من الوحدة الأساسية.
  final double factor;
  final double? sellPrice;
  final String? barcode;
  final bool isDefault;

  bool get isBase => (factor - 1).abs() < 1e-9;

  static UnitDef fromRow(Map<String, Object?> r) => UnitDef(
        id: (r['id'] as num?)?.toInt(),
        name: (r['unitName'] ?? '').toString(),
        factor: (r['factorToBase'] as num?)?.toDouble() ?? 1,
        sellPrice: (r['sellPrice'] as num?)?.toDouble(),
        barcode: r['barcode']?.toString(),
        isDefault: ((r['isDefault'] as num?)?.toInt() ?? 0) == 1,
      );
}

abstract final class ProductUnits {
  static String baseName(int stockBaseKind) => switch (stockBaseKind) {
        StockBaseKind.volumeLiter => 'لتر',
        StockBaseKind.weightKg => 'كغم',
        _ => 'قطعة',
      };

  /// الوحدات الفعّالة الأكبر من الأساسية، من الأكبر للأصغر.
  static Future<List<UnitDef>> bigUnits(
    DatabaseExecutor db,
    int productId,
  ) async {
    final rows = await db.query(
      'product_unit_variants',
      where: 'productId = ? AND isActive = 1',
      whereArgs: [productId],
    );
    final out = [
      for (final r in rows) UnitDef.fromRow(r),
    ].where((u) => u.factor > 1 + 1e-9).toList()
      ..sort((a, b) => b.factor.compareTo(a.factor));
    return out;
  }

  /// كل الوحدات الكبرى لكل الأصناف باستعلام واحد (لقائمة المنتجات).
  /// نسخة محفوظة 30 ثانية حتى لا تسأل كل بطاقة القاعدة.
  static Future<Map<int, List<UnitDef>>>? _allCache;
  static DateTime? _allAt;

  static Future<Map<int, List<UnitDef>>> allBigUnits(DatabaseExecutor db) {
    final at = _allAt;
    if (_allCache != null &&
        at != null &&
        DateTime.now().difference(at) < const Duration(seconds: 30)) {
      return _allCache!;
    }
    _allAt = DateTime.now();
    return _allCache = () async {
      final out = <int, List<UnitDef>>{};
      try {
        final rows = await db.query(
          'product_unit_variants',
          where: 'isActive = 1 AND factorToBase > 1',
        );
        for (final r in rows) {
          final pid = (r['productId'] as num?)?.toInt();
          if (pid == null) continue;
          (out[pid] ??= []).add(UnitDef.fromRow(r));
        }
        for (final l in out.values) {
          l.sort((a, b) => b.factor.compareTo(a.factor));
        }
      } catch (_) {}
      return out;
    }();
  }

  static void clearCache() {
    _allCache = null;
    _allAt = null;
  }

  static String _n(double v) {
    final r = (v * 1000).roundToDouble() / 1000;
    if (r == r.roundToDouble()) return r.toInt().toString();
    return r.toStringAsFixed((r * 10) == (r * 10).roundToDouble() ? 1 : 2);
  }

  /// «17 كرتون و17 قطعة» من 833 قطعة. الباقي دائماً بالوحدة الأساسية
  /// (لا بنصف الكرتون). بلا وحدة كبرى: «833 قطعة».
  static String breakdown(
    double baseQty, {
    required List<UnitDef> units,
    required String base,
  }) {
    final neg = baseQty < 0;
    final q = baseQty.abs();
    final big = units.where((u) => u.factor > 1 + 1e-9).toList()
      ..sort((a, b) => b.factor.compareTo(a.factor));
    if (big.isEmpty) return '${neg ? '-' : ''}${_n(q)} $base';
    final u = big.first;
    final whole = (q / u.factor + 1e-9).floor();
    final rest = q - whole * u.factor;
    final parts = <String>[
      if (whole > 0) '$whole ${u.name}',
      if (rest > 1e-6 || whole == 0) '${_n(rest)} $base',
    ];
    return '${neg ? '-' : ''}${parts.join(' و')}';
  }

  /// يقبل الكمية بالوحدة إن أعطت قطعاً كاملة: 1.5 كرتون (72) نعم، و0.3
  /// كرتون (14.4) لا. اللتر والكيلو يقبلان أي كسر.
  static String? checkEntered({
    required double entered,
    required double factor,
    required int stockBaseKind,
    required String unitName,
  }) {
    if (!(entered > 0)) return 'اكتب الكمية';
    if (StockBaseKind.allowsFractional(stockBaseKind)) return null;
    final base = entered * factor;
    if ((base - base.roundToDouble()).abs() > 1e-6) {
      return '${_n(entered)} $unitName = ${_n(base)} قطعة، والقطعة لا تُباع بكسر';
    }
    return null;
  }

  /// سعر الوحدة الفارغ = عدد ما فيها × سعر الوحدة الأساسية.
  static double unitPrice(UnitDef u, double baseSell) =>
      (u.sellPrice ?? 0) > 0 ? u.sellPrice! : u.factor * baseSell;

  /// تنبيه: الكرتون أغلى من قطعه بالمفرد (غالباً خطأ).
  static String? bulkPriceWarning(UnitDef u, double baseSell, String base) {
    final p = u.sellPrice ?? 0;
    if (p <= 0 || baseSell <= 0 || u.factor <= 1) return null;
    final loose = u.factor * baseSell;
    if (p <= loose + 1e-6) return null;
    return '«${u.name}» أغلى من ${_n(u.factor)} $base بالمفرد '
        '(${_n(loose)})';
  }

  /// ربح الوحدة على كلفتها: (السعر − الكلفة × العامل) ÷ الكلفة × العامل.
  static double? unitMarkup(UnitDef u, double baseSell, double baseCost) {
    final cost = baseCost * u.factor;
    if (cost <= 0) return null;
    return (unitPrice(u, baseSell) - cost) / cost * 100;
  }

  /// قرار 8: جزء من كرتون يُرجع بنصيبه من سعر الكرتون.
  static double partialReturnPrice({
    required double unitSoldPrice,
    required double factor,
    required double baseQtyReturned,
  }) =>
      factor <= 0 ? 0 : unitSoldPrice / factor * baseQtyReturned;

  /// قرار 5: القطع المفردة بلغت حجم وحدة أكبر → اقتراح البيع بها.
  static UnitDef? rollUpSuggestion(double baseQty, List<UnitDef> units) {
    final big = units.where((u) => u.factor > 1 + 1e-9).toList()
      ..sort((a, b) => b.factor.compareTo(a.factor));
    for (final u in big) {
      if (baseQty + 1e-9 >= u.factor) return u;
    }
    return null;
  }

  /// قرار 3: حجم الوحدة يُقفل بعد أول حركة.
  static Future<bool> isUsed(DatabaseExecutor db, int unitVariantId) async {
    Future<bool> any(String table, String col) async {
      try {
        final r = await db.rawQuery(
          'SELECT 1 FROM $table WHERE $col = ? LIMIT 1',
          [unitVariantId],
        );
        return r.isNotEmpty;
      } catch (_) {
        return false;
      }
    }

    return await any('invoice_items', 'unitVariantId') ||
        await any('purchase_list_lines', 'unit_variant_id');
  }

  /// الوحدة الافتراضية في الشراء: آخر وحدة اشترى بها الصنف، وأول مرة أكبر وحدة.
  static Future<UnitDef?> defaultPurchaseUnit(
    DatabaseExecutor db,
    int productId,
  ) async {
    final units = await bigUnits(db, productId);
    if (units.isEmpty) return null;
    try {
      final r = await db.rawQuery(
        'SELECT unit_variant_id AS u FROM purchase_list_lines '
        'WHERE product_id = ? ORDER BY updatedAt DESC LIMIT 1',
        [productId],
      );
      if (r.isNotEmpty) {
        final id = (r.first['u'] as num?)?.toInt();
        if (id == null) return null; // آخر شراء كان بالوحدة الأساسية
        for (final u in units) {
          if (u.id == id) return u;
        }
      }
    } catch (_) {}
    return units.first;
  }

  /// قرار 4: القطعة لا تُباع بكسر. [needs]: (الصنف، الكمية بالأساس، الاسم).
  static Future<void> enforceWholePieces(
    DatabaseExecutor db,
    Iterable<(int, double, String)> needs,
  ) async {
    final frac = [
      for (final n in needs)
        if ((n.$2 - n.$2.roundToDouble()).abs() > 1e-6) n,
    ];
    if (frac.isEmpty) return;
    final ids = {for (final n in frac) n.$1}.toList();
    final rows = await db.rawQuery(
      'SELECT id, IFNULL(stockBaseKind, 0) AS k FROM products '
      'WHERE id IN (${List.filled(ids.length, '?').join(',')})',
      ids,
    );
    final kind = {
      for (final r in rows)
        (r['id'] as num).toInt(): (r['k'] as num?)?.toInt() ?? 0,
    };
    for (final n in frac) {
      final k = kind[n.$1];
      if (k == null || StockBaseKind.allowsFractional(k)) continue;
      throw FormatException(
        '«${n.$3}»: ${_n(n.$2)} قطعة. القطعة لا تُباع بكسر.',
      );
    }
  }
}
