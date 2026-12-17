import 'stock/stock_engine.dart';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';
import 'sync_queue_service.dart';

import '../owner/owner_command_center_refresh_bridge.dart';
import '../owner/models/owner_section_ttl.dart';
import '../owner/services/business_audit_log_service.dart';
import 'cloud_sync_service.dart';
import 'marketplace/marketplace_catalog_sync_service.dart';
import 'database_helper.dart';
import 'tenant_context_service.dart';
import '../models/new_product_extra_unit.dart';
import '../models/product_variant_kind.dart';
import '../utils/app_logger.dart';
import '../utils/iqd_money.dart';
import '../utils/sale_grid_search.dart';
import '../printing/barcode_label.dart' show InternalEan13;
import 'marketplace_sync_service.dart';
import 'units/product_units.dart';

class ProductRepository {
  final DatabaseHelper _dbHelper = DatabaseHelper();
  final TenantContextService _tenant = TenantContextService.instance;

  Future<Database> get _db async => _dbHelper.database;

  /// باركود داخلي ثابت للمنتجات التي لا تملك باركود.
  /// - Code128: يدعم الحروف والأرقام
  /// - فريد: tenantId + productId
  static String internalBarcodeValue({
    required int tenantId,
    required int productId,
  }) {
    final t = tenantId.clamp(1, 9999).toString().padLeft(2, '0');
    final p = productId.clamp(1, 999999999).toString().padLeft(8, '0');
    return 'P$t$p';
  }

  /// الرمز الداخلي لمنتج جديد بلا باركود: EAN-13 رقمي من معرّفه العام
  /// (يُقرأ بكل ماسح، وثابت على كل الأجهزة). بلا معرّف عام: الصيغة القديمة.
  static String internalCodeFor({
    required int tenantId,
    required int productId,
    String? globalId,
  }) {
    final g = globalId?.trim() ?? '';
    return g.isEmpty
        ? internalBarcodeValue(tenantId: tenantId, productId: productId)
        : InternalEan13.forGlobalId(g);
  }

  Future<void> _ensureInternalBarcodeIfMissing(
    DatabaseExecutor e,
    int productId,
  ) async {
    final rows = await e.query(
      'products',
      columns: ['barcode', 'tenantId', 'variantKind', 'global_id'],
      where: 'id = ? AND isActive = 1',
      whereArgs: [productId],
      limit: 1,
    );
    if (rows.isEmpty) return;
    final r = rows.first;
    // العائلة (الأم) اسم يجمع اللزوجات فقط: الباركود لكل لزوجة لا لها.
    if (ProductVariantKind.isFluidFamilyParent(r)) return;
    final bc = (r['barcode'] as String?)?.trim() ?? '';
    if (bc.isNotEmpty) return;
    final tenantId = (r['tenantId'] as num?)?.toInt() ?? _tenant.activeTenantId;
    final code = internalCodeFor(
      tenantId: tenantId,
      productId: productId,
      globalId: r['global_id'] as String?,
    );
    await e.update(
      'products',
      {'barcode': code, 'updatedAt': DateTime.now().toIso8601String()},
      where: 'id = ?',
      whereArgs: [productId],
    );
  }

  Future<List<Map<String, dynamic>>> listProductsMissingBarcode({
    required int tenantId,
    int limit = 500,
  }) async {
    final db = await _db;
    return db.rawQuery(
      '''
      SELECT id, name, barcode, sellPrice, qty, stockBaseKind, trackInventory
      FROM products
      WHERE tenantId = ? AND isActive = 1
        AND (barcode IS NULL OR TRIM(barcode) = '')
        AND ${ProductVariantKind.sqlNotFluidFamilyParent}
      ORDER BY name COLLATE NOCASE ASC
      LIMIT ?
      ''',
      [tenantId, limit],
    );
  }

  Future<void> assignInternalBarcodesToMissing({
    required int tenantId,
  }) async {
    final db = await _db;
    final rows = await db.rawQuery(
      '''
      SELECT id FROM products
      WHERE tenantId = ? AND isActive = 1
        AND (barcode IS NULL OR TRIM(barcode) = '')
        AND ${ProductVariantKind.sqlNotFluidFamilyParent}
      ''',
      [tenantId],
    );
    if (rows.isEmpty) return;
    await db.transaction((txn) async {
      for (final r in rows) {
        final id = (r['id'] as num?)?.toInt();
        if (id == null || id <= 0) continue;
        final code = internalBarcodeValue(tenantId: tenantId, productId: id);
        await txn.update(
          'products',
          {'barcode': code, 'updatedAt': DateTime.now().toIso8601String()},
          where: 'id = ?',
          whereArgs: [id],
        );
      }
    });
    CloudSyncService.instance.scheduleSyncSoon();
  }

  Future<void> assignInternalBarcodesForIds({
    required int tenantId,
    required List<int> productIds,
  }) async {
    final ids = productIds.where((e) => e > 0).toSet().toList();
    if (ids.isEmpty) return;
    final db = await _db;
    await db.transaction((txn) async {
      for (final id in ids) {
        final rows = await txn.query(
          'products',
          columns: ['barcode'],
          where: 'id = ? AND tenantId = ? AND isActive = 1',
          whereArgs: [id, tenantId],
          limit: 1,
        );
        if (rows.isEmpty) continue;
        final bc = (rows.first['barcode'] as String?)?.trim() ?? '';
        if (bc.isNotEmpty) continue;
        final code = internalBarcodeValue(tenantId: tenantId, productId: id);
        await txn.update(
          'products',
          {'barcode': code, 'updatedAt': DateTime.now().toIso8601String()},
          where: 'id = ?',
          whereArgs: [id],
        );
      }
    });
    CloudSyncService.instance.scheduleSyncSoon();
  }

  Future<List<Map<String, dynamic>>> listProductsWithBarcodeForLabels({
    required int tenantId,
    int limit = 500,
  }) async {
    final db = await _db;
    return db.rawQuery(
      '''
      SELECT id, name, barcode, sellPrice, qty, stockBaseKind, trackInventory
      FROM products
      WHERE tenantId = ? AND isActive = 1
        AND barcode IS NOT NULL AND TRIM(barcode) != ''
        AND ${ProductVariantKind.sqlNotFluidFamilyParent}
      ORDER BY name COLLATE NOCASE ASC
      LIMIT ?
      ''',
      [tenantId, limit],
    );
  }

  /// استعلام منتجات لواجهة طباعة الباركود (بحث + فلترة: له/بدون باركود).
  Future<List<Map<String, dynamic>>> queryProductsForBarcodeLabels({
    required int tenantId,
    required String query,
    required int hasBarcodeFilter, // 0=الكل، 1=له باركود، 2=بدون باركود
    int limit = 500,
  }) async {
    final db = await _db;
    final q = query.trim().toLowerCase();
    final where = <String>[
      'tenantId = ?',
      'isActive = 1',
      ProductVariantKind.sqlNotFluidFamilyParent,
    ];
    final args = <Object?>[tenantId];

    if (hasBarcodeFilter == 1) {
      where.add('barcode IS NOT NULL AND TRIM(barcode) != \'\'');
    } else if (hasBarcodeFilter == 2) {
      where.add('(barcode IS NULL OR TRIM(barcode) = \'\')');
    }

    if (q.isNotEmpty) {
      where.add(
        '(LOWER(name) LIKE ? OR LOWER(IFNULL(productCode, \'\')) LIKE ? OR IFNULL(barcode, \'\') LIKE ?)',
      );
      args.addAll(['%$q%', '%$q%', '%$q%']);
    }

    final whereSql = 'WHERE ${where.join(' AND ')}';
    return db.rawQuery(
      '''
      SELECT id, name, productCode, barcode, sellPrice, qty, stockBaseKind, trackInventory
      FROM products
      $whereSql
      ORDER BY name COLLATE NOCASE ASC
      LIMIT ?
      ''',
      [...args, limit],
    );
  }

  Future<List<Map<String, dynamic>>> getProductsForBarcodeLabelsByIds({
    required int tenantId,
    required List<int> productIds,
  }) async {
    if (productIds.isEmpty) return const [];
    final db = await _db;
    final ids = productIds.where((e) => e > 0).toSet().toList();
    if (ids.isEmpty) return const [];
    final placeholders = List.filled(ids.length, '?').join(',');
    return db.rawQuery(
      '''
      SELECT id, name, barcode, sellPrice, qty, stockBaseKind, trackInventory
      FROM products
      WHERE tenantId = ? AND isActive = 1
        AND id IN ($placeholders)
      ORDER BY name COLLATE NOCASE ASC
      ''',
      [tenantId, ...ids],
    );
  }

  /// يُستخدم لعمل تحديث فوري عند تثبيت/إلغاء تثبيت منتج عبر أي شاشة.
  static final ValueNotifier<int> pinnedVersion = ValueNotifier<int>(0);

  /// كانت تضيف 4 مواد تجريبية (Pringles…) لأي جهاز فارغ بلا حساب ولا معرّف
  /// مزامنة. أُوقفت بقرار المالك 2026-11-30: المحل الجديد يبدأ فارغاً وتظهر
  /// له بطاقة «هل كنت تستخدم تطبيقاً آخر؟».
  Future<void> seedIfEmpty() async {}

  /// تصنيفات لإدارة الإعدادات (مع اسم الأب إن وُجد).
  Future<List<Map<String, dynamic>>> listCategoriesForSettings() async {
    final db = await _db;
    return db.rawQuery('''
      SELECT c.id, c.name, c.parentId, c.description, p.name AS parentName
      FROM categories c
      LEFT JOIN categories p ON p.id = c.parentId
      WHERE c.isActive = 1
      ORDER BY c.name COLLATE NOCASE ASC
    ''');
  }

  /// إضافة تصنيف. يُرجع `null` عند النجاح أو رسالة خطأ عربية.
  Future<String?> insertCategory({
    required String name,
    int? parentId,
    String? description,
  }) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return 'اسم التصنيف مطلوب';
    final db = await _db;
    final clash = await db.query(
      'categories',
      columns: ['id'],
      where: 'name = ? AND isActive = 1',
      whereArgs: [trimmed],
      limit: 1,
    );
    if (clash.isNotEmpty) return 'هذا الاسم مستخدم مسبقاً';
    String? parentGlobalId;
    if (parentId != null) {
      final p = await db.query(
        'categories',
        columns: ['id', 'global_id'],
        where: 'id = ? AND isActive = 1',
        whereArgs: [parentId],
        limit: 1,
      );
      if (p.isEmpty) return 'التصنيف الرئيسي غير صالح';
      parentGlobalId = p.first['global_id'] as String?;
    }
    final now = DateTime.now().toIso8601String();
    String? desc;
    if (description != null && description.trim().isNotEmpty) {
      desc = description.trim();
    }
    
    final gid = const Uuid().v4();
    final row = {
      'tenantId': _tenant.activeTenantId,
      'name': trimmed,
      'code': 'CAT-${DateTime.now().millisecondsSinceEpoch}',
      'parentId': parentId,
      'description': desc,
      'createdAt': now,
      'global_id': gid,
      'updatedAt': now,
      'parent_global_id': parentGlobalId,
    };
    
