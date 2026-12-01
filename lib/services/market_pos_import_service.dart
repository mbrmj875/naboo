import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

import '../owner/models/owner_section_ttl.dart';
import '../owner/owner_command_center_refresh_bridge.dart';
import '../owner/services/business_audit_log_service.dart';
import '../utils/arabic_search_match.dart';
import 'cloud_sync_service.dart';
import 'database_helper.dart';
import 'product_repository.dart';
import 'tenant_context_service.dart';

/// سبب رفض سطر من ملف الاستيراد.
enum MarketPosRejectReason {
  /// السطر بلا اسم.
  noName,

  /// السعر فارغ أو سالب أو ليس رقماً.
  badPrice,

  /// الباركود نفسه تكرر في الملف؛ أُخذ أول سطر.
  duplicateBarcodeInFile,

  /// مادة بلا باركود تكرر اسمها في الملف؛ أُخذ أول سطر.
  duplicateNameInFile,

  /// الباركود مستعمل لمادة أخرى (وحدة بيع، أو حساب آخر على الجهاز).
  barcodeTaken,

  /// مادة بلا باركود اسمها يطابق أكثر من مادة في المحل، فلا نعرف أيها.
  ambiguousName,

  /// خطأ غير متوقع أثناء حفظ السطر.
  error,
}

String marketPosRejectReasonAr(MarketPosRejectReason r) {
  switch (r) {
    case MarketPosRejectReason.noName:
      return 'بلا اسم';
    case MarketPosRejectReason.badPrice:
      return 'السعر غير صالح';
    case MarketPosRejectReason.duplicateBarcodeInFile:
      return 'باركود مكرر في الملف';
    case MarketPosRejectReason.duplicateNameInFile:
      return 'اسم مكرر في الملف (بلا باركود)';
    case MarketPosRejectReason.barcodeTaken:
      return 'الباركود مستعمل لمادة أخرى';
    case MarketPosRejectReason.ambiguousName:
      return 'الاسم يطابق أكثر من مادة في المحل';
    case MarketPosRejectReason.error:
      return 'خطأ أثناء الحفظ';
  }
}

class MarketPosImportRejection {
  const MarketPosImportRejection({
    required this.row,
    required this.name,
    required this.barcode,
    required this.reason,
    this.detail,
  });

  /// رقم السطر في الملف (يبدأ من 1).
  final int row;
  final String name;
  final String barcode;
  final MarketPosRejectReason reason;
  final String? detail;
}

class MarketPosImportResult {
  const MarketPosImportResult({
    required this.total,
    required this.inserted,
    required this.updated,
    required this.createdCategories,
    required this.stockRowsImported,
    this.rejections = const [],
    this.negativeStockZeroed = 0,
  });

  final int total;
  final int inserted;
  final int updated;
  final int createdCategories;

  /// مواد جديدة دخلت بكمية أكبر من صفر.
  final int stockRowsImported;

  /// كمية سالبة في الملف دخلت صفراً.
  final int negativeStockZeroed;

  final List<MarketPosImportRejection> rejections;

  int get skipped => rejections.length;
}

/// استيراد مواد من قاعدة Market POS (ملف SQLite فيه جدول `products`).
///
/// كل كتابة تمر بـ [ProductRepository]، فتأخذ كل مادة وكل تصنيف معرّفاً عاماً
/// ووحدة افتراضية كما في شاشة إضافة الصنف، وتصل للأجهزة الأخرى بالمزامنة.
///
/// * مادة جديدة: تدخل بكميتها من الملف (الرصيد الافتتاحي يُسجَّل في سجل
///   المخزون عند المزامنة، كأي صنف جديد).
/// * مادة موجودة (نفس الباركود، أو نفس الاسم إن لم يكن باركود): يُحدَّث
///   اسمها وسعرها وتصنيفها فقط. كميتها لا تُمس.
/// * كل سطر يُحفظ وحده: سطر فاشل يُسجَّل سببه ولا يوقف الباقي.
class MarketPosImportService {
  MarketPosImportService._();

  static final MarketPosImportService instance = MarketPosImportService._();

  final DatabaseHelper _dbHelper = DatabaseHelper();
  final TenantContextService _tenant = TenantContextService.instance;
  final ProductRepository _products = ProductRepository();

  /// مسار الـ asset المضمّن داخل التطبيق: قاعدة Market POS مضغوطة بـ gzip.
  static const String bundledAssetPath = 'assets/data/market_pos_seed.db.gz';

