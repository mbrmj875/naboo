/// بيانات شاشة طباعة ملصقات الباركود: القوائم الثلاث، وسعر آخر طباعة،
/// وتثبيت الرمز الداخلي بعد نجاح الطباعة.
///
/// «سعر آخر طباعة» يُحفظ في `app_settings` (جدول مُزامَن) بمفتاح لكل منتج
/// على معرّفه العام، فيعرف كل جهاز في المحل ما طُبع وما تغيّر سعره، بلا
/// تعديل في جدول المنتجات ولا في الخادم.
library;

import 'dart:convert';

import 'package:sqflite/sqflite.dart';

import '../models/product_variant_kind.dart';
import '../printing/barcode_label.dart';
import 'app_settings_repository.dart';
import 'cloud_sync_service.dart';
import 'database_helper.dart';

/// تبويبات الشاشة.
enum LabelTab {
  missing('بلا باركود'),
  priceChanged('تغيّر سعره'),
  all('الكل');

  const LabelTab(this.label);
  final String label;
}

/// منتج في قائمة الطباعة.
class LabelProduct {
  const LabelProduct({
    required this.id,
    required this.globalId,
    required this.name,
    required this.barcode,
    required this.price,
    required this.qty,
    this.byWeight = false,
    this.tracked = true,
    this.spec = '',
    this.printedPrice,
  });

  final int id;
  final String globalId;
  final String name;
  final String barcode;
  final double price;
  final double qty;
  final bool byWeight;
  final bool tracked;

  /// اللزوجة (لمنتجات الزيت والسوائل).
  final String spec;

  /// السعر يوم آخر طباعة؛ `null` = لم يُطبع له ملصق من هذه الشاشة.
  final double? printedPrice;

  bool get internal => BarcodeLabelRepository.isInternalCode(barcode);
  bool get printed => printedPrice != null;
  bool get priceChanged => printed && (printedPrice! - price).abs() > 0.004;

  /// العدد المقترح: كمية المخزون (منتج الوزن وغير المتتبَّع ملصق واحد).
  int get suggestedCopies {
    if (byWeight || !tracked || !qty.isFinite) return 1;
    return qty.ceil().clamp(1, 999);
  }

  LabelProduct copyWith({String? barcode, double? printedPrice}) =>
      LabelProduct(
        id: id,
        globalId: globalId,
        name: name,
        barcode: barcode ?? this.barcode,
        price: price,
        qty: qty,
        byWeight: byWeight,
        tracked: tracked,
        spec: spec,
        printedPrice: printedPrice ?? this.printedPrice,
      );
}

class BarcodeLabelRepository {
  BarcodeLabelRepository({Future<Database> Function()? db, this.tenantId = 1})
    : _db = db ?? (() => DatabaseHelper().database);

  final Future<Database> Function() _db;
  final int tenantId;

  static const _printedPrefix = 'inv.label.p.';

  /// رمز يولّده التطبيق (لا باركود مصنع): فارغ، أو `P…` القديم، أو EAN-13
  /// داخلي يبدأ بـ 2. منتج رمزه داخلي يحتاج ملصقاً ليُمسح.
  static bool isInternalCode(String code) {
    final c = code.trim();
    if (c.isEmpty) return true;
    if (RegExp(r'^P\d{10,}$').hasMatch(c)) return true;
    return c.startsWith('2') && InternalEan13.isValid(c);
  }

  String _scoped(String k) => 't:${tenantId <= 0 ? 1 : tenantId}:$k';

  /// أسعار آخر طباعة: المعرّف العام ← السعر.
  Future<Map<String, double>> printedPrices() async {
    final db = await _db();
    await db.execute(
      'CREATE TABLE IF NOT EXISTS app_settings '
      '(key TEXT PRIMARY KEY, value TEXT, updatedAt TEXT NOT NULL)',
    );
    final prefix = _scoped(_printedPrefix);
    final rows = await db.query(
      'app_settings',
      columns: ['key', 'value'],
      where: 'key LIKE ?',
      whereArgs: ['$prefix%'],
    );
    final out = <String, double>{};
    for (final r in rows) {
      final k = (r['key'] as String).substring(prefix.length);
      try {
        final m = jsonDecode('${r['value']}');
        final p = m is Map ? m['p'] : null;
        if (p is num) out[k] = p.toDouble();
      } catch (_) {}
    }
    return out;
  }