    await db.transaction((txn) async {
      await txn.insert('categories', row);
      await SyncQueueService.instance.enqueueMutation(
        txn,
        entityType: 'category',
        operation: 'INSERT',
        globalId: gid,
        payload: row,
      );
    });
    CloudSyncService.instance.scheduleSyncSoon();
    return null;
  }


  /// حذف تصنيف بعد التحقق من الفروع والمنتجات.
  Future<String?> deleteCategory(int id) async {
    final db = await _db;
    final kids = await db.query(
      'categories',
      columns: ['id'],
      where: 'parentId = ? AND isActive = 1',
      whereArgs: [id],
      limit: 1,
    );
    if (kids.isNotEmpty) {
      return 'لا يمكن الحذف: يوجد تصنيفات فرعية';
    }
    final prods = await db.query(
      'products',
      columns: ['id'],
      where: 'categoryId = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (prods.isNotEmpty) {
      return 'لا يمكن الحذف: التصنيف مرتبط بمنتجات';
    }
    await db.transaction((txn) async {
      final cRow = await txn.query('categories', columns: ['global_id'], where: 'id = ?', whereArgs: [id], limit: 1);
      if (cRow.isEmpty) return;
      final gid = cRow.first['global_id'] as String?;
      
      await txn.delete('categories', where: 'id = ?', whereArgs: [id]);
      
      if (gid != null) {
        await SyncQueueService.instance.enqueueMutation(
          txn,
          entityType: 'category',
          operation: 'DELETE',
          globalId: gid,
          payload: {},
        );
      }
    });
    CloudSyncService.instance.scheduleSyncSoon();
    return null;
  }


  /// علامات تجارية نشطة (لإدارة القائمة).
  Future<List<Map<String, dynamic>>> listBrandsForSettings() async {
    final db = await _db;
    return db.query(
      'brands',
      columns: ['id', 'name', 'code', 'createdAt'],
      where: 'isActive = 1',
      orderBy: 'name COLLATE NOCASE ASC',
    );
  }

  /// إضافة ماركة جديدة. يُرجع `null` عند النجاح أو رسالة خطأ عربية.
  Future<String?> insertBrandByName(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return 'اسم الماركة مطلوب';
    final db = await _db;
    final clash = await db.query(
      'brands',
      columns: ['id'],
      where: 'name = ? AND isActive = 1',
      whereArgs: [trimmed],
      limit: 1,
    );
    if (clash.isNotEmpty) return 'هذه الماركة موجودة مسبقاً';
    final now = DateTime.now().toIso8601String();
    final gid = const Uuid().v4();
    final row = {
      'name': trimmed,
      'code': 'BR-${DateTime.now().millisecondsSinceEpoch}',
      'createdAt': now,
      'global_id': gid,
      'updatedAt': now,
    };
    
    await db.transaction((txn) async {
      await txn.insert('brands', row);
      await SyncQueueService.instance.enqueueMutation(
        txn,
        entityType: 'brand',
        operation: 'INSERT',
        globalId: gid,
        payload: row,
      );
    });
    
    CloudSyncService.instance.scheduleSyncSoon();
    return null;
  }


  /// حذف ماركة (المنتجات المرتبطة تُفرّغ brandId تلقائياً).
  Future<String?> deleteBrand(int id) async {
    final db = await _db;
    await db.transaction((txn) async {
      final bRow = await txn.query('brands', columns: ['global_id'], where: 'id = ?', whereArgs: [id], limit: 1);
      if (bRow.isEmpty) return;
      final gid = bRow.first['global_id'] as String?;
      
      await txn.delete('brands', where: 'id = ?', whereArgs: [id]);
      
      if (gid != null) {
        await SyncQueueService.instance.enqueueMutation(
          txn,
          entityType: 'brand',
          operation: 'DELETE',
          globalId: gid,
          payload: {},
        );
      }
    });
    CloudSyncService.instance.scheduleSyncSoon();
    return null;
  }


  Future<List<Map<String, dynamic>>> getProducts() async {
    final db = await _db;
    final rows = await db.rawQuery('''
      SELECT
        p.id,
        p.name,
        p.barcode,
        p.productCode,
        IFNULL(p.isService, 0) AS isService,
        p.serviceKind AS serviceKind,
        p.sellPrice AS sell,
        p.buyPrice AS buy,
        p.qty,
        p.status,
        c.name AS categoryName,
        b.name AS brandName
      FROM products p
      LEFT JOIN categories c ON c.id = p.categoryId
      LEFT JOIN brands b ON b.id = p.brandId
      WHERE p.isActive = 1
      ORDER BY p.id DESC
    ''');
    return rows;
  }

  /// استعلام صفحات للمنتجات لإدارة المخزون (بدون تحميل كل الجدول).
  ///
  /// - [statusArabic]: "الكل" | "نشط" | "مخزون منخفض" | "نفذ من المخزون" | "معطّل"
  ///   (يتوافق مع القيم السابقة: "في المخزون" → نشط تقريباً، "منخفض" → مخزون منخفض)
  /// - [sortByArabic]: "الاسم" | "السعر" | "الكمية" | "تاريخ الإضافة"
  Future<List<Map<String, dynamic>>> queryProductsPage({
    required String keyword,
    required String barcode,
    required String productCode,
    required String categoryName,
    required String brandName,
    required String statusArabic,
    required String sortByArabic,
    required bool sortAscending,
    int? priceMinIqd,
    int? priceMaxIqd,
    required int limit,
    required int offset,
  }) async {
    final db = await _db;
    final tid = _tenant.activeTenantId;
    final where = <String>['p.tenantId = ?'];
    final args = <Object?>[tid];

    // الرصيد = المحل + المخزن (خطة المخزون، ع-13): صنف في المخزن ليس «نفد».
    const effQtyExpr = '(COALESCE(v.sumQty, p.qty) + IFNULL(p.store_qty, 0))';

    void addStatusAndActive() {
      switch (statusArabic) {
        case 'معطّل':
          where.add('p.isActive = 0');
          return;
        default:
          where.add('p.isActive = 1');
      }
      switch (statusArabic) {
        case 'نشط':
        case 'في المخزون':
          where.add("($effQtyExpr > 0 AND p.status = 'instock')");
          break;
        case 'مخزون منخفض':
        case 'منخفض':
          where.add("p.status = 'low'");
          break;
        case 'نفذ من المخزون':
          where.add('$effQtyExpr <= 0');
          break;
        case 'الكل':
        case 'معطّل':
          break;
      }
    }

    addStatusAndActive();
    // عائلة زيت/هيدروليك: المخزون والأسعار على أصناف اللزوجات فقط.
    where.add('IFNULL(p.variantKind, 0) NOT IN (2, 3)');

    final kwRaw = keyword.trim();
    final kw = kwRaw.toLowerCase();
    if (kw.isNotEmpty) {
      final safe = kwRaw.replaceAll('%', '').replaceAll('_', '');
      if (safe.isNotEmpty) {
        final like = '%$kw%';
        final likeRaw = '%$safe%';
        where.add('''
(
  LOWER(p.name) LIKE ? COLLATE NOCASE
  OR IFNULL(p.barcode, '') LIKE ?
  OR LOWER(IFNULL(p.productCode, '')) LIKE ? COLLATE NOCASE
  OR CAST(p.id AS TEXT) LIKE ?
)
''');
        args.addAll([like, likeRaw, like, '%$safe%']);
      }
    }

    final bc = barcode.trim();
    if (bc.isNotEmpty) {
      where.add('IFNULL(p.barcode, \'\') LIKE ?');
      args.add('%$bc%');
    }
    final pc = productCode.trim();
    if (pc.isNotEmpty) {
      where.add('LOWER(IFNULL(p.productCode, \'\')) LIKE ? COLLATE NOCASE');
      args.add('%${pc.toLowerCase()}%');
    }

    final cat = categoryName.trim();
    if (cat.isNotEmpty && cat != 'جميع التصنيفات') {
      where.add('IFNULL(TRIM(c.name), \'\') = ?');
      args.add(cat);
    }
    final br = brandName.trim();
    if (br.isNotEmpty && br != 'جميع الماركات') {
      where.add('IFNULL(TRIM(b.name), \'\') = ?');
      args.add(br);
    }

    if (priceMinIqd != null && priceMinIqd > 0) {
      where.add('p.sellPrice >= ?');
      args.add(priceMinIqd.toDouble());
    }
    if (priceMaxIqd != null && priceMaxIqd > 0) {
      where.add('p.sellPrice <= ?');
      args.add(priceMaxIqd.toDouble());
    }

    final asc = sortAscending ? 'ASC' : 'DESC';
    final orderBy = switch (sortByArabic) {
      'السعر' => 'p.sellPrice $asc, p.id DESC',
      'الكمية' => '$effQtyExpr $asc, p.id DESC',
      'تاريخ الإضافة' => 'p.createdAt $asc, p.id DESC',
      _ => 'p.name COLLATE NOCASE $asc, p.id DESC',
    };

    final whereSql = 'WHERE ${where.join(' AND ')}';
    return db.rawQuery('''
      SELECT
        p.id,
        p.name,
        p.barcode,
        p.productCode,
        IFNULL(p.isService, 0) AS isService,
        p.serviceKind AS serviceKind,
        IFNULL(p.trackInventory, 1) AS trackInventory,
        p.sellPrice AS sell,
        p.buyPrice AS buy,
        $effQtyExpr AS qty,
        IFNULL(p.store_qty, 0) AS storeQty,
        IFNULL(p.stockBaseKind, 0) AS stockBaseKind,
        p.status,
        p.isActive AS isActive,
        p.lowStockThreshold AS lowStockThreshold,
        IFNULL(p.isPinned, 0) AS isPinned,
        p.imagePath AS imagePath,
        p.imageUrl AS imageUrl,
        c.name AS categoryName,
        b.name AS brandName
      FROM products p
      LEFT JOIN (
        SELECT productId, SUM(quantity) AS sumQty
        FROM product_variants
        WHERE tenantId = ? AND deleted_at IS NULL
        GROUP BY productId
      ) v ON v.productId = p.id
      LEFT JOIN categories c ON c.id = p.categoryId
      LEFT JOIN brands b ON b.id = p.brandId
      $whereSql
      ORDER BY $orderBy
      LIMIT ? OFFSET ?
    ''', [tid, ...args, limit, offset]);
  }

  /// عدد المنتجات المطابقة لنفس شروط [queryProductsPage] (بدون LIMIT/OFFSET).
  Future<int> countInventoryProducts({
    required String keyword,
    required String barcode,
    required String productCode,
    required String categoryName,
    required String brandName,
    required String statusArabic,
    int? priceMinIqd,
    int? priceMaxIqd,
  }) async {
    final db = await _db;
    final tid = _tenant.activeTenantId;
    final where = <String>['p.tenantId = ?'];
    final args = <Object?>[tid];

    // الرصيد = المحل + المخزن (خطة المخزون، ع-13): صنف في المخزن ليس «نفد».
    const effQtyExpr = '(COALESCE(v.sumQty, p.qty) + IFNULL(p.store_qty, 0))';

    void addStatusAndActive() {
      switch (statusArabic) {
        case 'معطّل':
          where.add('p.isActive = 0');
          return;
        default:
          where.add('p.isActive = 1');
      }
      switch (statusArabic) {
        case 'نشط':
        case 'في المخزون':
          where.add("($effQtyExpr > 0 AND p.status = 'instock')");
          break;
        case 'مخزون منخفض':
        case 'منخفض':
          where.add("p.status = 'low'");
          break;
        case 'نفذ من المخزون':
          where.add('$effQtyExpr <= 0');
          break;
        case 'الكل':
        case 'معطّل':
          break;
      }
    }

    addStatusAndActive();
    // عائلة زيت/هيدروليك: المخزون والأسعار على أصناف اللزوجات فقط.
    where.add('IFNULL(p.variantKind, 0) NOT IN (2, 3)');

    final kwRaw = keyword.trim();
    final kw = kwRaw.toLowerCase();
    if (kw.isNotEmpty) {
      final safe = kwRaw.replaceAll('%', '').replaceAll('_', '');
      if (safe.isNotEmpty) {
        final like = '%$kw%';
        final likeRaw = '%$safe%';
        where.add('''
(
  LOWER(p.name) LIKE ? COLLATE NOCASE
  OR IFNULL(p.barcode, '') LIKE ?
  OR LOWER(IFNULL(p.productCode, '')) LIKE ? COLLATE NOCASE
  OR CAST(p.id AS TEXT) LIKE ?
)
''');
        args.addAll([like, likeRaw, like, '%$safe%']);
      }
    }

    final bc = barcode.trim();
    if (bc.isNotEmpty) {
      where.add('IFNULL(p.barcode, \'\') LIKE ?');
      args.add('%$bc%');
    }
    final pc = productCode.trim();
    if (pc.isNotEmpty) {
      where.add('LOWER(IFNULL(p.productCode, \'\')) LIKE ? COLLATE NOCASE');
      args.add('%${pc.toLowerCase()}%');
    }

    final cat = categoryName.trim();
    if (cat.isNotEmpty && cat != 'جميع التصنيفات') {
      where.add('IFNULL(TRIM(c.name), \'\') = ?');
      args.add(cat);
    }
    final br = brandName.trim();
    if (br.isNotEmpty && br != 'جميع الماركات') {
      where.add('IFNULL(TRIM(b.name), \'\') = ?');
      args.add(br);
    }

    if (priceMinIqd != null && priceMinIqd > 0) {
      where.add('p.sellPrice >= ?');
      args.add(priceMinIqd.toDouble());
    }
    if (priceMaxIqd != null && priceMaxIqd > 0) {
      where.add('p.sellPrice <= ?');
      args.add(priceMaxIqd.toDouble());
    }

    final whereSql = 'WHERE ${where.join(' AND ')}';
    final rows = await db.rawQuery(
      '''
      SELECT COUNT(*) AS c
      FROM products p
      LEFT JOIN (
        SELECT productId, SUM(quantity) AS sumQty
        FROM product_variants
        WHERE tenantId = ? AND deleted_at IS NULL
        GROUP BY productId
      ) v ON v.productId = p.id
      LEFT JOIN categories c ON c.id = p.categoryId
      LEFT JOIN brands b ON b.id = p.brandId
      $whereSql
      ''',
      [tid, ...args],
    );
    final v = rows.isEmpty ? null : rows.first['c'];
    return (v as num?)?.toInt() ?? 0;
  }

  /// إجمالي المنتجات النشطة (للمقارنة «من أصل X»).
  Future<int> countActiveProductsForTenant() async {
    final db = await _db;
    final tid = _tenant.activeTenantId;
    final rows = await db.rawQuery(
      '''
      SELECT COUNT(*) AS c
      FROM products p
      WHERE p.tenantId = ? AND p.isActive = 1
        AND ${ProductVariantKind.sqlNotFluidFamilyParentOf('p.variantKind')}
      ''',
      [tid],
    );
    final v = rows.isEmpty ? null : rows.first['c'];
    return (v as num?)?.toInt() ?? 0;
  }

  /// إعادة تفعيل منتج كان معطّلاً حذفاً منطقياً.
  Future<void> activateProduct(int productId) async {
    final db = await _db;
    await db.transaction((txn) async {
      await txn.update(
        'products',
        {
          'isActive': 1,
          'updatedAt': DateTime.now().toIso8601String(),
        },
        where: 'id = ?',
        whereArgs: [productId],
      );
      await _enqueueProductMutation(txn, productId, 'UPDATE');
      await _syncFluidParentActive(txn, productId);
    });
    CloudSyncService.instance.scheduleSyncSoon();
  }

  /// أب عائلة الزيت/الهيدروليك نشط ما دامت فيه لزوجة نشطة: حذف آخر لزوجة
  /// يعطّله (وإلا بقي أباً فارغاً مخفياً لا يُحذف من أي شاشة)، وإرجاع لزوجة
  /// يعيده. يُزامَن كأي تعديل على المنتج.
  Future<void> _syncFluidParentActive(DatabaseExecutor txn, int childId) async {
    final child = await txn.query(
      'products',
      columns: ['parentProductId'],
      where: 'id = ?',
      whereArgs: [childId],
      limit: 1,
    );
    final parentId =
        child.isEmpty ? null : (child.first['parentProductId'] as num?)?.toInt();
    if (parentId == null || parentId <= 0) return;
    final parent = await txn.query(
      'products',
      columns: ['isActive', 'variantKind'],
      where: 'id = ?',
      whereArgs: [parentId],
      limit: 1,
    );
    if (parent.isEmpty) return;
    final kind = (parent.first['variantKind'] as num?)?.toInt() ?? 0;
    if (kind != ProductVariantKind.hydraulicFamily &&
        kind != ProductVariantKind.oilFamily) {
      return;
    }
    final alive = Sqflite.firstIntValue(
          await txn.rawQuery(
            'SELECT COUNT(*) FROM products '
            'WHERE parentProductId = ? AND IFNULL(isActive, 1) = 1',
            [parentId],
          ),
        ) ??
        0;
    final want = alive > 0 ? 1 : 0;
    final now = (parent.first['isActive'] as num?)?.toInt() ?? 1;
    if (now == want) return;
    await txn.update(
      'products',
      {'isActive': want, 'updatedAt': DateTime.now().toIso8601String()},
      where: 'id = ?',
      whereArgs: [parentId],
    );
    await _enqueueProductMutation(txn, parentId, 'UPDATE');
  }


  /// صفحات لشاشة «تحديث منتج موجود»: بحث موحّد (اسم / باركود / رمز / معرف) أو كل الأصناف عند فراغ النص.
  Future<List<Map<String, dynamic>>> queryProductsQuickEditPage({
    required String search,
    required int limit,
    required int offset,
  }) async {
    final db = await _db;
    final t = search.trim();
    final where = <String>[
      'p.isActive = 1',
      ProductVariantKind.sqlNotFluidFamilyParentOf('p.variantKind'),
    ];
    final args = <Object?>[];
    if (t.isNotEmpty) {
      final safe = t.replaceAll('%', '').replaceAll('_', '');
      if (safe.isEmpty) return [];
      final like = '%${safe.toLowerCase()}%';
      final likeRaw = '%$safe%';
      where.add('''
(
  LOWER(p.name) LIKE ? COLLATE NOCASE
  OR IFNULL(p.barcode, '') LIKE ?
  OR LOWER(IFNULL(p.productCode, '')) LIKE ? COLLATE NOCASE
  OR LOWER(IFNULL(p.supplierItemCode, '')) LIKE ? COLLATE NOCASE
  OR CAST(p.id AS TEXT) LIKE ?
)
''');
      args.addAll([like, likeRaw, like, like, '%$safe%']);
    }
    return db.rawQuery(
      '''
      SELECT
        p.id,
        p.name,
        p.barcode,
        p.productCode,
        p.sellPrice AS sell,
        p.buyPrice AS buy,
        p.minSellPrice AS minSell,
        p.qty,
        p.lowStockThreshold,
        p.trackInventory,
        p.stockBaseKind AS stockBaseKind,
        p.status,
        c.name AS categoryName
      FROM products p
      LEFT JOIN categories c ON c.id = p.categoryId
      WHERE ${where.join(' AND ')}
      ORDER BY p.name COLLATE NOCASE ASC, p.id DESC
      LIMIT ? OFFSET ?
''',
      [...args, limit, offset],
    );
  }

  /// صف واحد لشاشة التحديث السريع (مثلاً بعد مسح باركود).
  Future<Map<String, dynamic>?> getProductQuickEditRow(int productId) async {
    final db = await _db;
    final rows = await db.rawQuery(
      '''
      SELECT
        p.id,
        p.name,
        p.barcode,
        p.productCode,
        p.sellPrice AS sell,
        p.buyPrice AS buy,
        p.minSellPrice AS minSell,
        p.qty,
        p.lowStockThreshold,
        p.trackInventory,
        p.stockBaseKind AS stockBaseKind,
        p.status,
        c.name AS categoryName
      FROM products p
      LEFT JOIN categories c ON c.id = p.categoryId
      WHERE p.isActive = 1 AND p.id = ?
      LIMIT 1
      ''',
      [productId],
    );
    if (rows.isEmpty) return null;
    return rows.first;
  }

  /// شبكة البيع: أعمدة العرض فقط، بدون استعلام الوحدة المتداخل.
  Future<List<Map<String, dynamic>>> listSaleGridProducts({
    int limit = 240,
  }) async {
    final db = await _db;
    final tid = _tenant.activeTenantId;
    return db.rawQuery(
      '''
      SELECT
        p.id,
        p.name,
        p.barcode,
        p.productCode,
        p.sellPrice AS sell,
        p.minSellPrice AS minSell,
        p.buyPrice AS buy,
        p.qty,
        p.trackInventory,
        p.allowNegativeStock,
        p.stockBaseKind AS stockBaseKind,
        IFNULL(p.isPinned, 0) AS isPinned,
        p.imagePath,
        IFNULL(p.isService, 0) AS isService,
        p.status
      FROM products p
      WHERE p.tenantId = ? AND p.isActive = 1
      ORDER BY p.name COLLATE NOCASE ASC
      LIMIT ?
      ''',
      [tid, limit],
    );
  }

  /// بحث شبكة البيع — نفس أعمدة [listSaleGridProducts].
  Future<List<Map<String, dynamic>>> searchSaleGridProducts(
    String query, {
    int limit = 120,
  }) async {
    final q = query.trim();
    if (q.isEmpty) return listSaleGridProducts(limit: limit);
    final tokens = saleGridSearchTokens(q);
    if (tokens.isEmpty) return [];
    final db = await _db;
    final tid = _tenant.activeTenantId;
    final where = StringBuffer(
      '''
      p.tenantId = ?
        AND p.isActive = 1
      ''',
    );
    final args = <Object?>[tid];
    for (final token in tokens) {
      final like = saleGridLikeContains(token);
      where.write('''
        AND (
          p.name LIKE ? ESCAPE '\\' COLLATE NOCASE
          OR IFNULL(p.barcode, '') LIKE ? ESCAPE '\\'
          OR IFNULL(p.productCode, '') LIKE ? ESCAPE '\\' COLLATE NOCASE
        )
      ''');
      args.addAll([like, like, like]);
    }
    final whole = tokens.join(' ');
    args.addAll([whole, whole, saleGridLikeContains(tokens.first), limit]);
    return db.rawQuery(
      '''
      SELECT
        p.id,
        p.name,
        p.barcode,
        p.productCode,
        p.sellPrice AS sell,
        p.minSellPrice AS minSell,
        p.buyPrice AS buy,
        p.qty,
        p.trackInventory,
        p.allowNegativeStock,
        p.stockBaseKind AS stockBaseKind,
        IFNULL(p.isPinned, 0) AS isPinned,
        p.imagePath,
        IFNULL(p.isService, 0) AS isService,
        p.status
      FROM products p
      WHERE $where
      ORDER BY
        CASE
          WHEN p.barcode = ? OR p.productCode = ? COLLATE NOCASE THEN 0
          WHEN p.name LIKE ? ESCAPE '\\' COLLATE NOCASE THEN 1
          ELSE 2
        END,
        p.name COLLATE NOCASE ASC
      LIMIT ?
      ''',
      args,
    );
  }

  /// قائمة أصناف نشطة للوحة الجانبية على الشاشات العريضة (بدون فلتر نصّي).
  Future<List<Map<String, dynamic>>> listActiveProductsForQuickPick({
    int limit = 500,
  }) async {
    final db = await _db;
    return db.rawQuery(
      '''
      SELECT
        p.id,
        p.name,
        p.barcode,
        p.productCode,
        p.sellPrice AS sell,
        p.minSellPrice AS minSell,
        p.buyPrice AS buy,
        p.qty,
        p.trackInventory,
        p.allowNegativeStock,
        p.stockBaseKind AS stockBaseKind,
        IFNULL(p.isPinned, 0) AS isPinned,
        p.pinnedAt AS pinnedAt,
        p.categoryId,
        p.brandId,
        p.imagePath,
        dv.id AS defaultVariantId,
        dv.factorToBase AS defaultUnitFactor,
        TRIM(
          CASE
            WHEN IFNULL(TRIM(dv.unitSymbol), '') = '' THEN dv.unitName
            ELSE dv.unitName || ' (' || dv.unitSymbol || ')'
          END
        ) AS defaultUnitLabel,
        IFNULL(p.isService, 0) AS isService,
        p.serviceKind AS serviceKind,
        p.status
      FROM products p
      LEFT JOIN product_unit_variants dv
        ON dv.id = (
          SELECT v.id
          FROM product_unit_variants v
          WHERE v.productId = p.id
            AND v.isActive = 1
          ORDER BY v.isDefault DESC, v.id ASC
          LIMIT 1
        )
      WHERE p.isActive = 1
      ORDER BY p.name COLLATE NOCASE ASC
      LIMIT ?
      ''',
      [limit],
    );
  }

  /// المنتجات المثبّتة للقائمة الجانبية في البيع (بنفس أعمدة quick pick).
  Future<List<Map<String, dynamic>>> listPinnedProductsForQuickPick({
    int limit = 200,
  }) async {
    final db = await _db;
    return db.rawQuery(
      '''
      SELECT
        p.id,
        p.name,
        p.barcode,
        p.productCode,
        p.sellPrice AS sell,
        p.minSellPrice AS minSell,
        p.buyPrice AS buy,
        p.qty,
        p.trackInventory,
        p.allowNegativeStock,
        p.stockBaseKind AS stockBaseKind,
        IFNULL(p.isPinned, 0) AS isPinned,
        p.pinnedAt AS pinnedAt,
        p.categoryId,
        p.brandId,
        p.imagePath,
        dv.id AS defaultVariantId,
        dv.factorToBase AS defaultUnitFactor,
        TRIM(
          CASE
            WHEN IFNULL(TRIM(dv.unitSymbol), '') = '' THEN dv.unitName
            ELSE dv.unitName || ' (' || dv.unitSymbol || ')'
          END
        ) AS defaultUnitLabel,
        IFNULL(p.isService, 0) AS isService,
        p.serviceKind AS serviceKind,
        p.status
      FROM products p
      LEFT JOIN product_unit_variants dv
        ON dv.id = (
          SELECT v.id
          FROM product_unit_variants v
          WHERE v.productId = p.id
            AND v.isActive = 1
          ORDER BY v.isDefault DESC, v.id ASC
          LIMIT 1
        )
      WHERE p.isActive = 1
        AND IFNULL(p.isPinned, 0) = 1
      ORDER BY IFNULL(p.pinnedAt, 0) DESC, p.name COLLATE NOCASE ASC
      LIMIT ?
      ''',
      [limit],
    );
  }

  /// بحث سريع بالاسم أو الباركود أو رمز المنتج (للشريط العلوي).
  Future<List<Map<String, dynamic>>> searchProducts(String query,
      {int limit = 25}) async {
    final q = query.trim();
    if (q.isEmpty) return [];
    final safe = q.replaceAll('%', '').replaceAll('_', '');
    if (safe.isEmpty) return [];
    final like = '%$safe%';
    final db = await _db;
    return db.rawQuery(
      '''
      SELECT
        p.id,
        p.name,
        p.barcode,
        p.productCode,
        p.sellPrice AS sell,
        p.minSellPrice AS minSell,
        p.buyPrice AS buy,
        p.qty,
        p.trackInventory,
        p.allowNegativeStock,
        p.stockBaseKind AS stockBaseKind,
        IFNULL(p.isPinned, 0) AS isPinned,
        p.pinnedAt AS pinnedAt,
        p.categoryId,
        p.brandId,
        p.imagePath,
        dv.id AS defaultVariantId,
        dv.factorToBase AS defaultUnitFactor,
        TRIM(
          CASE
            WHEN IFNULL(TRIM(dv.unitSymbol), '') = '' THEN dv.unitName
            ELSE dv.unitName || ' (' || dv.unitSymbol || ')'
          END
        ) AS defaultUnitLabel,
        IFNULL(p.isService, 0) AS isService,
        p.serviceKind AS serviceKind,
        p.status
      FROM products p
      LEFT JOIN product_unit_variants dv
        ON dv.id = (
          SELECT v.id
          FROM product_unit_variants v
          WHERE v.productId = p.id
            AND v.isActive = 1
          ORDER BY v.isDefault DESC, v.id ASC
          LIMIT 1
        )
      WHERE p.isActive = 1
        AND (
          p.name LIKE ? COLLATE NOCASE
          OR IFNULL(p.barcode, '') LIKE ?
          OR IFNULL(p.productCode, '') LIKE ? COLLATE NOCASE
          OR IFNULL(p.supplierItemCode, '') LIKE ? COLLATE NOCASE
        )
      ORDER BY p.name COLLATE NOCASE ASC
      LIMIT ?
      ''',
      [like, like, like, like, limit],
    );
  }

  /// Returns category id, creating a row if the name is new (respects UNIQUE name).
  Future<int> getOrCreateCategoryId(String name) async {
    final trimmed = name.trim();
    final db = await _db;
    final existing = await db.query(
      'categories',
      columns: ['id'],
      where: 'name = ?',
      whereArgs: [trimmed],
      limit: 1,
    );
    if (existing.isNotEmpty) return existing.first['id'] as int;
    // جديد: بمعرّف عام وحساب ويُزامن، كما في الاستيراد (كان يُدخل بلا global_id).
    final created = await getOrCreateCategoryForImport(
      trimmed,
      tenantId: _tenant.activeTenantId,
    );
    if (created.created) CloudSyncService.instance.scheduleSyncSoon();
    return created.id!;
  }

  /// Returns brand id, creating a row if the name is new.
  Future<int> getOrCreateBrandId(String name) async {
    final trimmed = name.trim();
    final db = await _db;
    final existing = await db.query(
      'brands',
      columns: ['id'],
      where: 'name = ?',
      whereArgs: [trimmed],
      limit: 1,
    );
    if (existing.isNotEmpty) return existing.first['id'] as int;
    // بمعرّف عام ويُزامن كما في [insertBrand] (كان يُدخل بلا global_id).
    final now = DateTime.now().toIso8601String();
    final gid = const Uuid().v4();
    final row = <String, Object?>{
      'name': trimmed,
      'code': 'BR-${DateTime.now().millisecondsSinceEpoch}',
      'createdAt': now,
      'global_id': gid,
      'updatedAt': now,
    };
    late int id;
    await db.transaction((txn) async {
      id = await txn.insert('brands', row);
      await SyncQueueService.instance.enqueueMutation(
        txn,
        entityType: 'brand',
        operation: 'INSERT',
        globalId: gid,
        payload: row,
      );
    });
    CloudSyncService.instance.scheduleSyncSoon();
    return id;
  }

  /// تلميح واجهة: رموز المنتج تُولَّد تلقائياً (ليست `MAX(id)+1`) — `N{tenantId}-…` فريد.
  String defaultProductCodeDisplayHint() {
    final t = _tenant.activeTenantId.clamp(1, 999999999);
    return 'N$t-…';
  }

  /// @nodoc — للتوافق المؤقت مع شاشات قديمة تعتمد رقماً تقديرياً.
  Future<int> peekNextSkuNumber() async {
    final v = DateTime.now().microsecondsSinceEpoch % 1000000000;
    return v.toInt();
  }

  Future<List<String>> listCategoryNames() async {
    final db = await _db;
    final rows = await db.query('categories',
        columns: ['name'],
        where: 'isActive = 1',
        orderBy: 'name');
    return rows.map((e) => e['name'] as String).toList();
  }

  Future<List<String>> listBrandNames() async {
    final db = await _db;
    final rows = await db.query('brands',
        columns: ['name'],
        where: 'isActive = 1',
        orderBy: 'name');
    return rows.map((e) => e['name'] as String).toList();
  }

  Future<List<Map<String, dynamic>>> listWarehouses() async {
    final db = await _db;
    return db.query('warehouses',
        columns: ['id', 'name'],
        where: 'isActive = 1',
        orderBy: 'isDefault DESC, name');
  }

  /// قوائم أسعار نشطة (إعدادات افتراضية، إلخ).
  Future<List<Map<String, dynamic>>> listPriceListsForSettings() async {
    final db = await _db;
    return db.query(
      'price_lists',
      where: 'isActive = 1',
      orderBy: 'isDefault DESC, name COLLATE NOCASE ASC',
    );
  }

  Future<List<String>> listDistinctSupplierNames() async {
    final db = await _db;
    final rows = await db.rawQuery('''
      SELECT DISTINCT supplierName AS n FROM products
      WHERE supplierName IS NOT NULL AND TRIM(supplierName) != ''
      ORDER BY supplierName
    ''');
    return rows
        .map((e) => (e['n'] as String?)?.trim())
        .whereType<String>()
        .where((s) => s.isNotEmpty)
        .toList();
  }

  Future<List<Map<String, dynamic>>> listUnitTemplatesForSettings() async {
    final db = await _db;
    return db.query('unit_templates', orderBy: 'name COLLATE NOCASE ASC');
  }

  Future<Map<String, dynamic>?> getUnitTemplateById(int id) async {
    final db = await _db;
    final rows = await db.query(
      'unit_templates',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return rows.first;
  }

  Future<List<Map<String, dynamic>>> listUnitTemplateConversions(int templateId) async {
    final db = await _db;
    return db.query(
      'unit_template_conversions',
      where: 'templateId = ?',
      whereArgs: [templateId],
      orderBy: 'sortOrder ASC',
    );
  }

  Future<String?> insertUnitTemplate({
    required String name,
    required String baseUnitName,
    required String baseUnitSymbol,
    required bool isActive,
    required List<Map<String, dynamic>> conversions,
  }) async {
    final n = name.trim();
    final bn = baseUnitName.trim();
    final bs = baseUnitSymbol.trim();
    if (n.isEmpty) return 'اسم القالب مطلوب';
    if (bn.isEmpty) return 'اسم الوحدة الأساسية مطلوب';
    if (bs.isEmpty) return 'تمييز الوحدة الأساسية مطلوب';
    for (var i = 0; i < conversions.length; i++) {
      final c = conversions[i];
      final un = (c['unitName'] as String?)?.trim() ?? '';
      final sym = (c['unitSymbol'] as String?)?.trim() ?? '';
      final f = (c['factorToBase'] as num?)?.toDouble() ?? 0;
      if (un.isEmpty || sym.isEmpty) {
        return 'أكمل اسم التمييز لكل وحدة تحويل أو احذف الصف الفارغ';
      }
      if (f <= 0) {
        return 'معامل التحويل يجب أن يكون أكبر من صفر';
      }
    }
    final db = await _db;
    final now = DateTime.now().toIso8601String();
    await db.transaction((txn) async {
      final tid = await txn.insert('unit_templates', {
        'name': n,
        'baseUnitName': bn,
        'baseUnitSymbol': bs,
        'isActive': isActive ? 1 : 0,
        'createdAt': now,
      });
      for (var i = 0; i < conversions.length; i++) {
        final c = conversions[i];
        await txn.insert('unit_template_conversions', {
          'templateId': tid,
          'sortOrder': i,
          'unitName': (c['unitName'] as String).trim(),
          'unitSymbol': (c['unitSymbol'] as String).trim(),
          'factorToBase': (c['factorToBase'] as num).toDouble(),
        });
      }
    });
    return null;
  }

  Future<String?> updateUnitTemplate({
    required int id,
    required String name,
    required String baseUnitName,
    required String baseUnitSymbol,
    required bool isActive,
    required List<Map<String, dynamic>> conversions,
  }) async {
    final n = name.trim();
    final bn = baseUnitName.trim();
    final bs = baseUnitSymbol.trim();
    if (n.isEmpty) return 'اسم القالب مطلوب';
    if (bn.isEmpty) return 'اسم الوحدة الأساسية مطلوب';
    if (bs.isEmpty) return 'تمييز الوحدة الأساسية مطلوب';
    for (final c in conversions) {
      final un = (c['unitName'] as String?)?.trim() ?? '';
      final sym = (c['unitSymbol'] as String?)?.trim() ?? '';
      final f = (c['factorToBase'] as num?)?.toDouble() ?? 0;
      if (un.isEmpty || sym.isEmpty) {
        return 'أكمل اسم التمييز لكل وحدة تحويل أو احذف الصف الفارغ';
      }
      if (f <= 0) {
        return 'معامل التحويل يجب أن يكون أكبر من صفر';
      }
    }
    final db = await _db;
    await db.transaction((txn) async {
      await txn.update(
        'unit_templates',
        {
          'name': n,
          'baseUnitName': bn,
          'baseUnitSymbol': bs,
          'isActive': isActive ? 1 : 0,
        },
        where: 'id = ?',
        whereArgs: [id],
      );
      await txn.delete(
        'unit_template_conversions',
        where: 'templateId = ?',
        whereArgs: [id],
      );
      for (var i = 0; i < conversions.length; i++) {
        final c = conversions[i];
        await txn.insert('unit_template_conversions', {
          'templateId': id,
          'sortOrder': i,
          'unitName': (c['unitName'] as String).trim(),
          'unitSymbol': (c['unitSymbol'] as String).trim(),
          'factorToBase': (c['factorToBase'] as num).toDouble(),
        });
      }
    });
    return null;
  }

  Future<void> deleteUnitTemplate(int id) async {
    final db = await _db;
    await db.delete('unit_templates', where: 'id = ?', whereArgs: [id]);
  }

  /// معلومات مخزون وقواعد البيع (للتحقق من الكمية في شاشة البيع).
  Future<Map<String, dynamic>?> getProductById(int id) async {
    final db = await _db;
    final rows = await db.query(
      'products',
      columns: [
        'id',
        'name',
        'qty',
        'trackInventory',
        'allowNegativeStock',
        'sellPrice',
        'minSellPrice',
        'stockBaseKind',
      ],
      where: 'id = ? AND isActive = 1',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return rows.first;
  }

  /// تفاصيل المنتج لإظهارها في شاشة التفاصيل (إدارة المنتجات).
  Future<Map<String, dynamic>?> getProductDetailsById(int id) async {
    final db = await _db;
    final rows = await db.rawQuery(
      '''
      SELECT
        p.*,
        c.name AS categoryName,
        b.name AS brandName
      FROM products p
      LEFT JOIN categories c ON c.id = p.categoryId
      LEFT JOIN brands b ON b.id = p.brandId
      WHERE p.id = ? AND p.isActive = 1
      LIMIT 1
      ''',
      [id],
    );
    if (rows.isEmpty) return null;
    return rows.first;
  }

  Future<List<Map<String, dynamic>>> getWarehouseStockForProduct(
    int productId,
  ) async {
    final db = await _db;
    final rows = await db.rawQuery(
      '''
      SELECT w.id AS warehouseId, w.name AS warehouseName, s.qty AS qty
      FROM product_warehouse_stock s
      LEFT JOIN warehouses w ON w.id = s.warehouseId
      WHERE s.productId = ?
      ORDER BY w.name COLLATE NOCASE
      ''',
      [productId],
    );
    return rows;
  }

  Future<List<Map<String, dynamic>>> getRecentProductBatches(
    int productId, {
    int limit = 20,
  }) async {
    final db = await _db;
    final rows = await db.rawQuery(
      '''
      SELECT batchNumber, qty, unitCost, createdAt
      FROM product_batches
      WHERE productId = ?
      ORDER BY createdAt DESC, id DESC
      LIMIT ?
      ''',
      [productId, limit],
    );
    return rows;
  }

  Future<List<Map<String, dynamic>>> getRecentProductSales(
    int productId, {
    int limit = 20,
  }) async {
    final db = await _db;
    final rows = await db.rawQuery(
      '''
      SELECT inv.id AS invoiceId,
             inv.date AS date,
             ii.quantity AS qty,
             ii.total AS total,
             IFNULL(inv.isReturned, 0) AS isReturned
      FROM invoice_items ii
      INNER JOIN invoices inv ON inv.id = ii.invoiceId
      WHERE ii.productId = ?
      ORDER BY inv.date DESC, inv.id DESC
      LIMIT ?
      ''',
      [productId, limit],
    );
    return rows;
  }

  /// تثبيت/إزالة تثبيت منتج — يظهر في بطاقة لوحة التحكم للوصول السريع.
  Future<void> setProductPinned(int productId, bool pinned) async {
    final db = await _db;
    await db.update(
      'products',
      {
        'isPinned': pinned ? 1 : 0,
        'pinnedAt': pinned ? DateTime.now().millisecondsSinceEpoch : null,
        'updatedAt': DateTime.now().toIso8601String(),
      },
      where: 'id = ?',
      whereArgs: [productId],
    );
    CloudSyncService.instance.scheduleSyncSoon();
    pinnedVersion.value = pinnedVersion.value + 1;
  }

  /// المنتجات المثبّتة بترتيب آخر تثبيت (الأحدث أولاً).
  Future<List<Map<String, dynamic>>> getPinnedProducts() async {
    final db = await _db;
    // الملابس لا تستخدم products.qty؛ نعرض كمية “القطعة” بمجموع variants إن وجد.
    // لا نؤثر على باقي المنتجات (تبقى qty كما هي).
    final tid = _tenant.activeTenantId;
    return db.rawQuery(
      '''
      SELECT
        p.*,
        COALESCE(v.sumQty, p.qty) AS qty
      FROM products p
      LEFT JOIN (
        SELECT productId, SUM(quantity) AS sumQty
        FROM product_variants
        WHERE tenantId = ? AND deleted_at IS NULL
        GROUP BY productId
      ) v ON v.productId = p.id
      WHERE p.isPinned = 1 AND p.isActive = 1 AND p.tenantId = ?
      ORDER BY p.pinnedAt DESC
      ''',
      [tid, tid],
    );
  }

  /// تحديث سريع لحقول المنتج الأساسية (لشاشة التعديل السريعة).
  /// يغيّر الحد الأدنى وحده (اعتماد الحد المقترح، ق-13).
  Future<void> updateLowStockThreshold(int productId, double threshold) async {
    final db = await _db;
    await db.transaction((txn) async {
      await txn.update(
        'products',
        {
          'lowStockThreshold': threshold < 0 ? 0 : threshold,
          'updatedAt': DateTime.now().toIso8601String(),
        },
        where: 'id = ? AND isActive = 1',
        whereArgs: [productId],
      );
      await _enqueueProductMutation(txn, productId, 'UPDATE');
    });
    CloudSyncService.instance.scheduleSyncSoon();
  }

  /// يغيّر سعر البيع وحده (قائمة المشتريات): لا يمس الكمية ولا الكلفة.
  Future<void> updateSellPrice(int productId, double sellPrice) async {
    if (sellPrice <= 0) return;
    final db = await _db;
    final rows = await db.query(
      'products',
      columns: ['name', 'sellPrice', 'global_id'],
      where: 'id = ? AND isActive = 1',
      whereArgs: [productId],
      limit: 1,
    );
    if (rows.isEmpty) return;
    final oldSell = (rows.first['sellPrice'] as num?)?.toDouble() ?? 0;
    if ((oldSell - sellPrice).abs() < 0.0001) return;
    await db.transaction((txn) async {
      await txn.update(
        'products',
        {'sellPrice': sellPrice, 'updatedAt': DateTime.now().toIso8601String()},
        where: 'id = ?',
        whereArgs: [productId],
      );
      await _enqueueProductMutation(txn, productId, 'UPDATE');
    });
    CloudSyncService.instance.scheduleSyncSoon();
    final gid = rows.first['global_id'] as String?;
    if (gid != null) {
      MarketplaceSyncService.instance.syncPrice(gid, IqdMoney.toFils(sellPrice));
    }
    await BusinessAuditLogService.instance.record(
      eventType: 'price_change',
      entityType: 'product',
      entityId: '$productId',
      oldValueJson: jsonEncode({'name': rows.first['name'], 'sellPrice': oldSell}),
      newValueJson: jsonEncode({'name': rows.first['name'], 'sellPrice': sellPrice}),
      tenantId: _tenant.activeTenantId,
    );
  }

  Future<void> updateProductBasic({
    required int productId,
    required String name,
    String? barcode,
    required double buyPrice,
    required double sellPrice,
    required double minSellPrice,
    /// null = لا تُكتب الكمية (ع-4، ع-5): تتغير بـ«استلام بضاعة» أو الجرد.
    double? qty,
    required double lowStockThreshold,
    required bool trackInventory,
    int? stockBaseKind,
    /// `true` = تُكتب [markupPercent] كما هي (و`null` يمسح النسبة).
    bool writeMarkupPercent = false,
    double? markupPercent,
  }) async {
    final db = await _db;
    final oldRows = await db.query(
      'products',
      columns: ['name', 'sellPrice', 'buyPrice', 'minSellPrice', 'qty', 'global_id'],
      where: 'id = ? AND isActive = 1',
      whereArgs: [productId],
      limit: 1,
    );
    final oldRow = oldRows.isEmpty ? null : oldRows.first;

    final bc = barcode?.trim();
    if (bc != null && bc.isNotEmpty) {
      if (await isBarcodeTakenAnywhere(bc, excludeProductId: productId)) {
        throw StateError('duplicate_barcode');
      }
    }

    final effQty = qty ?? (oldRow?['qty'] as num?)?.toDouble() ?? 0.0;
    final status = effQty <= lowStockThreshold ? 'low' : 'instock';
    final patch = <String, Object?>{
      'name': name.trim(),
      'barcode': (bc != null && bc.isNotEmpty) ? bc : null,
      'buyPrice': buyPrice,
      'sellPrice': sellPrice,
      'minSellPrice': minSellPrice,
      if (qty != null) 'qty': trackInventory ? qty : 0.0,
      'lowStockThreshold': trackInventory ? lowStockThreshold : 0.0,
      'status': trackInventory ? status : 'instock',
      'trackInventory': trackInventory ? 1 : 0,
      'updatedAt': DateTime.now().toIso8601String(),
    };
    if (stockBaseKind != null) {
      patch['stockBaseKind'] =
          stockBaseKind == 3 ? 3 : stockBaseKind.clamp(0, 1);
    }
    if (writeMarkupPercent) patch['markupPercent'] = markupPercent;
    await db.transaction((txn) async {
      await txn.update(
        'products',
        patch,
        where: 'id = ? AND isActive = 1',
        whereArgs: [productId],
      );
      await _enqueueProductMutation(txn, productId, 'UPDATE');
    });
    CloudSyncService.instance.scheduleSyncSoon();

    if (oldRow != null) {
      final oldSell = (oldRow['sellPrice'] as num?)?.toDouble();
      final oldBuy = (oldRow['buyPrice'] as num?)?.toDouble();
      final oldQty = (oldRow['qty'] as num?)?.toDouble();
      final oldName = oldRow['name'] as String?;
      final globalId = oldRow['global_id'] as String?;

      if (globalId != null) {
        if (oldSell != sellPrice) {
          MarketplaceSyncService.instance.syncPrice(globalId, IqdMoney.toFils(sellPrice));
        }
        if (qty != null && oldQty != qty && trackInventory) {
          MarketplaceSyncService.instance.syncStock(globalId, qty.toInt());
        }
        if (oldName != name.trim()) {
          MarketplaceSyncService.instance.syncDetails(globalId, name: name.trim());
        }
      }

      if (oldSell != sellPrice || oldBuy != buyPrice) {
        await BusinessAuditLogService.instance.record(
          eventType: 'price_change',
          entityType: 'product',
          entityId: '$productId',
          oldValueJson: jsonEncode({
            'name': oldRow['name'],
            'sellPrice': oldSell,
            'buyPrice': oldBuy,
          }),
          newValueJson: jsonEncode({
            'name': name.trim(),
            'sellPrice': sellPrice,
            'buyPrice': buyPrice,
          }),
          tenantId: _tenant.activeTenantId,
        );
        OwnerCommandCenterRefreshBridge.instance.invalidateSections([
          OwnerSectionIds.inventoryValue,
          OwnerSectionIds.inventoryShortages,
        ]);
      }
    }
  }


  /// حذف منطقي: تعطيل المنتج بدل حذفه لتفادي كسر روابط الفواتير.
  /// ما يحتاجه تأكيد الحذف الجماعي: كم منها فيه مخزون (المحل + المخزن)
  /// وقيمته بسعر الشراء، وعائلات الزيت/الهيدروليك التي ستختفي لأن كل
  /// لزوجاتها النشطة ضمن المحدد.
  Future<BulkDeleteImpact> bulkDeleteImpact(List<int> productIds) async {
    final ids = productIds.where((e) => e > 0).toSet().toList();
    final db = await _db;
    final tid = _tenant.activeTenantId;
    final withStock = <int>[];
    var value = 0.0;
    final parents = <int, int>{};
    for (var i = 0; i < ids.length; i += 500) {
      final chunk = ids.sublist(i, i + 500 > ids.length ? ids.length : i + 500);
      final marks = List.filled(chunk.length, '?').join(',');
      final rows = await db.rawQuery('''
        SELECT p.id, IFNULL(p.trackInventory, 1) AS track,
          COALESCE(v.sumQty, p.qty, 0) + IFNULL(p.store_qty, 0) AS q,
          IFNULL(p.buyPrice, 0) AS buy, IFNULL(p.parentProductId, 0) AS parent
        FROM products p
        LEFT JOIN (
          SELECT productId, SUM(quantity) AS sumQty FROM product_variants
          WHERE deleted_at IS NULL AND productId IN ($marks)
          GROUP BY productId
        ) v ON v.productId = p.id
        WHERE p.tenantId = ? AND p.id IN ($marks)
      ''', [...chunk, tid, ...chunk]);
      for (final r in rows) {
        final q = (r['q'] as num?)?.toDouble() ?? 0;
        if ((r['track'] as num?)?.toInt() != 0 && q > 0) {
          withStock.add((r['id'] as num).toInt());
          value += q * ((r['buy'] as num?)?.toDouble() ?? 0);
        }
        final parent = (r['parent'] as num?)?.toInt() ?? 0;
        if (parent > 0) parents[parent] = (parents[parent] ?? 0) + 1;
      }
    }
    final families = <String>[];
    final stockSet = withStock.toSet();
    // كل العائلات باستعلام واحد بدل استعلام لكل عائلة.
    final pids = parents.keys.toList();
    for (var i = 0; i < pids.length; i += 500) {
      final chunk = pids.sublist(i, i + 500 > pids.length ? pids.length : i + 500);
      final marks = List.filled(chunk.length, '?').join(',');
      final rows = await db.rawQuery('''
        SELECT p.id, p.name, COUNT(c.id) AS alive
        FROM products p
        LEFT JOIN products c ON c.parentProductId = p.id
          AND IFNULL(c.isActive, 1) = 1
        WHERE p.id IN ($marks) AND IFNULL(p.variantKind, 0) IN (2, 3)
        GROUP BY p.id
      ''', chunk);
      for (final r in rows) {
        final id = (r['id'] as num).toInt();
        if (((r['alive'] as num?)?.toInt() ?? 0) <= (parents[id] ?? 0)) {
          families.add('${r['name'] ?? ''}'.trim());
        }
      }
    }
    return BulkDeleteImpact(
      count: ids.length,
      withStockIds: stockSet,
      stockValue: value,
      familiesEmptied: families,
    );
  }

  /// حذف (إخفاء) أو استرجاع منتجات كثيرة دفعة واحدة
  /// (docs/specs/products_bulk_select_study_ar.md). على دفعات من 200 كل دفعة
  /// في معاملة، ثم مزامنة واحدة وسجل عملية واحد. يعيد عدد ما تغيّر.
  Future<int> setProductsActiveBulk(
    List<int> productIds, {
    required bool active,
  }) async {
    final ids = productIds.where((e) => e > 0).toSet().toList();
    if (ids.isEmpty) return 0;
    final db = await _db;
    final tid = _tenant.activeTenantId;
    final want = active ? 1 : 0;
    var changed = 0;
    for (var i = 0; i < ids.length; i += 200) {
      final chunk = ids.sublist(i, i + 200 > ids.length ? ids.length : i + 200);
      await db.transaction((txn) async {
        final now = DateTime.now().toIso8601String();
        for (final id in chunk) {
          final n = await txn.update(
            'products',
            {'isActive': want, 'updatedAt': now},
            where: 'id = ? AND tenantId = ? AND IFNULL(isActive, 1) != ?',
            whereArgs: [id, tid, want],
          );
          if (n == 0) continue;
          changed++;
          await _enqueueProductMutation(txn, id, 'UPDATE');
          await _syncFluidParentActive(txn, id);
        }
      });
    }
    if (changed == 0) return 0;
    CloudSyncService.instance.scheduleSyncSoon();
    await BusinessAuditLogService.instance.record(
      eventType: active ? 'product_bulk_restore' : 'product_bulk_soft_delete',
      entityType: 'product',
      entityId: '${ids.length}',
      newValueJson: jsonEncode({
        'count': changed,
        'ids': ids.length > 500 ? ids.sublist(0, 500) : ids,
      }),
      tenantId: tid,
    );
    OwnerCommandCenterRefreshBridge.instance.invalidateSections([
      OwnerSectionIds.inventoryValue,
      OwnerSectionIds.inventoryShortages,
    ]);
    return changed;
  }

  Future<void> deactivateProduct(int productId) async {
    final db = await _db;
    final oldRows = await db.query(
      'products',
      columns: ['name'],
      where: 'id = ?',
      whereArgs: [productId],
      limit: 1,
    );
    await db.transaction((txn) async {
      await txn.update(
        'products',
        {
          'isActive': 0,
          'updatedAt': DateTime.now().toIso8601String(),
        },
        where: 'id = ?',
        whereArgs: [productId],
      );
      await _enqueueProductMutation(txn, productId, 'UPDATE');
      await _syncFluidParentActive(txn, productId);
    });
    CloudSyncService.instance.scheduleSyncSoon();
    await BusinessAuditLogService.instance.record(
      eventType: 'product_soft_delete',
      entityType: 'product',
      entityId: '$productId',
      oldValueJson: oldRows.isEmpty
          ? null
          : jsonEncode({'name': oldRows.first['name']}),
      tenantId: _tenant.activeTenantId,
    );
    OwnerCommandCenterRefreshBridge.instance.invalidateSections([
      OwnerSectionIds.inventoryValue,
      OwnerSectionIds.inventoryShortages,
    ]);
  }


  Future<bool> isBarcodeTaken(String barcode) async {
    final bc = barcode.trim();
    if (bc.isEmpty) return false;
    final db = await _db;
    final rows = await db.query(
      'products',
      columns: ['id'],
      where: 'barcode = ?',
      whereArgs: [bc],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  Future<bool> isVariantBarcodeTaken(
    String barcode, {
    int? excludeVariantId,
    DatabaseExecutor? executor,
  }) async {
    final bc = barcode.trim();
    if (bc.isEmpty) return false;
    final e = executor ?? await _db;
    final rows = await e.query(
      'product_unit_variants',
      columns: ['id'],
      where: excludeVariantId == null
          ? 'barcode = ? AND isActive = 1'
          : 'barcode = ? AND isActive = 1 AND id != ?',
      whereArgs:
          excludeVariantId == null ? [bc] : [bc, excludeVariantId],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  Future<bool> isBarcodeTakenAnywhere(
    String barcode, {
    int? excludeProductId,
    int? excludeVariantId,
    DatabaseExecutor? executor,
  }) async {
    final bc = barcode.trim();
    if (bc.isEmpty) return false;
    final e = executor ?? await _db;
    final prod = await e.query(
      'products',
      columns: ['id'],
      where: excludeProductId == null ? 'barcode = ?' : 'barcode = ? AND id != ?',
      whereArgs: excludeProductId == null ? [bc] : [bc, excludeProductId],
      limit: 1,
    );
    if (prod.isNotEmpty) return true;
    return isVariantBarcodeTaken(
      bc,
      excludeVariantId: excludeVariantId,
      executor: e,
    );
  }

  /// أول منتج يملك هذا الباركود (جدول منتج أو وحدات بيع)، لاستثناء [excludeProductId] عند التحرير.
  Future<int?> findConflictingProductIdForBarcode(
    String barcode, {
    int? excludeProductId,
  }) async {
    final bc = barcode.trim().toUpperCase();
    if (bc.isEmpty) return null;
    final db = await _db;
    final prod = await db.query(
      'products',
      columns: ['id'],
      where: excludeProductId == null
          ? 'UPPER(IFNULL(barcode, "")) = ? AND isActive = 1'
          : 'UPPER(IFNULL(barcode, "")) = ? AND isActive = 1 AND id != ?',
      whereArgs:
          excludeProductId == null ? [bc] : [bc, excludeProductId],
      limit: 1,
    );
    if (prod.isNotEmpty) return prod.first['id'] as int?;
    final vRows = await db.rawQuery(
      '''
      SELECT v.productId AS pid
      FROM product_unit_variants v
      JOIN products p ON p.id = v.productId
      WHERE UPPER(IFNULL(v.barcode, "")) = ?
        AND v.isActive = 1
        AND p.isActive = 1
      LIMIT 1
      ''',
      [bc],
    );
    if (vRows.isEmpty) return null;
    final pid = (vRows.first['pid'] as num?)?.toInt();
    if (excludeProductId != null && pid == excludeProductId) return null;
    return pid;
  }

  Future<Map<String, dynamic>?> findProductByBarcode(String barcode) async {
    final bc = barcode.trim();
    if (bc.isEmpty) return null;
    final db = await _db;
    final rows = await db.rawQuery(
      '''
      SELECT id, name, barcode, sellPrice, minSellPrice, buyPrice,
             qty, trackInventory, allowNegativeStock, stockBaseKind
      FROM products
      WHERE barcode = ? AND isActive = 1
      LIMIT 1
      ''',
      [bc],
    );
    if (rows.isEmpty) return null;
    return rows.first;
  }

  /// Resolve a scanned barcode to either:
  /// - a unit-variant barcode (preferred), or
  /// - the base product barcode.
  ///
  /// Returns:
  /// - `product`: product row (same shape as [findProductByBarcode])
  /// - `variant`: nullable variant row
  ///   `{id, productId, unitName, unitSymbol, factorToBase, barcode, sellPrice, minSellPrice}`
  Future<Map<String, dynamic>?> resolveProductByAnyBarcode(String barcode) async {
    final bc = barcode.trim();
    if (bc.isEmpty) return null;
    final db = await _db;

    // 0) Clothing variant barcode (color+size).
    try {
      final tid = _tenant.activeTenantId;
      final rows = await db.rawQuery(
        '''
        SELECT
          v.id AS clothingVariantId,
          v.productId AS productId,
          v.colorId AS colorId,
          v.size AS size,
          v.quantity AS quantity,
          v.barcode AS variantBarcode,
          v.sku AS sku,
          c.name AS colorName,
          c.hexCode AS colorHex,
          p.id AS id,
          p.name AS name,
          p.barcode AS barcode,
          p.sellPrice AS sellPrice,
          p.minSellPrice AS minSellPrice,
          p.buyPrice AS buyPrice,
          p.qty AS qty,
          p.trackInventory AS trackInventory,
          p.allowNegativeStock AS allowNegativeStock,
          p.stockBaseKind AS stockBaseKind
        FROM product_variants v
        INNER JOIN product_colors c ON c.id = v.colorId
        INNER JOIN products p ON p.id = v.productId
        WHERE v.deleted_at IS NULL
          AND c.deleted_at IS NULL
          AND p.isActive = 1
          AND v.tenantId = ?
          AND c.tenantId = ?
          AND UPPER(TRIM(v.barcode)) = UPPER(TRIM(?))
        LIMIT 1
        ''',
        [tid, tid, bc],
      );
      if (rows.isNotEmpty) {
        final r = rows.first;
        final product = <String, dynamic>{
          'id': r['id'],
          'name': r['name'],
          'barcode': r['barcode'],
          'sellPrice': r['sellPrice'],
          'minSellPrice': r['minSellPrice'],
          'buyPrice': r['buyPrice'],
          'qty': r['qty'],
          'trackInventory': r['trackInventory'],
          'allowNegativeStock': r['allowNegativeStock'],
          'stockBaseKind': r['stockBaseKind'],
        };
        final clothingVariant = <String, dynamic>{
          'id': r['clothingVariantId'],
          'productId': r['productId'],
          'colorId': r['colorId'],
          'size': r['size'],
          'quantity': r['quantity'],
          'barcode': r['variantBarcode'],
          'sku': r['sku'],
          'colorName': r['colorName'],
          'colorHex': r['colorHex'],
        };
        return {'product': product, 'variant': null, 'clothingVariant': clothingVariant};
      }
    } catch (e, st) {
      AppLogger.error(
        'ProductRepo',
        'بحث باركود ملابس — متابعة لوحدة أخرى',
        e,
        st,
      );
    }

    // 1) Variant barcode match (hybrid recommended).
    try {
      final varRows = await db.rawQuery(
        '''
        SELECT
          v.id AS variantId,
          v.productId AS productId,
          v.unitName AS unitName,
          v.unitSymbol AS unitSymbol,
          v.factorToBase AS factorToBase,
          v.barcode AS variantBarcode,
          v.sellPrice AS variantSellPrice,
          v.minSellPrice AS variantMinSellPrice,
          p.id AS id,
          p.name AS name,
          p.barcode AS barcode,
          p.sellPrice AS sellPrice,
          p.minSellPrice AS minSellPrice,
          p.buyPrice AS buyPrice,
          p.qty AS qty,
          p.trackInventory AS trackInventory,
          p.allowNegativeStock AS allowNegativeStock,
          p.stockBaseKind AS stockBaseKind
        FROM product_unit_variants v
        JOIN products p ON p.id = v.productId
        WHERE v.isActive = 1
          AND p.isActive = 1
          AND v.barcode = ?
        LIMIT 1
        ''',
        [bc],
      );
      if (varRows.isNotEmpty) {
        final r = varRows.first;
        final product = <String, dynamic>{
          'id': r['id'],
          'name': r['name'],
          'barcode': r['barcode'],
          'sellPrice': r['sellPrice'],
          'minSellPrice': r['minSellPrice'],
          'buyPrice': r['buyPrice'],
          'qty': r['qty'],
          'trackInventory': r['trackInventory'],
          'allowNegativeStock': r['allowNegativeStock'],
          'stockBaseKind': r['stockBaseKind'],
        };
        final variant = <String, dynamic>{
          'id': r['variantId'],
          'productId': r['productId'],
          'unitName': r['unitName'],
          'unitSymbol': r['unitSymbol'],
          'factorToBase': r['factorToBase'],
          'barcode': r['variantBarcode'],
          'sellPrice': r['variantSellPrice'],
          'minSellPrice': r['variantMinSellPrice'],
        };
        return {'product': product, 'variant': variant, 'clothingVariant': null};
      }
    } catch (e, st) {
      AppLogger.error(
        'ProductRepo',
        'بحث باركود وحدة — متابعة للمنتج الأساسي',
        e,
        st,
      );
    }

    // 2) Base product barcode match.
    final prod = await findProductByBarcode(bc);
    if (prod == null) return null;
    return {'product': prod, 'variant': null, 'clothingVariant': null};
  }

  Future<List<Map<String, dynamic>>> listActiveUnitVariantsForProduct(int productId) async {
    final db = await _db;
    return db.query(
      'product_unit_variants',
      where: 'productId = ? AND isActive = 1',
      whereArgs: [productId],
      orderBy: 'isDefault DESC, id ASC',
    );
  }

  Future<int> insertProductUnitVariant({
    required int productId,
    required String unitName,
    String? unitSymbol,
    required double factorToBase,
    String? barcode,
    double? sellPrice,
    double? minSellPrice,
    bool isDefault = false,
    bool isActive = true,
  }) async {
    final db = await _db;
    final now = DateTime.now().toIso8601String();
    String? nz(String? s) {
      final t = s?.trim();
      if (t == null || t.isEmpty) return null;
      return t;
    }
    if (!(factorToBase > 0)) {
      throw StateError('bad_unit_factor');
    }
    final bc = nz(barcode);
    if (bc != null && await isBarcodeTakenAnywhere(bc, excludeProductId: productId)) {
      throw StateError('duplicate_barcode');
    }
    final id = await db.insert('product_unit_variants', {
      'productId': productId,
      'unitName': unitName.trim(),
      'unitSymbol': nz(unitSymbol),
      'factorToBase': factorToBase,
      'barcode': nz(barcode),
      'sellPrice': sellPrice,
      'minSellPrice': minSellPrice,
      'isDefault': isDefault ? 1 : 0,
      'isActive': isActive ? 1 : 0,
      'createdAt': now,
    });
    CloudSyncService.instance.scheduleSyncSoon();
    return id;
  }

  Future<void> updateProductUnitVariant({
    required int id,
    String? unitName,
    String? unitSymbol,
    double? factorToBase,
    String? barcode,
    double? sellPrice,
    double? minSellPrice,
    bool? isDefault,
    bool? isActive,
  }) async {
    final db = await _db;
    final m = <String, Object?>{};
    String? nz(String? s) {
      final t = s?.trim();
      if (t == null || t.isEmpty) return null;
      return t;
    }
    if (factorToBase != null && !(factorToBase > 0)) {
      throw StateError('bad_unit_factor');
    }
    if (factorToBase != null) {
      // و3: حجم الوحدة يُقفل بعد أول حركة. تغييره = وحدة جديدة وإخفاء القديمة.
      final cur = await db.query(
        'product_unit_variants',
        columns: ['factorToBase'],
        where: 'id = ?',
        whereArgs: [id],
        limit: 1,
      );
      final old = cur.isEmpty
          ? null
          : (cur.first['factorToBase'] as num?)?.toDouble();
      if (old != null &&
          (old - factorToBase).abs() > 1e-9 &&
          await ProductUnits.isUsed(db, id)) {
        throw StateError('unit_factor_locked');
      }
    }
    if (unitName != null) m['unitName'] = unitName.trim();
    if (unitSymbol != null) m['unitSymbol'] = nz(unitSymbol);
    if (factorToBase != null) m['factorToBase'] = factorToBase;
    if (barcode != null) {
      final bc = nz(barcode);
      m['barcode'] = bc;
      if (bc != null) {
        final rows = await db.query(
          'product_unit_variants',
          columns: ['productId'],
          where: 'id = ?',
          whereArgs: [id],
          limit: 1,
        );
        final pid = rows.isEmpty
            ? null
            : (rows.first['productId'] as num?)?.toInt();
        if (pid != null &&
            await isBarcodeTakenAnywhere(
              bc,
              excludeProductId: pid,
              excludeVariantId: id,
            )) {
          throw StateError('duplicate_barcode');
        }
      }
    }
    if (sellPrice != null) m['sellPrice'] = sellPrice;
    if (minSellPrice != null) m['minSellPrice'] = minSellPrice;
    if (isDefault != null) m['isDefault'] = isDefault ? 1 : 0;
    if (isActive != null) m['isActive'] = isActive ? 1 : 0;
    if (m.isEmpty) return;
    await db.update('product_unit_variants', m, where: 'id = ?', whereArgs: [id]);
    CloudSyncService.instance.scheduleSyncSoon();
  }

  /// Inserts one product. [barcode] may be null (SQLite allows multiple NULLs on UNIQUE).
  Future<int> insertProduct({
    required String name,
    String? barcode,
    String? productCode,
    int? categoryId,
    int? brandId,
    int? tenantId,
    required double buyPrice,
    required double sellPrice,
    double? minSellPrice,
    required double qty,
    required double lowStockThreshold,
    String? description,
    String? imagePath,
    String? imageUrl,
    String? internalNotes,
    String? tags,
    String? saleUnit,
    String? supplierName,
    double taxPercent = 0,
    double discountPercent = 0,
    double discountAmount = 0,
    String? buyConversionLabel,
    int trackInventory = 1,
    int allowNegativeStock = 0,
    String? supplierItemCode,
    double? netWeightGrams,
    String? manufacturingDate,
    String? expiryDate,
    String? grade,
    int? expiryAlertDaysBefore,
  }) async {
    final db = await _db;
    final now = DateTime.now().toIso8601String();
    final minP = minSellPrice ?? buyPrice;
    final status = qty <= lowStockThreshold ? 'low' : 'instock';
    final tid = (tenantId ?? _tenant.activeTenantId).clamp(1, 999999999);

    String? bc;
    final b = barcode?.trim();
    if (b != null && b.isNotEmpty) {
      if (await isBarcodeTakenAnywhere(b)) {
        throw StateError('duplicate_barcode');
      }
      bc = b;
    }

    final requestedCode = productCode?.trim() ?? '';
    final code = requestedCode.isNotEmpty
        ? requestedCode
        : await _allocateTenantScopedProductCode(tid, db);
    final clash = await db.query(
      'products',
      columns: ['id'],
      where: 'tenantId = ? AND productCode = ?',
      whereArgs: [tid, code],
      limit: 1,
    );
    if (clash.isNotEmpty) {
      throw StateError('duplicate_product_code');
    }

    String? nz(String? s) {
      final t = s?.trim();
      if (t == null || t.isEmpty) return null;
      return t;
    }

    final id = await db.transaction<int>((txn) async {
      final newId = await txn.insert('products', {
        'tenantId': tid,
        'name': name.trim(),
        'barcode': bc,
        'productCode': code,
        'categoryId': categoryId,
        'brandId': brandId,
        'buyPrice': buyPrice,
        'sellPrice': sellPrice,
        'minSellPrice': minP,
        'qty': qty,
        'lowStockThreshold': lowStockThreshold,
        'status': status,
        'createdAt': now,
        'updatedAt': now,
        'description': nz(description),
        'imagePath': nz(imagePath),
        'imageUrl': nz(imageUrl),
        'internalNotes': nz(internalNotes),
        'tags': nz(tags),
        'saleUnit': nz(saleUnit),
        'supplierName': nz(supplierName),
        'taxPercent': taxPercent,
        'discountPercent': discountPercent,
        'discountAmount': discountAmount,
        'buyConversionLabel': nz(buyConversionLabel),
        'trackInventory': trackInventory,
        'allowNegativeStock': allowNegativeStock,
        'supplierItemCode': nz(supplierItemCode),
        'netWeightGrams': netWeightGrams,
        'manufacturingDate': nz(manufacturingDate),
        'expiryDate': nz(expiryDate),
        'grade': nz(grade),
        'expiryAlertDaysBefore': expiryAlertDaysBefore,
        'global_id': const Uuid().v4(),
      });
      await _enqueueProductMutation(txn, newId, 'INSERT');
      return newId;
    });


    // وحدة افتراضية للبيع/المسح (factor=1). تُكمّل مهاجرات قواعد قديمة لكنها لا تغطي المنتجات الجديدة بعد إنشاء الجدول.
    try {
      final su = nz(saleUnit);
      final unitName = (su == null || su.isEmpty) ? 'قطعة' : su;
      await db.insert(
        'product_unit_variants',
        {
          'productId': id,
          'unitName': unitName,
          'unitSymbol': null,
          'factorToBase': 1.0,
          'barcode': null,
          'sellPrice': null,
          'minSellPrice': null,
          'isDefault': 1,
          'isActive': 1,
          'createdAt': now,
        },
      );
    } catch (e, st) {
      AppLogger.error(
        'ProductRepo',
        'فشل إنشاء وحدة افتراضية للمنتج الجديد',
        e,
        st,
      );
    }

    if (bc == null) {
      await _ensureInternalBarcodeIfMissing(db, id);
    }

    CloudSyncService.instance.scheduleSyncSoon();
    return id;
  }

  Future<void> upsertProductWarehouseStock({
    required int productId,
    required int warehouseId,
    required double qty,
    DatabaseExecutor? executor,
    int? tenantId,
  }) async {
    final e = executor ?? await _db;
    final tid = (tenantId ?? _tenant.activeTenantId).clamp(1, 999999999);
    final now = DateTime.now().toIso8601String();
    await e.insert(
      'product_warehouse_stock',
      {
        'tenantId': tid,
        'productId': productId,
        'warehouseId': warehouseId,
        'qty': qty,
        'updatedAt': now,
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    if (executor == null) {
      CloudSyncService.instance.scheduleSyncSoon();
    }
  }

  /// يُدخل المنتج، [stockBaseKind]، وحدات البيع (الافتراضي + الإضافية)، ومخزون المخزن
  /// في **معاملة واحدة** — تراجع تلقائي عند أي فشل.
  Future<int> insertProductComplete({
    required String name,
    String? barcode,
    int? categoryId,
    int? brandId,
    int? tenantId,
    required double buyPrice,
    required double sellPrice,
    double? minSellPrice,
    required double qty,
    required double lowStockThreshold,
    String? description,
    String? imagePath,
    String? imageUrl,
    String? internalNotes,
    String? tags,
    String? saleUnit,
    String? supplierName,
    double taxPercent = 0,
    double discountPercent = 0,
    double discountAmount = 0,
    String? buyConversionLabel,
    int trackInventory = 1,
    int allowNegativeStock = 0,
    String? supplierItemCode,
    double? netWeightGrams,
    String? manufacturingDate,
    String? expiryDate,
    String? grade,
    int? expiryAlertDaysBefore,
    required int stockBaseKind,
    List<NewProductExtraUnit> extraUnits = const [],
    int? warehouseId,
    /// `1` = صف خدمة فنية (بدون مخزون؛ يُعرَض في البيع ككمية ثابتة 1).
    int isService = 0,
    String? serviceKind,
    int variantKind = 0,
    int? parentProductId,

    /// للاستيراد: الحفظ داخل معاملة المستدعي (دفعة واحدة لمئات الأصناف)
    /// بنفس القواعد. المستدعي يطلب المزامنة ويسجل الحدث مرة واحدة في النهاية.
    DatabaseExecutor? inTransaction,

    /// نسبة الربح على الشراء (1-أ). `null` = لا تُحفظ نسبة.
    double? markupPercent,
  }) async {
    final db = await _db;
    final now = DateTime.now().toIso8601String();
    final minP0 = minSellPrice ?? buyPrice;
    final buyN = IqdMoney.normalizeDinar(buyPrice);
    final sellN = IqdMoney.normalizeDinar(sellPrice);
    final minN = IqdMoney.normalizeDinar(minP0);
    final tid = (tenantId ?? _tenant.activeTenantId).clamp(1, 999999999);
    final k = stockBaseKind == 3 ? 3 : stockBaseKind.clamp(0, 1);
    final svc = isService != 0;
    final storedTrack = svc ? 0 : (trackInventory != 0 ? 1 : 0);
    final tiEffective = storedTrack != 0;
    final qtyF = tiEffective ? qty : 0.0;
    final lowF = tiEffective ? lowStockThreshold : 0.0;
    final status =
        !tiEffective ? 'instock' : (qtyF <= lowF ? 'low' : 'instock');
    String? bc;
    final b0 = barcode?.trim();
    if (b0 != null && b0.isNotEmpty) {
      bc = b0;
    }

    String? nz(String? s) {
      final t = s?.trim();
      if (t == null || t.isEmpty) return null;
      return t;
    }

    // أوحد أسماء الوحدات الظاهرة في الواجهة
    for (final u in extraUnits) {
      if (u.unitName.trim().isEmpty) continue;
      if (!(u.factorToBase > 0)) {
        throw StateError('bad_unit_factor');
      }
    }
    String? nzb(String? s) {
      final t = s?.trim();
      if (t == null || t.isEmpty) return null;
      return t;
    }

    final bcs = <String>[];
    if (bc != null) bcs.add(bc);
    for (final u in extraUnits) {
      if (u.unitName.trim().isEmpty) continue;
      final b = nzb(u.barcode);
      if (b == null) continue;
      bcs.add(b);
    }
    final seenB = <String>{};
    for (final s in bcs) {
      if (!seenB.add(s)) {
        throw StateError('duplicate_barcode');
      }
    }

    Future<int> body(DatabaseExecutor txn) async {
      if (bc != null && extraUnits.any((u) => nzb(u.barcode) == bc)) {
        throw StateError('duplicate_barcode');
      }
      if (bc != null) {
        if (await isBarcodeTakenAnywhere(bc, executor: txn)) {
          throw StateError('duplicate_barcode');
        }
      }
      for (final u in extraUnits) {
        if (u.unitName.trim().isEmpty) continue;
        final ub = nzb(u.barcode);
        if (ub == null) continue;
        if (await isBarcodeTakenAnywhere(ub, executor: txn)) {
          throw StateError('duplicate_barcode');
        }
      }

      final productCode = await _allocateTenantScopedProductCode(tid, txn);
      final id = await txn.insert('products', {
        'tenantId': tid,
        'name': name.trim(),
        'barcode': bc,
        'productCode': productCode,
        'categoryId': categoryId,
        'brandId': brandId,
        'stockBaseKind': k,
        'buyPrice': buyN,
        'sellPrice': sellN,
        'minSellPrice': minN,
        'qty': qtyF,
        'lowStockThreshold': lowF,
        'status': status,
        'createdAt': now,
        'updatedAt': now,
        'description': nz(description),
        'imagePath': nz(imagePath),
        'imageUrl': nz(imageUrl),
        'internalNotes': nz(internalNotes),
        'tags': nz(tags),
        'saleUnit': nz(saleUnit),
        'supplierName': nz(supplierName),
        'taxPercent': taxPercent,
        'discountPercent': discountPercent,
        'discountAmount': discountAmount,
        'buyConversionLabel': nz(buyConversionLabel),
        'trackInventory': storedTrack,
        'allowNegativeStock': allowNegativeStock,
        'supplierItemCode': nz(supplierItemCode),
        'netWeightGrams': netWeightGrams,
        'manufacturingDate': nz(manufacturingDate),
        'expiryDate': nz(expiryDate),
        'grade': nz(grade),
        'expiryAlertDaysBefore': expiryAlertDaysBefore,
        'isService': svc ? 1 : 0,
        'serviceKind': nz(serviceKind),
        'variantKind': variantKind,
        'parentProductId': parentProductId,
        if (markupPercent != null) 'markupPercent': markupPercent,
        'isActive': 1,
        'global_id': const Uuid().v4(),
      });
      await _enqueueProductMutation(txn, id, 'INSERT');


      final defaultUnitName = k == 3
          ? 'لتر'
          : (k == 1 ? 'كيلوغرام' : 'قطعة');
      final defaultSymbol = k == 3 ? 'L' : null;
      await txn.insert('product_unit_variants', {
        'productId': id,
        'unitName': defaultUnitName,
        'unitSymbol': defaultSymbol,
        'factorToBase': 1.0,
        'barcode': null,
        'sellPrice': sellN,
        'minSellPrice': minN,
        'isDefault': 1,
        'isActive': 1,
        'createdAt': now,
      });

      for (final u in extraUnits) {
        if (u.unitName.trim().isEmpty) continue;
        final s = u.sellPrice == null
            ? null
            : IqdMoney.normalizeDinar(u.sellPrice!);
        final m = u.minSellPrice == null
            ? null
            : IqdMoney.normalizeDinar(u.minSellPrice!);
        await txn.insert('product_unit_variants', {
          'productId': id,
          'unitName': u.unitName.trim(),
          'unitSymbol': nz(u.unitSymbol),
          'factorToBase': u.factorToBase,
          'barcode': nz(u.barcode),
          'sellPrice': s,
          'minSellPrice': m,
          'isDefault': 0,
          'isActive': 1,
          'createdAt': now,
        });
      }

      if (bc == null) {
        await _ensureInternalBarcodeIfMissing(txn, id);
      }

      // الرصيد الافتتاحي يدخل «المحل»؛ إن اختير «المخزن» يُنقل إليه.
      // `product_warehouse_stock` مرآة يكتبها المشغّل.
      if (warehouseId != null && tiEffective && qtyF > 0) {
        final place = await StockEngine.placeOfWarehouse(txn, tid, warehouseId);
        if (place == StockPlace.store) {
          await StockEngine.transfer(
            txn,
            productId: id,
            from: StockPlace.shop,
            qty: qtyF,
            ctx: const StockMoveContext(kind: StockMoveKind.opening),
          );
        }
      }

      return id;
    }

    if (inTransaction != null) return body(inTransaction);
    final newId = await db.transaction<int>(body);
    CloudSyncService.instance.scheduleSyncSoon();
    await BusinessAuditLogService.instance.record(
      eventType: 'product_create',
      entityType: 'product',
      entityId: '$newId',
      newValueJson: jsonEncode({'name': name.trim(), 'sellPrice': sellN}),
      tenantId: tid,
    );
    OwnerCommandCenterRefreshBridge.instance.invalidateSections([
      OwnerSectionIds.inventoryValue,
      OwnerSectionIds.inventoryShortages,
    ]);
    return newId;
  }

  // ── الاستيراد من ملف ─────────────────────────────────────────────────────

  /// تصنيف باسم [name] لهذا الحساب، أو يُنشأ بمعرّف عام كما في [insertCategory].
  ///
  /// اسم التصنيف فريد على الجدول كله، فإن كان الاسم لحساب آخر على الجهاز
  /// يرجع null (المادة تدخل بلا تصنيف) بدل ربطها بتصنيف حساب آخر.
  /// تصنيف محذوف بالاسم نفسه لهذا الحساب يُعاد تفعيله.
  Future<({int? id, bool created})> getOrCreateCategoryForImport(
    String name, {
    required int tenantId,
  }) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return (id: null, created: false);
    final db = await _db;
    final rows = await db.query(
      'categories',
      columns: ['id', 'tenantId', 'isActive', 'global_id'],
      where: 'name = ?',
      whereArgs: [trimmed],
      limit: 1,
    );
    final now = DateTime.now().toIso8601String();
    if (rows.isNotEmpty) {
      final r = rows.first;
      final owner = (r['tenantId'] as num?)?.toInt() ?? 1;
      if (owner != tenantId) return (id: null, created: false);
      final id = (r['id'] as num).toInt();
      if (((r['isActive'] as num?)?.toInt() ?? 1) != 1) {
        final gid = r['global_id'] as String?;
        await db.transaction((txn) async {
          await txn.update(
            'categories',
            {'isActive': 1, 'updatedAt': now},
            where: 'id = ?',
            whereArgs: [id],
          );
          if (gid != null && gid.trim().isNotEmpty) {
            final full = await txn.query(
              'categories',
              where: 'id = ?',
              whereArgs: [id],
              limit: 1,
            );
            await SyncQueueService.instance.enqueueMutation(
              txn,
              entityType: 'category',
              operation: 'UPDATE',
              globalId: gid,
              payload: Map<String, dynamic>.from(full.first),
            );
          }
        });
      }
      return (id: id, created: false);
    }
    final gid = const Uuid().v4();
    final row = <String, Object?>{
      'tenantId': tenantId,
      'name': trimmed,
      'code': 'CAT-${DateTime.now().microsecondsSinceEpoch}',
      'parentId': null,
      'description': null,
      'isActive': 1,
      'createdAt': now,
      'global_id': gid,
      'updatedAt': now,
      'parent_global_id': null,
    };
    late int id;
    await db.transaction((txn) async {
      id = await txn.insert('categories', row);
      await SyncQueueService.instance.enqueueMutation(
        txn,
        entityType: 'category',
        operation: 'INSERT',
        globalId: gid,
        payload: row,
      );
    });
    return (id: id, created: true);
  }

  /// تحديث مادة موجودة من ملف استيراد: الاسم والسعر والتصنيف فقط.
  ///
  /// الكمية لا تُمس (تتغير باستلام بضاعة أو جرد، ع-4)، وسعر الشراء لا يُمس
  /// لأن ملف المصدر لا يحمله.
  Future<void> updateProductFromImport({
    required int productId,
    required int tenantId,
    required String name,
    required double sellPrice,
    required double minSellPrice,
    int? categoryId,
    String? buyConversionLabel,
    DatabaseExecutor? inTransaction,
  }) async {
    final sellN = IqdMoney.normalizeDinar(sellPrice);
    final minN = IqdMoney.normalizeDinar(minSellPrice);
    Future<void> body(DatabaseExecutor txn) async {
      await txn.update(
        'products',
        {
          'name': name.trim(),
          'isActive': 1,
          'sellPrice': sellN,
          'minSellPrice': minN,
          // سطر بلا تصنيف لا يمسح تصنيف المادة.
          if (categoryId != null) 'categoryId': categoryId,
          'buyConversionLabel': buyConversionLabel,
          'updatedAt': DateTime.now().toIso8601String(),
        },
        where: 'id = ? AND tenantId = ?',
        whereArgs: [productId, tenantId],
      );
      await _enqueueProductMutation(txn, productId, 'UPDATE');
    }

    if (inTransaction != null) return body(inTransaction);
    final db = await _db;
    await db.transaction(body);
  }

  /// تراجع الاستيراد: تصنيف أنشأته الدفعة ولم تبق فيه مادة نشطة يُعطَّل
  /// (لا يُحذف) ويصل التعطيل للأجهزة الأخرى. يعيد true إن عُطِّل.
  Future<bool> deactivateEmptyCategoryFromImport(
    int categoryId,
    DatabaseExecutor txn,
  ) async {
    final used = await txn.rawQuery(
      'SELECT 1 FROM products WHERE categoryId = ? AND isActive = 1 LIMIT 1',
      [categoryId],
    );
    if (used.isNotEmpty) return false;
    final n = await txn.update(
      'categories',
      {'isActive': 0, 'updatedAt': DateTime.now().toIso8601String()},
      where: 'id = ? AND isActive = 1',
      whereArgs: [categoryId],
    );
    if (n < 1) return false;
    final full = await txn.query(
      'categories',
      where: 'id = ?',
      whereArgs: [categoryId],
      limit: 1,
    );
    final gid = full.first['global_id'] as String?;
    if (gid != null && gid.trim().isNotEmpty) {
      await SyncQueueService.instance.enqueueMutation(
        txn,
        entityType: 'category',
        operation: 'UPDATE',
        globalId: gid,
        payload: Map<String, dynamic>.from(full.first),
      );
    }
    return true;
  }

  /// أعمدة يحق لمعالج الاستيراد تغييرها في مادة موجودة (المرحلة 1).
  static const importEditableColumns = <String>{
    'name',
    'barcode',
    'sellPrice',
    'minSellPrice',
    'buyPrice',
    'categoryId',
    'buyConversionLabel',
    'lowStockThreshold',
    'supplierName',
    'isActive',
  };

  /// يكتب [changes] في مادة موجودة داخل معاملة الاستيراد، ثم يضعها في
  /// المزامنة. الكمية ليست هنا: تتغير بحركة مخزون لها سجل.
  ///
  /// باركود جديد يُفحص في كل المواد والوحدات أولاً ([StateError]
  /// `duplicate_barcode` إن كان مستعملاً).
  Future<void> applyImportChanges({
    required int productId,
    required int tenantId,
    required Map<String, Object?> changes,
    required DatabaseExecutor txn,
  }) async {
    final bad = changes.keys.where((k) => !importEditableColumns.contains(k));
    if (bad.isNotEmpty) throw ArgumentError('not_editable: ${bad.join(',')}');
    if (changes.isEmpty) return;
    final row = <String, Object?>{};
    for (final e in changes.entries) {
      final v = e.value;
      switch (e.key) {
        case 'sellPrice' || 'minSellPrice' || 'buyPrice':
          row[e.key] = IqdMoney.normalizeDinar((v as num).toDouble());
        case 'name':
          row[e.key] = (v as String).trim();
        case 'barcode':
          final bc = (v as String?)?.trim() ?? '';
          if (bc.isNotEmpty &&
              await isBarcodeTakenAnywhere(
                bc,
                excludeProductId: productId,
                executor: txn,
              )) {
            throw StateError('duplicate_barcode');
          }
          row[e.key] = bc.isEmpty ? null : bc;
        default:
          row[e.key] = v;
      }
    }
    row['updatedAt'] = DateTime.now().toIso8601String();
    final n = await txn.update(
      'products',
      row,
      where: 'id = ? AND tenantId = ?',
      whereArgs: [productId, tenantId],
    );
    if (n < 1) throw StateError('product_not_found');
    await _enqueueProductMutation(txn, productId, 'UPDATE');
  }

  Future<String> _allocateTenantScopedProductCode(
    int tenantId,
    DatabaseExecutor e,
  ) async {
    final t = tenantId.clamp(1, 999999999);
    for (var i = 0; i < 200; i++) {
      final suffix = i == 0
          ? DateTime.now().microsecondsSinceEpoch
          : '${DateTime.now().microsecondsSinceEpoch}-$i';
      final code = 'N$t-$suffix';
      final rows = await e.query(
        'products',
        columns: ['id'],
        where: 'tenantId = ? AND productCode = ?',
        whereArgs: [t, code],
        limit: 1,
      );
      if (rows.isEmpty) return code;
    }
    throw StateError('تعذر توليد رمز منتج فريد. حاول مجدداً.');
  }

  /// نسبة الربح المحفوظة للصنف (1-أ). `null` = لا نسبة.
  Future<double?> getMarkupPercent(int productId) async {
    final db = await _db;
    final rows = await db.query(
      'products',
      columns: ['markupPercent'],
      where: 'id = ?',
      whereArgs: [productId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return (rows.first['markupPercent'] as num?)?.toDouble();
  }

  /// يحفظ نسبة الربح وحدها (من سطر قائمة المشتريات مثلاً). لا يغيّر الأسعار.
  Future<void> setMarkupPercent(int productId, double? percent) async {
    final db = await _db;
    final old = await getMarkupPercent(productId);
    if (old == percent) return;
    if (old != null && percent != null && (old - percent).abs() < 1e-9) return;
    await db.transaction((txn) async {
      await txn.update(
        'products',
        {
          'markupPercent': percent,
          'updatedAt': DateTime.now().toIso8601String(),
        },
        where: 'id = ? AND isActive = 1',
        whereArgs: [productId],
      );
      await _enqueueProductMutation(txn, productId, 'UPDATE');
    });
    CloudSyncService.instance.scheduleSyncSoon();
  }

  /// يرفع صف المنتج داخل معاملة مفتوحة (بعد تعديل كلفته مثلاً).
  Future<void> enqueueProductUpdateIn(DatabaseExecutor txn, int productId) =>
      _enqueueProductMutation(txn, productId, 'UPDATE');

  /// يربط منتجاً مفرداً بعائلة زيت/هيدروليك لزوجةً لها في مكانه (قرار المالك
  /// 2026-12-02): يبقى رقمه وباركوده ومخزونه ومبيعاته، ويصير باللتر.
  Future<void> linkAsFluidGradeInTxn(
    DatabaseExecutor txn, {
    required int productId,
    required int tenantId,
    required String name,
    required int parentProductId,
  }) async {
    final now = DateTime.now().toIso8601String();
    final n = await txn.update(
      'products',
      {
        'name': name.trim(),
        'parentProductId': parentProductId,
        'stockBaseKind': 3,
        'trackInventory': 1,
        'variantKind': 0,
        'saleUnit': 'لتر',
        'updatedAt': now,
      },
      where: 'id = ? AND tenantId = ?',
      whereArgs: [productId, tenantId],
    );
    if (n < 1) throw StateError('product_not_found');
    // الوحدة الأساسية تصير «لتر» كما في صنف اللزوجة الجديد.
    await txn.update(
      'product_unit_variants',
      {'unitName': 'لتر', 'unitSymbol': 'L'},
      where: 'productId = ? AND isDefault = 1',
      whereArgs: [productId],
    );
    await _enqueueProductMutation(txn, productId, 'UPDATE');
  }

  Future<void> _enqueueProductMutation(DatabaseExecutor txn, int productId, String operation) async {
    final rows = await txn.rawQuery('''
      SELECT p.*, 
             c.global_id AS category_global_id,
             b.global_id AS brand_global_id
      FROM products p
      LEFT JOIN categories c ON p.categoryId = c.id
      LEFT JOIN brands b ON p.brandId = b.id
      WHERE p.id = ?
      LIMIT 1
    ''', [productId]);
    
    if (rows.isEmpty) return;
    final payload = Map<String, dynamic>.from(rows.first);
    final globalId = payload['global_id'] as String?;
    if (globalId == null) return;
    
    await SyncQueueService.instance.enqueueMutation(
      txn,
      entityType: 'product',
      operation: operation,
      globalId: globalId,
      payload: payload,
    );
    MarketplaceCatalogSyncService.instance.scheduleSyncSoon();
  }
}

/// أثر الحذف الجماعي كما تعرضه رسالة التأكيد.
class BulkDeleteImpact {
  const BulkDeleteImpact({
    required this.count,
    required this.withStockIds,
    required this.stockValue,
    required this.familiesEmptied,
  });
  final int count;
  final Set<int> withStockIds;
  final double stockValue;
  final List<String> familiesEmptied;
}