  /// سطور كل معاملة.
  static const int _chunk = 500;

  /// يستورد القاعدة المضمّنة داخل التطبيق.
  Future<MarketPosImportResult> importFromBundledAsset({
    void Function(int done, int total)? onProgress,
  }) async {
    final bytesData = await rootBundle.load(bundledAssetPath);
    final gzipBytes = bytesData.buffer.asUint8List(
      bytesData.offsetInBytes,
      bytesData.lengthInBytes,
    );
    return importFromBytes(gzipBytes, onProgress: onProgress);
  }

  /// يستورد من محتوى ملف: قاعدة SQLite كما هي، أو مضغوطة بـ gzip.
  ///
  /// تُكتب إلى ملف مؤقت عبر sqflite (تعمل على كل المنصات بما فيها الويب)
  /// ثم تُحذف.
  Future<MarketPosImportResult> importFromBytes(
    Uint8List bytes, {
    void Function(int done, int total)? onProgress,
  }) async {
    final dbBytes = _isGzip(bytes)
        ? Uint8List.fromList(const GZipDecoder().decodeBytes(bytes))
        : bytes;
    if (!_isSqlite(dbBytes)) {
      throw const FormatException('not_sqlite');
    }
    final dbDirPath = await getDatabasesPath();
    final tmpPath = p.join(
      dbDirPath,
      'market_pos_import_${DateTime.now().microsecondsSinceEpoch}.db',
    );
    await databaseFactory.writeDatabaseBytes(tmpPath, dbBytes);
    try {
      return await importFromMarketPosDb(
        sourceDbPath: tmpPath,
        onProgress: onProgress,
      );
    } finally {
      try {
        await databaseFactory.deleteDatabase(tmpPath);
      } catch (_) {}
    }
  }

  static bool _isGzip(Uint8List b) =>
      b.length >= 2 && b[0] == 0x1f && b[1] == 0x8b;

  static bool _isSqlite(Uint8List b) {
    const magic = 'SQLite format 3';
    if (b.length < magic.length) return false;
    for (var i = 0; i < magic.length; i++) {
      if (b[i] != magic.codeUnitAt(i)) return false;
    }
    return true;
  }

  Future<MarketPosImportResult> importFromMarketPosDb({
    required String sourceDbPath,
    void Function(int done, int total)? onProgress,
  }) async {
    final path = sourceDbPath.trim();
    if (path.isEmpty) {
      throw const FormatException('empty_path');
    }

    // قاعدة المصدر (خارجية) — نفتحها بشكل عادي بدلاً من readOnly لأن
    // بعض إصدارات sqflite على macOS لا تدعم readOnly مع المسارات خارج
    // قائمة قواعد البيانات الافتراضية. لا نكتب فيها شيئاً.
    final src = await openDatabase(path);
    final List<Map<String, Object?>> rows;
    try {
      rows = await _readSourceRows(src);
    } finally {
      await src.close();
    }
    return _importRows(rows, onProgress: onProgress);
  }

  /// يقرأ أعمدة Market POS الموجودة فقط؛ العمود الناقص يُقرأ فارغاً.
  static Future<List<Map<String, Object?>>> _readSourceRows(
    Database src,
  ) async {
    final info = await src.rawQuery('PRAGMA table_info(products)');
    if (info.isEmpty) {
      throw const FormatException('no_products_table');
    }
    final cols = {for (final c in info) (c['name'] as String).toLowerCase()};
    if (!cols.contains('name')) {
      throw const FormatException('no_name_column');
    }
    String col(String c) => cols.contains(c) ? c : 'NULL AS $c';
    return src.rawQuery('''
      SELECT ${col('barcode')}, name, ${col('price')}, ${col('pack_price')},
             ${col('category')}, ${col('stock')}
      FROM products
      ORDER BY rowid ASC
    ''');
  }

  static double? _num(Object? v) {
    if (v == null) return null;
    if (v is num) return v.toDouble();
    final s = v.toString().trim();
    if (s.isEmpty) return null;
    return double.tryParse(s);
  }