  /// كل المنتجات القابلة للطباعة (بلا أم عائلة الزيت)، مع اللزوجة وسعر آخر
  /// طباعة.
  Future<List<LabelProduct>> _all({String query = ''}) async {
    final db = await _db();
    final q = query.trim().toLowerCase();
    final where = <String>[
      'p.tenantId = ?',
      'p.isActive = 1',
      'IFNULL(p.isService, 0) = 0',
      ProductVariantKind.sqlNotFluidFamilyParentOf('p.variantKind'),
    ];
    final args = <Object?>[tenantId];
    if (q.isNotEmpty) {
      where.add(
        "(LOWER(p.name) LIKE ? OR LOWER(IFNULL(p.productCode, '')) LIKE ? "
        "OR IFNULL(p.barcode, '') LIKE ?)",
      );
      args.addAll(['%$q%', '%$q%', '%$q%']);
    }
    final hasGrades = (await db.rawQuery(
      "SELECT 1 FROM sqlite_master WHERE type = 'table' "
      "AND name = 'product_oil_grades'",
    )).isNotEmpty;
    final viscosity = hasGrades
        ? '''(SELECT g.viscosity FROM product_oil_grades g
               WHERE g.linkedProductId = p.id AND g.deleted_at IS NULL
               LIMIT 1)'''
        : "''";
    final rows = await db.rawQuery('''
      SELECT p.id, p.global_id, p.name, p.barcode, p.sellPrice, p.qty,
             p.stockBaseKind, p.trackInventory,
             $viscosity AS viscosity
      FROM products p
      WHERE ${where.join(' AND ')}
      ORDER BY p.name COLLATE NOCASE ASC
    ''', args);
    final printed = await printedPrices();
    return [
      for (final r in rows)
        () {
          final id = (r['id'] as num).toInt();
          final gid = (r['global_id'] as String?)?.trim() ?? '';
          final key = gid.isEmpty ? 'id$id' : gid;
          return LabelProduct(
            id: id,
            globalId: key,
            name: '${r['name'] ?? ''}'.trim(),
            barcode: '${r['barcode'] ?? ''}'.trim(),
            price: (r['sellPrice'] as num?)?.toDouble() ?? 0,
            qty: (r['qty'] as num?)?.toDouble() ?? 0,
            byWeight: ((r['stockBaseKind'] as num?)?.toInt() ?? 0) == 1,
            tracked: ((r['trackInventory'] as num?)?.toInt() ?? 1) == 1,
            spec: '${r['viscosity'] ?? ''}'.trim(),
            printedPrice: printed[key],
          );
        }(),
    ];
  }

  static bool inTab(LabelProduct p, LabelTab tab) => switch (tab) {
    LabelTab.missing => p.internal && !p.printed,
    LabelTab.priceChanged => p.priceChanged,
    LabelTab.all => true,
  };

  /// منتجات تبويب، مع البحث.
  Future<List<LabelProduct>> list(LabelTab tab, {String query = ''}) async {
    final all = await _all(query: query);
    return [
      for (final p in all)
        if (inTab(p, tab)) p,
    ];
  }

  /// عدد كل تبويب (بلا بحث).
  Future<Map<LabelTab, int>> counts() async {
    final all = await _all();
    return {
      for (final t in LabelTab.values) t: all.where((p) => inTab(p, t)).length,
    };
  }

  /// منتج بباركوده (للماسح).
  Future<LabelProduct?> byBarcode(String code) async {
    final c = code.trim();
    if (c.isEmpty) return null;
    for (final p in await _all()) {
      if (p.barcode == c) return p;
    }
    return null;
  }

  /// يعطي كل منتج بلا رمز رمزاً داخلياً EAN-13 (لا يُحفظ بعد). يتجنب أي رمز
  /// موجود في المحل.
  Future<List<LabelProduct>> withCodes(List<LabelProduct> items) async {
    if (items.every((p) => p.barcode.isNotEmpty)) return items;
    final db = await _db();
    final used = {
      for (final r in await db.rawQuery(
        "SELECT barcode FROM products WHERE IFNULL(TRIM(barcode), '') != ''",
      ))
        '${r['barcode']}'.trim(),
    };
    return [
      for (final p in items)
        if (p.barcode.isNotEmpty)
          p
        else
          () {
            var salt = 0;
            var code = InternalEan13.forGlobalId(p.globalId);
            while (used.contains(code)) {
              code = InternalEan13.forGlobalId(p.globalId, salt: ++salt);
            }
            used.add(code);
            return p.copyWith(barcode: code);
          }(),
    ];
  }

  /// بعد نجاح الطباعة فقط: يثبّت الرموز الجديدة ويسجّل سعر آخر طباعة.
  Future<void> markPrinted(List<LabelProduct> printed) async {
    if (printed.isEmpty) return;
    final db = await _db();
    final now = DateTime.now().toIso8601String();
    await db.transaction((txn) async {
      for (final p in printed) {
        if (p.barcode.isNotEmpty) {
          await txn.update(
            'products',
            {'barcode': p.barcode, 'updatedAt': now},
            where: "id = ? AND tenantId = ? AND IFNULL(TRIM(barcode), '') = ''",
            whereArgs: [p.id, tenantId],
          );
        }
        await txn.insert('app_settings', {
          'key': _scoped('$_printedPrefix${p.globalId}'),
          'value': jsonEncode({'p': p.price, 'at': now}),
          'updatedAt': now,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
    });
    _scheduleSync();
  }

  /// للاختبارات: بلا مزامنة.
  static bool syncEnabled = true;

  void _scheduleSync() {
    if (!syncEnabled) return;
    try {
      CloudSyncService.instance.scheduleSyncSoon();
    } catch (_) {}
  }

  /// لتهيئة اختبار: يكتب سعر طباعة سابق.
  Future<void> debugSetPrinted(String globalId, double price) =>
      AppSettingsRepository.instance.setForTenant(
        '$_printedPrefix$globalId',
        jsonEncode({'p': price}),
        tenantId: tenantId,
      );
}
