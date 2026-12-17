import 'package:sqflite/sqflite.dart';

import '../../../services/database_helper.dart';
import '../../../services/tenant_context_service.dart';
import '../../../utils/stock_qty_format.dart';
import '../../../utils/stock_quantity_kind.dart';

/// سطر في جدول طباعة/تصدير المنتجات (docs/specs/products_export_plan_ar.md).
/// المنتج في «المحل» و«المخزن» معاً = سطران، كلٌّ باسم مكانه.
class ProductExportRow {
  const ProductExportRow({
    required this.productId,
    required this.name,
    required this.category,
    required this.brand,
    required this.place,
    required this.buyPrice,
    required this.sellPrice,
    required this.qty,
    required this.unit,
    required this.tracked,
  });

  final int productId;
  final String name;
  final String category;
  final String brand;

  /// اسم المستودع كما سمّاه المحل، بلا «نوع».
  final String place;
  final double buyPrice;
  final double sellPrice;
  final double qty;

  /// «لتر» أو «كغم» أو فارغ للقطع.
  final String unit;

  /// خدمة أو منتج بلا تتبع مخزون: الكمية «—».
  final bool tracked;

  String get qtyText {
    if (!tracked) return '—';
    final q = StockQtyFormat.format(qty);
    return unit.isEmpty ? q : '$q $unit';
  }
}

/// ملخص أسفل الجدول.
class ProductExportSummary {
  const ProductExportSummary({
    required this.products,
    required this.buyValue,
    required this.sellValue,
  });

  final int products;
  final double buyValue;
  final double sellValue;

  static ProductExportSummary of(List<ProductExportRow> rows) {
    var buy = 0.0;
    var sell = 0.0;
    final ids = <int>{};
    for (final r in rows) {
      ids.add(r.productId);
      if (!r.tracked || r.qty <= 0) continue;
      buy += r.qty * r.buyPrice;
      sell += r.qty * r.sellPrice;
    }
    return ProductExportSummary(
      products: ids.length,
      buyValue: buy,
      sellValue: sell,
    );
  }
}

abstract final class ProductsExportRows {
  static String unitOf(int baseKind) => switch (baseKind) {
    StockBaseKind.volumeLiter => 'لتر',
    StockBaseKind.weightKg => 'كغم',
    _ => '',
  };

  /// اسما المكانين: الأول بحسب `isDefault DESC, id` هو المحل، والثاني المخزن
  /// (كما في `StockEngine.warehouseOf`).
  static Future<({String shop, String store})> placeNames(
    DatabaseExecutor db,
    int tenantId,
  ) async {
    final rows = await db.rawQuery(
      'SELECT name FROM warehouses WHERE tenantId = ? AND isActive = 1 '
      'ORDER BY isDefault DESC, id LIMIT 2',
      [tenantId],
    );
    String at(int i, String d) {
      if (rows.length <= i) return d;
      final n = '${rows[i]['name'] ?? ''}'.trim();
      return n.isEmpty ? d : n;
    }

    return (shop: at(0, 'المحل'), store: at(1, 'المخزن'));
  }

  /// أسطر [ids] بترتيبها. أمّ عائلة الزيت/الهيدروليك لا تُصدَّر.
  static Future<List<ProductExportRow>> load(
    List<int> ids, {
    DatabaseExecutor? db,
    int? tenantId,
  }) async {
    final exec = db ?? await DatabaseHelper().database;
    final tid = tenantId ?? TenantContextService.instance.activeTenantId;
    final places = await placeNames(exec, tid);
    final byId = <int, Map<String, Object?>>{};
    final clean = ids.where((e) => e > 0).toSet().toList();
    for (var i = 0; i < clean.length; i += 500) {
      final chunk = clean.sublist(
        i,
        i + 500 > clean.length ? clean.length : i + 500,
      );
      final marks = List.filled(chunk.length, '?').join(',');
      final rows = await exec.rawQuery(
        '''
        SELECT p.id, p.name,
          IFNULL(c.name, '') AS category, IFNULL(b.name, '') AS brand,
          IFNULL(p.buyPrice, 0) AS buy, IFNULL(p.sellPrice, 0) AS sell,
          COALESCE(v.sumQty, p.qty, 0) AS shopQty,
          IFNULL(p.store_qty, 0) AS storeQty,
          IFNULL(p.stockBaseKind, 0) AS baseKind,
          IFNULL(p.trackInventory, 1) AS track,
          IFNULL(p.isService, 0) AS service
        FROM products p
        LEFT JOIN categories c ON c.id = p.categoryId
        LEFT JOIN brands b ON b.id = p.brandId
        LEFT JOIN (
          SELECT productId, SUM(quantity) AS sumQty FROM product_variants
          WHERE deleted_at IS NULL AND productId IN ($marks)
          GROUP BY productId
        ) v ON v.productId = p.id
        WHERE p.tenantId = ? AND p.id IN ($marks)
          AND IFNULL(p.variantKind, 0) NOT IN (2, 3)
      ''',
        [...chunk, tid, ...chunk],
      );
      for (final r in rows) {
        byId[(r['id'] as num).toInt()] = r;
      }
    }
    final out = <ProductExportRow>[];
    for (final id in ids) {
      final r = byId.remove(id);
      if (r == null) continue;
      final tracked =
          (r['track'] as num?)?.toInt() != 0 &&
          (r['service'] as num?)?.toInt() != 1;
      final shopQty = (r['shopQty'] as num?)?.toDouble() ?? 0;
      final storeQty = (r['storeQty'] as num?)?.toDouble() ?? 0;
      ProductExportRow row(String place, double q) => ProductExportRow(
        productId: id,
        name: '${r['name'] ?? ''}'.trim(),
        category: '${r['category'] ?? ''}'.trim(),
        brand: '${r['brand'] ?? ''}'.trim(),
        place: place,
        buyPrice: (r['buy'] as num?)?.toDouble() ?? 0,
        sellPrice: (r['sell'] as num?)?.toDouble() ?? 0,
        qty: q,
        unit: unitOf((r['baseKind'] as num?)?.toInt() ?? 0),
        tracked: tracked,
      );
      if (!tracked) {
        out.add(row(places.shop, 0));
        continue;
      }
      // سطر لكل مكان فيه كمية؛ بلا كمية = سطر واحد باسم المحل.
      final inStore = storeQty != 0;
      if (shopQty != 0 || !inStore) out.add(row(places.shop, shopQty));
      if (inStore) out.add(row(places.store, storeQty));
    }
    return out;
  }
}