  Future<MarketPosImportResult> _importRows(
    List<Map<String, Object?>> rows, {
    void Function(int done, int total)? onProgress,
  }) async {
    final db = await _dbHelper.database;
    final tenantId = _tenant.activeTenantId.clamp(1, 999999999);

    // المواد النشطة بلا اعتبار للباركود، بالاسم الموحّد، لمطابقة ما لا باركود له.
    final byName = <String, List<int>>{};
    final active = await db.query(
      'products',
      columns: ['id', 'name'],
      where: 'tenantId = ? AND isActive = 1',
      whereArgs: [tenantId],
    );
    for (final r in active) {
      final k = normalizeArabicSearchText((r['name'] ?? '').toString());
      if (k.isEmpty) continue;
      byName.putIfAbsent(k, () => []).add((r['id'] as num).toInt());
    }

    final categoryIds = <String, int?>{};
    var createdCategories = 0;
    Future<int?> categoryId(String raw) async {
      final name = raw.trim();
      if (name.isEmpty) return null;
      if (categoryIds.containsKey(name)) return categoryIds[name];
      final r = await _products.getOrCreateCategoryForImport(
        name,
        tenantId: tenantId,
      );
      if (r.created) createdCategories++;
      categoryIds[name] = r.id;
      return r.id;
    }

    final rejections = <MarketPosImportRejection>[];
    final seenBarcodes = <String>{};
    final seenNames = <String>{};
    var inserted = 0;
    var updated = 0;
    var stockRows = 0;
    var negativeZeroed = 0;

    // 1) فحص كل السطور بلا كتابة: ما يُرفض لسبب في الملف نفسه يُعرف هنا.
    final valid = <_ValidRow>[];
    for (var i = 0; i < rows.length; i++) {
      final r = rows[i];
      final rowNo = i + 1;
      final barcode = (r['barcode'] ?? '').toString().trim();
      final name = (r['name'] ?? '').toString().trim();
      void reject(MarketPosRejectReason why) {
        rejections.add(MarketPosImportRejection(
          row: rowNo,
          name: name,
          barcode: barcode,
          reason: why,
        ));
      }

      if (name.isEmpty) {
        reject(MarketPosRejectReason.noName);
        continue;
      }
      final price = _num(r['price']);
      if (price == null || price.isNaN || price.isInfinite || price < 0) {
        reject(MarketPosRejectReason.badPrice);
        continue;
      }
      final nameKey = normalizeArabicSearchText(name);
      if (barcode.isNotEmpty) {
        if (!seenBarcodes.add(barcode)) {
          reject(MarketPosRejectReason.duplicateBarcodeInFile);
          continue;
        }
      } else if (!seenNames.add(nameKey)) {
        reject(MarketPosRejectReason.duplicateNameInFile);
        continue;
      }
      final packPrice = _num(r['pack_price']) ?? 0;
      var stock = _num(r['stock']) ?? 0;
      if (stock.isNaN || stock.isInfinite) stock = 0;
      // يُعدّ عند الإضافة فقط: المادة الموجودة لا تُمس كميتها أصلاً.
      final negativeStock = stock < 0;
      if (negativeStock) stock = 0;
      valid.add(_ValidRow(
        rowNo: rowNo,
        barcode: barcode,
        name: name,
        nameKey: nameKey,
        price: price,
        packLabel: packPrice > 0 ? 'كارتون: $packPrice' : null,
        stock: stock,
        negativeStock: negativeStock,
        category: (r['category'] ?? '').toString().trim(),
      ));
    }

    // 2) التصنيفات قبل المواد (عددها قليل).
    for (final v in valid) {
      await categoryId(v.category);
    }

    // 3) الحفظ على دفعات: معاملة واحدة لكل [_chunk] سطراً (أسرع بكثير من
    //    معاملة لكل سطر)، وداخلها نقطة حفظ لكل سطر: سطر يفشل يُلغى وحده
    //    ولا يبقى منه شيء، وباقي الدفعة يُحفظ.
    var done = rows.length - valid.length;
    onProgress?.call(done, rows.length);
    for (var start = 0; start < valid.length; start += _chunk) {
      final part = valid.sublist(
        start,
        (start + _chunk) > valid.length ? valid.length : start + _chunk,
      );
      final pendingNames = <String, int>{};
      var partInserted = 0;
      var partUpdated = 0;
      var partStock = 0;
      var partNegative = 0;
      final partRejects = <MarketPosImportRejection>[];
      await db.transaction((txn) async {
        for (final v in part) {
          void reject(MarketPosRejectReason why, [String? detail]) {
            partRejects.add(MarketPosImportRejection(
              row: v.rowNo,
              name: v.name,
              barcode: v.barcode,
              reason: why,
              detail: detail,
            ));
          }

          await txn.execute('SAVEPOINT import_row');
          try {
            final catId = categoryIds[v.category];

            // المطابقة: الباركود أولاً (نشطة أو مؤرشفة لهذا الحساب)، ثم الاسم.
            int? existingId;
            var skip = false;
            if (v.barcode.isNotEmpty) {
              final hit = await txn.query(
                'products',
                columns: ['id'],
                where: 'barcode = ? AND tenantId = ?',
                whereArgs: [v.barcode, tenantId],
                limit: 1,
              );
              // غير موجود لهذا الحساب: الإضافة نفسها تفحص الباركود في كل
              // المواد والوحدات وترمي duplicate_barcode (يُسجَّل «مستعمل»).
              if (hit.isNotEmpty) existingId = (hit.first['id'] as num).toInt();
            } else {
              final ids = byName[v.nameKey] ?? const <int>[];
              if (ids.length > 1) {
                reject(MarketPosRejectReason.ambiguousName);
                skip = true;
              } else if (ids.length == 1) {
                existingId = ids.first;
              }
            }

            if (!skip) {
              if (existingId != null) {
                await _products.updateProductFromImport(
                  productId: existingId,
                  tenantId: tenantId,
                  name: v.name,
                  sellPrice: v.price,
                  minSellPrice: v.price,
                  categoryId: catId,
                  buyConversionLabel: v.packLabel,
                  inTransaction: txn,
                );
                partUpdated++;
              } else {
                final id = await _products.insertProductComplete(
                  name: v.name,
                  barcode: v.barcode.isEmpty ? null : v.barcode,
                  categoryId: catId,
                  tenantId: tenantId,
                  buyPrice: 0,
                  sellPrice: v.price,
                  minSellPrice: v.price,
                  qty: v.stock,
                  lowStockThreshold: 0,
                  buyConversionLabel: v.packLabel,
                  stockBaseKind: 0,
                  inTransaction: txn,
                );
                if (v.nameKey.isNotEmpty) pendingNames[v.nameKey] = id;
                partInserted++;
                if (v.stock > 0) partStock++;
                if (v.negativeStock) partNegative++;
              }
            }
            await txn.execute('RELEASE SAVEPOINT import_row');
          } catch (e) {
            await txn.execute('ROLLBACK TO SAVEPOINT import_row');
            await txn.execute('RELEASE SAVEPOINT import_row');
            if (e is StateError && e.message == 'duplicate_barcode') {
              reject(MarketPosRejectReason.barcodeTaken);
            } else {
              reject(
                MarketPosRejectReason.error,
                e is StateError ? e.message : e.toString(),
              );
            }
          }
        }
      });
      // تُحسب الدفعة بعد نجاح معاملتها فقط.
      inserted += partInserted;
      updated += partUpdated;
      stockRows += partStock;
      negativeZeroed += partNegative;
      rejections.addAll(partRejects);
      pendingNames.forEach((k, id) => byName.putIfAbsent(k, () => []).add(id));
      done += part.length;
      onProgress?.call(done, rows.length);
    }
    rejections.sort((a, b) => a.row.compareTo(b.row));
    onProgress?.call(rows.length, rows.length);

    // مرة واحدة للعملية كلها بدل مرة لكل مادة.
    CloudSyncService.instance.scheduleSyncSoon();
    if (inserted + updated > 0) {
      OwnerCommandCenterRefreshBridge.instance.invalidateSections([
        OwnerSectionIds.inventoryValue,
        OwnerSectionIds.inventoryShortages,
      ]);
      try {
        await BusinessAuditLogService.instance.record(
          eventType: 'product_import',
          entityType: 'product',
          entityId: 'market_pos',
          newValueJson: jsonEncode({
            'total': rows.length,
            'inserted': inserted,
            'updated': updated,
            'rejected': rejections.length,
            'categories': createdCategories,
          }),
          tenantId: tenantId,
        );
      } catch (_) {
        // السجل للمراجعة فقط: فشله لا يلغي استيراداً حُفظ.
      }
    }

    return MarketPosImportResult(
      total: rows.length,
      inserted: inserted,
      updated: updated,
      createdCategories: createdCategories,
      stockRowsImported: stockRows,
      negativeStockZeroed: negativeZeroed,
      rejections: rejections,
    );
  }
}

class _ValidRow {
  const _ValidRow({
    required this.rowNo,
    required this.barcode,
    required this.name,
    required this.nameKey,
    required this.price,
    required this.packLabel,
    required this.stock,
    required this.negativeStock,
    required this.category,
  });

  final int rowNo;
  final String barcode;
  final String name;
  final String nameKey;
  final double price;
  final String? packLabel;
  final double stock;
  final bool negativeStock;
  final String category;
}
