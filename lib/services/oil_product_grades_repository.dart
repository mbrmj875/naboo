import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

import '../models/fluid_grade_sale_option.dart';
import '../models/new_product_extra_unit.dart';
import '../models/oil_grade_pack_input.dart';
import '../models/product_variant_kind.dart';
import 'cloud_sync_service.dart';
import 'database_helper.dart';
import 'product_repository.dart';
import 'tenant_context_service.dart';

/// عائلات الزيت: منتج أب + لزوجات + أصناف مخزون فرعية.
class OilProductGradesRepository {
  OilProductGradesRepository._();
  static final OilProductGradesRepository instance =
      OilProductGradesRepository._();

  final DatabaseHelper _dbHelper = DatabaseHelper();
  final ProductRepository _products = ProductRepository();

  /// اسم يدل على زيت محرك: يبدأ بـ«زيت/دهن» أو فيه لزوجة مثل 5W-30.
  static final _oilName = RegExp(
    r'^\s*(زيت|دهن)(\s|$)|(^|[^0-9a-z])\d{1,2}\s*w\s*-?\s*\d{2}($|[^0-9])',
    caseSensitive: false,
  );
  static final _notEngineOil = RegExp(
    'هيدرو|هايدرو|hydraul|atf|دبل|مبرد|رادي|راديتر|رادياتر|كولانت|coolant|'
    'antifreeze|انتي ?فريز|فرامل|brake|ماء|مياه|منظف|cleaner|غسيل',
    caseSensitive: false,
  );

  /// صنف مفرد بنوع «لتر» يظهر في قائمة الزيوت فقط إذا كان اسمه اسم زيت
  /// (قرار المالك 2026-12-02): ملمّع الرادياتر وغيره باللتر ليس زيتاً.
  static bool isEngineOilName(String name) =>
      _oilName.hasMatch(name) && !_notEngineOil.hasMatch(name);

  Future<int> _tenantId() async {
    final t = TenantContextService.instance;
    if (!t.loaded) await t.load();
    return t.requireActiveTenantId();
  }

  /// درجات/لزوجات + عبوات البيع لكل صنف فرعي — لسلة البيع.
  Future<List<FluidGradeSaleOption>> listSaleOptionsForParent(
    int parentProductId,
  ) async {
    final tid = await _tenantId();
    final db = await _dbHelper.database;
    final grades = await listGradesForParent(parentProductId);
    final out = <FluidGradeSaleOption>[];

    for (final g in grades) {
      final linkedId = (g['linkedProductId'] as num?)?.toInt();
      if (linkedId == null || linkedId <= 0) continue;
      final vis = (g['viscosity'] ?? '').toString().trim();

      final prodRows = await db.query(
        'products',
        columns: ['sellPrice', 'qty'],
        where: _aliveProductWhere,
        whereArgs: [linkedId, tid],
        limit: 1,
      );
      if (prodRows.isEmpty) continue;
      final sell = (prodRows.first['sellPrice'] as num?)?.toDouble() ?? 0;
      final stock = (prodRows.first['qty'] as num?)?.toDouble() ?? 0;

      final packRows = await db.query(
        'product_unit_variants',
        where: 'productId = ? AND isActive = 1',
        whereArgs: [linkedId],
        orderBy: 'isDefault DESC, id ASC',
      );
      final packs = packRows
          .map(
            (r) => FluidPackSaleOption(
              unitVariantId: (r['id'] as num).toInt(),
              unitName: (r['unitName'] ?? '').toString(),
              unitSymbol: (r['unitSymbol'] ?? '').toString(),
              factorToBase: (r['factorToBase'] as num?)?.toDouble() ?? 1,
              sellPrice: (r['sellPrice'] as num?)?.toDouble(),
            ),
          )
          .toList();

      out.add(
        FluidGradeSaleOption(
          linkedProductId: linkedId,
          gradeLabel: vis.isEmpty ? '—' : vis,
          sellPerLiter: sell,
          stockLiters: stock,
          packs: packs,
        ),
      );
    }
    return out;
  }

  Future<List<Map<String, dynamic>>> listGradesForParent(
    int parentProductId,
  ) async {
    final tid = await _tenantId();
    final db = await _dbHelper.database;
    return db.query(
      'product_oil_grades',
      where: 'tenantId = ? AND parentProductId = ? AND deleted_at IS NULL',
      whereArgs: [tid, parentProductId],
      orderBy: 'sortOrder ASC, id ASC',
    );
  }

  /// منتج حيّ (جدول products لا يضمن عمود deleted_at على كل التثبيتات).
  static const String _aliveProductWhere =
      'id = ? AND tenantId = ? AND IFNULL(isActive, 1) = 1';

  Future<List<Map<String, dynamic>>> _listFamilyParentRows({
    required int tenantId,
    required int familyVariantKind,
    required int limit,
  }) async {
    final db = await _dbHelper.database;
    final byKind = await db.rawQuery(
      '''
      SELECT id, name FROM products
      WHERE tenantId = ?
        AND IFNULL(isActive, 1) = 1
        AND IFNULL(isService, 0) = 0
        AND IFNULL(variantKind, 0) = ?
      ORDER BY name COLLATE NOCASE
      LIMIT ?
      ''',
      [tenantId, familyVariantKind, limit],
    );
    if (byKind.isNotEmpty) return byKind;

    // احتياط: عائلات لها لزوجات مسجّلة لكن variantKind لم يُحفظ (تثبيتات قديمة).
    return db.rawQuery(
      '''
      SELECT DISTINCT p.id, p.name
      FROM products p
      INNER JOIN product_oil_grades og
        ON og.parentProductId = p.id
       AND og.tenantId = ?
       AND og.deleted_at IS NULL
      WHERE p.tenantId = ?
        AND IFNULL(p.isActive, 1) = 1
        AND IFNULL(p.isService, 0) = 0
        AND IFNULL(p.variantKind, 0) IN (0, ?)
      ORDER BY p.name COLLATE NOCASE
      LIMIT ?
      ''',
      [tenantId, tenantId, familyVariantKind, limit],
    );
  }

  /// أسطر للاختيار في بطاقة غيار الزيت (عائلات زيت + أصناف لتر مفردة).
  Future<List<OilPickLine>> listOilPickLines({int limit = 400}) async {
    return listPickLinesForFamilyKind(
      familyVariantKind: ProductVariantKind.oilFamily,
      limit: limit,
    );
  }

  /// عائلات الهيدروليك للبطاقة (درجات + أصناف مرتبطة).
  Future<List<OilPickLine>> listHydraulicPickLines({int limit = 400}) async {
    return listPickLinesForFamilyKind(
      familyVariantKind: ProductVariantKind.hydraulicFamily,
      limit: limit,
      includeLiterSingles: false,
    );
  }

  Future<List<OilPickLine>> listPickLinesForFamilyKind({
    required int familyVariantKind,
    int limit = 400,
    bool includeLiterSingles = true,
  }) async {
    final tid = await _tenantId();
    final db = await _dbHelper.database;
    await _dbHelper.ensureOilProductGradesSchema(db);

    final out = <OilPickLine>[];
    final parents = await _listFamilyParentRows(
      tenantId: tid,
      familyVariantKind: familyVariantKind,
      limit: limit,
    );

    for (final p in parents) {
      final parentId = (p['id'] as num).toInt();
      final parentName = (p['name'] ?? '').toString();
      final grades = await listGradesForParent(parentId);
      for (final g in grades) {
        final linkedId = (g['linkedProductId'] as num?)?.toInt();
        if (linkedId == null || linkedId <= 0) continue;
        final vis = (g['viscosity'] ?? '').toString();
        final packs = await _listPackUnitsForProduct(linkedId);
        final sell = await _sellPriceForProduct(linkedId);
        out.add(
          OilPickLine(
            parentProductId: parentId,
            parentName: parentName,
            gradeId: (g['id'] as num).toInt(),
            viscosity: vis,
            linkedProductId: linkedId,
            packs: packs,
            sellPerLiterIqd: sell,
          ),
        );
      }
    }

    if (includeLiterSingles) {
      final singles = await db.rawQuery(
        '''
        SELECT id, name FROM products
        WHERE tenantId = ?
          AND IFNULL(isActive, 1) = 1
          AND IFNULL(isService, 0) = 0
          AND IFNULL(trackInventory, 1) != 0
          AND IFNULL(stockBaseKind, 0) = 3
          AND IFNULL(variantKind, 0) = 0
          AND (parentProductId IS NULL OR parentProductId <= 0)
        ORDER BY name COLLATE NOCASE
        LIMIT ?
        ''',
        [tid, limit],
      );
      for (final r in singles) {
        if (!isEngineOilName((r['name'] ?? '').toString())) continue;
        final pid = (r['id'] as num).toInt();
        out.add(
          OilPickLine(
            parentProductId: null,
            parentName: (r['name'] ?? '').toString(),
            gradeId: null,
            viscosity: '',
            linkedProductId: pid,
            packs: await _listPackUnitsForProduct(pid),
            sellPerLiterIqd: await _sellPriceForProduct(pid),
          ),
        );
      }
    }
    return out;
  }

  Future<double?> _sellPriceForProduct(int productId) async {
    final tid = await _tenantId();
    final db = await _dbHelper.database;
    final rows = await db.query(
      'products',
      columns: ['sellPrice'],
      where: _aliveProductWhere,
      whereArgs: [productId, tid],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return (rows.first['sellPrice'] as num?)?.toDouble();
  }

  Future<List<OilPackUnit>> _listPackUnitsForProduct(int productId) async {
    final db = await _dbHelper.database;
    final rows = await db.query(
      'product_unit_variants',
      where: 'productId = ? AND isActive = 1',
      whereArgs: [productId],
      orderBy: 'isDefault DESC, id ASC',
    );
    return rows
        .map(
          (r) => OilPackUnit(
            unitName: (r['unitName'] ?? '').toString(),
            unitSymbol: (r['unitSymbol'] ?? '').toString(),
            factorToBase: (r['factorToBase'] as num?)?.toDouble() ?? 1,
            sellPrice: (r['sellPrice'] as num?)?.toDouble(),
          ),
        )
        .toList();
  }

  /// مفتاح مقارنة اللزوجة: 10W-40 و10w40 و« 10W 40 » واحدة.
  static String viscosityKey(String s) => s
      .toUpperCase()
      .replaceAll(RegExp(r'[\s\-_]'), '')
      .replaceFirst(RegExp(r'^ISOVG'), '');

  /// يرمي `viscosity_duplicate:<اللزوجة>` إن تكررت لزوجة في القائمة.
  static void assertUniqueViscosities(Iterable<String> list) {
    final seen = <String>{};
    for (final v in list) {
      final k = viscosityKey(v);
      if (k.isEmpty) continue;
      if (!seen.add(k)) throw StateError('viscosity_duplicate:${v.trim()}');
    }
  }

  Future<int> createHydraulicFamily({
    required String familyName,
    required List<OilGradeInput> grades,
    int? categoryId,
    int? brandId,
    int? warehouseId,
    double lowStockThreshold = 0,
  }) => createFluidFamily(
    variantKind: ProductVariantKind.hydraulicFamily,
    familyName: familyName,
    grades: grades,
    categoryId: categoryId,
    brandId: brandId,
    warehouseId: warehouseId,
    lowStockThreshold: lowStockThreshold,
  );

  Future<int> createOilFamily({
    required String familyName,
    required List<OilGradeInput> grades,
    int? categoryId,
    int? brandId,
    int? warehouseId,
    double lowStockThreshold = 0,
  }) => createFluidFamily(
    variantKind: ProductVariantKind.oilFamily,
    familyName: familyName,
    grades: grades,
    categoryId: categoryId,
    brandId: brandId,
    warehouseId: warehouseId,
    lowStockThreshold: lowStockThreshold,
  );

  Future<int> createFluidFamily({
    required int variantKind,
    required String familyName,
    required List<OilGradeInput> grades,
    int? categoryId,
    int? brandId,
    int? warehouseId,
    double lowStockThreshold = 0,
  }) async {
    final name = familyName.trim();
    if (name.isEmpty) throw StateError('family_name_required');
    if (grades.isEmpty) throw StateError('oil_grade_required');

    assertUniqueViscosities(grades.map((g) => g.viscosity));

    final tid = await _tenantId();
    final now = DateTime.now().toUtc().toIso8601String();
    final db = await _dbHelper.database;

    // دفعة واحدة: إن فشلت لزوجة لا تبقى عائلة ناقصة على الجهاز.
    final parentId = await db.transaction<int>((txn) async {
      final id = await _products.insertProductComplete(
        name: name,
        tenantId: tid,
        buyPrice: 0,
        sellPrice: 0,
        qty: 0,
        lowStockThreshold: 0,
        trackInventory: 0,
        stockBaseKind: 3,
        variantKind: variantKind,
        categoryId: categoryId,
        brandId: brandId,
        warehouseId: warehouseId,
        inTransaction: txn,
      );
      await _insertGrades(
        exec: txn,
        parentId: id,
        familyName: name,
        grades: grades,
        tid: tid,
        now: now,
        categoryId: categoryId,
        brandId: brandId,
        warehouseId: warehouseId,
        lowStockThreshold: lowStockThreshold,
        sortStart: 0,
      );
      return id;
    });
    CloudSyncService.instance.scheduleSyncSoon();
    return parentId;
  }

  /// عائلة نشطة بهذا الاسم ونوعها (زيت/هيدروليك)، إن وُجدت: لا تُنشأ عائلة
  /// ثانية بالاسم نفسه بل تُضاف اللزوجات إليها (قرار المالك 2026-12-16).
  Future<int?> findFamilyIdByName({
    required int variantKind,
    required String familyName,
  }) async {
    final name = familyName.trim();
    if (name.isEmpty) return null;
    final tid = await _tenantId();
    final db = await _dbHelper.database;
    final rows = await db.rawQuery(
      '''
      SELECT id FROM products
      WHERE tenantId = ? AND IFNULL(isActive, 1) = 1
        AND IFNULL(variantKind, 0) = ?
        AND LOWER(TRIM(name)) = LOWER(?)
      ORDER BY id ASC
      LIMIT 1
      ''',
      [tid, variantKind, name],
    );
    return rows.isEmpty ? null : (rows.first['id'] as num?)?.toInt();
  }

  /// يضيف لزوجات/درجات جديدة إلى عائلة موجودة دون أن يمس ما فيها (قائمة
  /// المشتريات). يعيد رقم صنف المخزون لكل لزوجة بالترتيب.
  Future<List<int>> addGradesToFamily({
    required int parentProductId,
    required List<OilGradeInput> grades,
    int? warehouseId,
  }) async {
    if (grades.isEmpty) return const [];
    final tid = await _tenantId();
    final db = await _dbHelper.database;
    final parent = await db.query(
      'products',
      columns: ['name', 'categoryId', 'brandId', 'lowStockThreshold'],
      where: 'id = ?',
      whereArgs: [parentProductId],
      limit: 1,
    );
    if (parent.isEmpty) throw StateError('family_not_found');
    final existing = await listGradesForParent(parentProductId);
    assertUniqueViscosities(grades.map((g) => g.viscosity));
    for (final g in grades) {
      final k = viscosityKey(g.viscosity);
      if (existing.any((e) => viscosityKey('${e['viscosity']}') == k)) {
        throw StateError('viscosity_duplicate:${g.viscosity.trim()}');
      }
    }
    return _insertGrades(
      parentId: parentProductId,
      familyName: (parent.first['name'] ?? '').toString().trim(),
      grades: grades,
      tid: tid,
      now: DateTime.now().toUtc().toIso8601String(),
      categoryId: (parent.first['categoryId'] as num?)?.toInt(),
      brandId: (parent.first['brandId'] as num?)?.toInt(),
      warehouseId: warehouseId,
      lowStockThreshold:
          (parent.first['lowStockThreshold'] as num?)?.toDouble() ?? 0,
      sortStart: existing.length,
    );
  }

  /// للاستيراد: منتج العائلة الأب داخل معاملة المستدعي، كما في
  /// [createFluidFamily] تماماً (بلا مخزون، لتر، نوع العائلة).
  Future<int> insertFamilyParentInTxn(
    DatabaseExecutor txn, {
    required int variantKind,
    required String familyName,
    required int tenantId,
    int? categoryId,
    int? brandId,
  }) {
    final name = familyName.trim();
    if (name.isEmpty) throw StateError('family_name_required');
    return _products.insertProductComplete(
      name: name,
      tenantId: tenantId,
      buyPrice: 0,
      sellPrice: 0,
      qty: 0,
      lowStockThreshold: 0,
      trackInventory: 0,
      stockBaseKind: 3,
      variantKind: variantKind,
      categoryId: categoryId,
      brandId: brandId,
      inTransaction: txn,
    );
  }

  /// للاستيراد: لزوجات جديدة في عائلة داخل معاملة المستدعي، بنفس حفظ شاشة
  /// «إضافة منتج» ([_insertGrades]). يعيد صنف المخزون لكل لزوجة.
  Future<List<int>> insertGradesInTxn(
    DatabaseExecutor txn, {
    required int parentId,
    required String familyName,
    required List<OilGradeInput> grades,
    required int tenantId,
    int? categoryId,
    int? brandId,
  }) async {
    final order = await txn.rawQuery(
      'SELECT COUNT(*) AS c FROM product_oil_grades WHERE parentProductId = ?',
      [parentId],
    );
    return _insertGrades(
      parentId: parentId,
      familyName: familyName.trim(),
      grades: grades,
      tid: tenantId,
      now: DateTime.now().toUtc().toIso8601String(),
      categoryId: categoryId,
      brandId: brandId,
      lowStockThreshold: 0,
      sortStart: (order.first['c'] as num?)?.toInt() ?? 0,
      exec: txn,
    );
  }

  /// يحوّل منتجاً مفرداً إلى لزوجة/درجة في عائلة زيت أو هيدروليك في مكانه
  /// (قرار المالك 2026-12-02): العائلة بالاسم إن وُجدت، وإلا تُنشأ بتصنيفه
  /// وماركته. يبقى المنتج نفسه بمخزونه وباركوده ومبيعاته ويصير باللتر.
  /// يعيد رقم العائلة.
  Future<int> convertSingleToGrade({
    required int productId,
    required int variantKind,
    required String familyName,
    required String viscosity,
  }) async {
    final family = familyName.trim();
    final vis = viscosity.trim();
    if (family.isEmpty) throw StateError('family_name_required');
    if (vis.isEmpty) throw StateError('viscosity_required');
    final tid = await _tenantId();
    final db = await _dbHelper.database;
    await _dbHelper.ensureOilProductGradesSchema(db);
    late int parentId;
    await db.transaction((txn) async {
      final rows = await txn.query(
        'products',
        columns: [
          'variantKind',
          'parentProductId',
          'isService',
          'categoryId',
          'brandId',
        ],
        where: _aliveProductWhere,
        whereArgs: [productId, tid],
        limit: 1,
      );
      if (rows.isEmpty) throw StateError('product_not_found');
      final p = rows.first;
      if (((p['variantKind'] as num?)?.toInt() ?? 0) != 0 ||
          ((p['parentProductId'] as num?)?.toInt() ?? 0) > 0 ||
          ((p['isService'] as num?)?.toInt() ?? 0) == 1) {
        throw StateError('not_single_product');
      }
      String key(String s) =>
          s.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
      String vKey(String s) => s
          .toUpperCase()
          .replaceAll(RegExp(r'[\s\-_]'), '')
          .replaceFirst(RegExp(r'^ISOVG'), '');
      int? found;
      final parents = await txn.query(
        'products',
        columns: ['id', 'name'],
        where: 'tenantId = ? AND variantKind = ? AND IFNULL(isActive, 1) = 1',
        whereArgs: [tid, variantKind],
      );
      for (final r in parents) {
        if (key('${r['name']}') == key(family)) {
          found = (r['id'] as num).toInt();
          break;
        }
      }
      if (found != null) {
        final grades = await txn.rawQuery(
          'SELECT g.viscosity FROM product_oil_grades g JOIN products c '
          'ON c.id = g.linkedProductId WHERE g.parentProductId = ? '
          'AND g.deleted_at IS NULL AND IFNULL(c.isActive, 1) = 1',
          [found],
        );
        if (grades.any((g) => vKey('${g['viscosity']}') == vKey(vis))) {
          throw StateError('viscosity_exists');
        }
      }
      parentId =
          found ??
          await insertFamilyParentInTxn(
            txn,
            variantKind: variantKind,
            familyName: family,
            tenantId: tid,
            categoryId: (p['categoryId'] as num?)?.toInt(),
            brandId: (p['brandId'] as num?)?.toInt(),
          );
      await _products.linkAsFluidGradeInTxn(
        txn,
        productId: productId,
        tenantId: tid,
        name: '$family — $vis',
        parentProductId: parentId,
      );
      final order = await txn.rawQuery(
        'SELECT COUNT(*) AS c FROM product_oil_grades WHERE parentProductId = ?',
        [parentId],
      );
      final now = DateTime.now().toUtc().toIso8601String();
      await txn.insert('product_oil_grades', {
        'tenantId': tid,
        'parentProductId': parentId,
        'viscosity': vis,
        'linkedProductId': productId,
        'sortOrder': (order.first['c'] as num?)?.toInt() ?? 0,
        'createdAt': now,
        'updatedAt': now,
        'global_id': const Uuid().v4(),
      });
    });
    return parentId;
  }

  Future<List<int>> _insertGrades({
    DatabaseExecutor? exec,
    required int parentId,
    required String familyName,
    required List<OilGradeInput> grades,
    required int tid,
    required String now,
    int? categoryId,
    int? brandId,
    int? warehouseId,
    required double lowStockThreshold,
    required int sortStart,
  }) async {
    final ids = <int>[];
    final DatabaseExecutor db = exec ?? await _dbHelper.database;
    for (var i = 0; i < grades.length; i++) {
      final g = grades[i];
      final vis = g.viscosity.trim();
      if (vis.isEmpty) throw StateError('viscosity_required');

      final extraPacks = g.packs.where((p) {
        final n = p.unitName.trim().toLowerCase();
        return n != 'لتر' && n != 'l';
      }).toList();
      final extra = <OilGradePackInput>[
        OilGradePackInput(
          unitName: 'لتر',
          unitSymbol: 'L',
          factorToBase: 1,
          sellPrice: g.sellPrice > 0 ? g.sellPrice : null,
        ),
        ...extraPacks,
      ].map(_toNewProductExtraUnit).toList();

      final linkedId = await _products.insertProductComplete(
        name: '$familyName — $vis',
        tenantId: tid,
        buyPrice: g.buyPrice,
        sellPrice: g.sellPrice,
        minSellPrice: g.minSellPrice,
        qty: g.openingQtyLiters < 0 ? 0 : g.openingQtyLiters,
        lowStockThreshold: g.lowStockThreshold ?? lowStockThreshold,
        trackInventory: 1,
        stockBaseKind: 3,
        variantKind: ProductVariantKind.none,
        parentProductId: parentId,
        barcode: g.barcode,
        categoryId: categoryId,
        brandId: brandId,
        warehouseId: warehouseId,
        extraUnits: extra,
        markupPercent: g.markupPercent,
        inTransaction: exec,
      );

      await db.insert('product_oil_grades', {
        'tenantId': tid,
        'parentProductId': parentId,
        'viscosity': vis,
        'linkedProductId': linkedId,
        'sortOrder': sortStart + i,
        'createdAt': now,
        'updatedAt': now,
        'global_id': const Uuid().v4(),
      });
      ids.add(linkedId);
    }
    return ids;
  }

  /// تحميل لزوجات/درجات العائلة للتعديل (مع أصناف المخزون المرتبطة).
  Future<List<FluidGradeEditSnapshot>> loadGradeSnapshotsForParent(
    int parentProductId,
  ) async {
    final grades = await listGradesForParent(parentProductId);
    final out = <FluidGradeEditSnapshot>[];
    for (final g in grades) {
      final gradeId = (g['id'] as num?)?.toInt() ?? 0;
      final linkedId = (g['linkedProductId'] as num?)?.toInt() ?? 0;
      if (gradeId <= 0 || linkedId <= 0) continue;
      final vis = (g['viscosity'] ?? '').toString().trim();
      final tid = await _tenantId();
      final db = await _dbHelper.database;
      final prodRows = await db.query(
        'products',
        columns: [
          'buyPrice',
          'sellPrice',
          'minSellPrice',
          'qty',
          'barcode',
          'lowStockThreshold',
          'markupPercent',
        ],
        where: _aliveProductWhere,
        whereArgs: [linkedId, tid],
        limit: 1,
      );
      if (prodRows.isEmpty) continue;
      final pr = prodRows.first;
      final packs = <OilGradePackInput>[];
      final packRows = await db.query(
        'product_unit_variants',
        where: 'productId = ? AND isActive = 1 AND IFNULL(isDefault, 0) = 0',
        whereArgs: [linkedId],
        orderBy: 'id ASC',
      );
      for (final r in packRows) {
        final un = (r['unitName'] ?? '').toString().trim();
        if (un.isEmpty) continue;
        final n = un.toLowerCase();
        if (n == 'لتر' || n == 'l') continue;
        packs.add(
          OilGradePackInput(
            unitName: un,
            unitSymbol: (r['unitSymbol'] ?? '').toString().trim().isEmpty
                ? null
                : (r['unitSymbol'] ?? '').toString(),
            factorToBase: (r['factorToBase'] as num?)?.toDouble() ?? 1,
            barcode: (r['barcode'] ?? '').toString().trim().isEmpty
                ? null
                : (r['barcode'] ?? '').toString(),
            sellPrice: (r['sellPrice'] as num?)?.toDouble(),
            minSellPrice: (r['minSellPrice'] as num?)?.toDouble(),
          ),
        );
      }
      out.add(
        FluidGradeEditSnapshot(
          gradeRowId: gradeId,
          linkedProductId: linkedId,
          input: OilGradeInput(
            viscosity: vis,
            openingQtyLiters: (pr['qty'] as num?)?.toDouble() ?? 0,
            buyPrice: (pr['buyPrice'] as num?)?.toDouble() ?? 0,
            sellPrice: (pr['sellPrice'] as num?)?.toDouble() ?? 0,
            minSellPrice: (pr['minSellPrice'] as num?)?.toDouble(),
            barcode: (pr['barcode'] ?? '').toString().trim().isEmpty
                ? null
                : (pr['barcode'] ?? '').toString(),
            packs: packs,
            lowStockThreshold:
                (pr['lowStockThreshold'] as num?)?.toDouble() ?? 0,
            markupPercent: (pr['markupPercent'] as num?)?.toDouble(),
            hasMarkup: true,
          ),
        ),
      );
    }
    return out;
  }

  Future<void> updateFluidFamily({
    required int parentProductId,
    required String familyName,
    required List<OilGradeInput> grades,
    double lowStockThreshold = 0,
  }) async {
    final name = familyName.trim();
    if (name.isEmpty) throw StateError('family_name_required');
    if (grades.isEmpty) throw StateError('oil_grade_required');
    assertUniqueViscosities(grades.map((g) => g.viscosity));

    final tid = await _tenantId();
    final db = await _dbHelper.database;
    final now = DateTime.now().toUtc().toIso8601String();

    final parentRows = await db.query(
      'products',
      columns: ['variantKind', 'categoryId', 'brandId'],
      where: _aliveProductWhere,
      whereArgs: [parentProductId, tid],
      limit: 1,
    );
    if (parentRows.isEmpty) throw StateError('parent_not_found');
    if (!ProductVariantKind.isFluidFamilyParent(parentRows.first)) {
      throw StateError('not_fluid_family_parent');
    }
    final categoryId = (parentRows.first['categoryId'] as num?)?.toInt();
    final brandId = (parentRows.first['brandId'] as num?)?.toInt();

    await _products.updateProductBasic(
      productId: parentProductId,
      name: name,
      buyPrice: 0,
      sellPrice: 0,
      minSellPrice: 0,
      qty: 0,
      lowStockThreshold: 0,
      trackInventory: false,
      stockBaseKind: 3,
    );

    final existing = await listGradesForParent(parentProductId);
    final keptLinked = <int>{};

    for (var i = 0; i < grades.length; i++) {
      final g = grades[i];
      final vis = g.viscosity.trim();
      if (vis.isEmpty) throw StateError('viscosity_required');

      Map<String, dynamic>? match;
      for (final row in existing) {
        if ((row['viscosity'] ?? '').toString().trim().toLowerCase() ==
            vis.toLowerCase()) {
          match = row;
          break;
        }
      }

      final extraPacks = g.packs.where((p) {
        final n = p.unitName.trim().toLowerCase();
        return n != 'لتر' && n != 'l';
      }).toList();
      final extra = <OilGradePackInput>[
        OilGradePackInput(
          unitName: 'لتر',
          unitSymbol: 'L',
          factorToBase: 1,
          sellPrice: g.sellPrice > 0 ? g.sellPrice : null,
        ),
        ...extraPacks,
      ].map(_toNewProductExtraUnit).toList();

      int linkedId;
      if (match != null) {
        linkedId = (match['linkedProductId'] as num).toInt();
        keptLinked.add(linkedId);
        await _products.updateProductBasic(
          productId: linkedId,
          name: '$name — $vis',
          barcode: g.barcode,
          buyPrice: g.buyPrice,
          sellPrice: g.sellPrice,
          minSellPrice: g.minSellPrice ?? g.buyPrice,
          // تعديل العائلة لا يغيّر رصيد لزوجة موجودة (ع-4، ق-8).
          qty: null,
          lowStockThreshold: g.lowStockThreshold ?? lowStockThreshold,
          trackInventory: true,
          stockBaseKind: 3,
          writeMarkupPercent: g.hasMarkup,
          markupPercent: g.markupPercent,
        );
        await _syncLinkedProductSaleUnits(
          productId: linkedId,
          sellPerLiter: g.sellPrice,
          minSellPerLiter: g.minSellPrice ?? g.buyPrice,
          extraUnits: extra,
        );
        final gradeId = (match['id'] as num?)?.toInt() ?? 0;
        if (gradeId > 0) {
          await db.update(
            'product_oil_grades',
            {'viscosity': vis, 'sortOrder': i, 'updatedAt': now},
            where: 'id = ? AND tenantId = ?',
            whereArgs: [gradeId, tid],
          );
        }
      } else {
        linkedId = await _products.insertProductComplete(
          name: '$name — $vis',
          tenantId: tid,
          buyPrice: g.buyPrice,
          sellPrice: g.sellPrice,
          minSellPrice: g.minSellPrice,
          qty: g.openingQtyLiters < 0 ? 0 : g.openingQtyLiters,
          lowStockThreshold: g.lowStockThreshold ?? lowStockThreshold,
          trackInventory: 1,
          stockBaseKind: 3,
          variantKind: ProductVariantKind.none,
          parentProductId: parentProductId,
          barcode: g.barcode,
          categoryId: categoryId,
          brandId: brandId,
          extraUnits: extra,
          markupPercent: g.markupPercent,
        );
        keptLinked.add(linkedId);
        await db.insert('product_oil_grades', {
          'tenantId': tid,
          'parentProductId': parentProductId,
          'viscosity': vis,
          'linkedProductId': linkedId,
          'sortOrder': i,
          'createdAt': now,
          'updatedAt': now,
          'global_id': const Uuid().v4(),
        });
      }
    }

    for (final g in existing) {
      final lid = (g['linkedProductId'] as num?)?.toInt() ?? 0;
      if (lid <= 0 || keptLinked.contains(lid)) continue;
      await _products.deactivateProduct(lid);
      final gradeId = (g['id'] as num?)?.toInt() ?? 0;
      if (gradeId > 0) {
        await db.update(
          'product_oil_grades',
          {'deleted_at': now, 'updatedAt': now},
          where: 'id = ? AND tenantId = ?',
          whereArgs: [gradeId, tid],
        );
      }
    }
  }

  Future<void> _syncLinkedProductSaleUnits({
    required int productId,
    required double sellPerLiter,
    required double minSellPerLiter,
    required List<NewProductExtraUnit> extraUnits,
  }) async {
    final db = await _dbHelper.database;
    final rows = await db.query(
      'product_unit_variants',
      where: 'productId = ? AND isActive = 1',
      whereArgs: [productId],
    );
    for (final r in rows) {
      final id = (r['id'] as num?)?.toInt() ?? 0;
      if (id <= 0) continue;
      final isDef = ((r['isDefault'] as num?)?.toInt() ?? 0) == 1;
      if (isDef) {
        await _products.updateProductUnitVariant(
          id: id,
          unitName: (r['unitName'] ?? 'لتر').toString(),
          unitSymbol: (r['unitSymbol'] ?? 'L').toString(),
          factorToBase: 1,
          sellPrice: sellPerLiter,
          minSellPrice: minSellPerLiter,
        );
      } else {
        // جدول الوحدات بلا عمود updatedAt: كتابته كانت توقف تعديل العائلة.
        await db.update(
          'product_unit_variants',
          {'isActive': 0},
          where: 'id = ?',
          whereArgs: [id],
        );
      }
    }
    for (final u in extraUnits) {
      if (u.unitName.trim().isEmpty) continue;
      final n = u.unitName.trim().toLowerCase();
      if (n == 'لتر' || n == 'l') continue;
      if (!(u.factorToBase > 0)) continue;
      await _products.insertProductUnitVariant(
        productId: productId,
        unitName: u.unitName,
        unitSymbol: u.unitSymbol,
        factorToBase: u.factorToBase,
        barcode: u.barcode,
        sellPrice: u.sellPrice,
        minSellPrice: u.minSellPrice,
        isDefault: false,
      );
    }
  }

  NewProductExtraUnit _toNewProductExtraUnit(OilGradePackInput u) {
    return NewProductExtraUnit(
      unitName: u.unitName,
      unitSymbol: u.unitSymbol,
      factorToBase: u.factorToBase,
      barcode: u.barcode,
      sellPrice: u.sellPrice,
      minSellPrice: u.minSellPrice,
    );
  }
}

/// لزوجة/درجة محمّلة للتعديل.
class FluidGradeEditSnapshot {
  const FluidGradeEditSnapshot({
    required this.gradeRowId,
    required this.linkedProductId,
    required this.input,
  });

  final int gradeRowId;
  final int linkedProductId;
  final OilGradeInput input;
}

class OilPackUnit {
  const OilPackUnit({
    required this.unitName,
    required this.unitSymbol,
    required this.factorToBase,
    this.sellPrice,
  });

  final String unitName;
  final String unitSymbol;
  final double factorToBase;
  final double? sellPrice;

  String get displayLabel {
    if ((factorToBase - 1).abs() < 1e-9) return unitName;
    final n = factorToBase % 1 == 0
        ? factorToBase.toInt().toString()
        : factorToBase.toStringAsFixed(2);
    return '$unitName ($n لتر)';
  }
}

class OilPickLine {
  const OilPickLine({
    required this.parentProductId,
    required this.parentName,
    required this.gradeId,
    required this.viscosity,
    required this.linkedProductId,
    required this.packs,
    this.sellPerLiterIqd,
  });

  final int? parentProductId;
  final String parentName;
  final int? gradeId;
  final String viscosity;
  final int linkedProductId;
  final List<OilPackUnit> packs;
  final double? sellPerLiterIqd;

  String get lineTitle =>
      viscosity.isEmpty ? parentName : '$parentName · $viscosity';
}

/// صنف زيت المخزن المطابق لاسم ولزوجة مكتوبين في بطاقة سابقة: الاسم واللزوجة
/// معاً أولاً، ثم الاسم وحده (فتُختار العائلة على الأقل). المسافات وحالة
/// الأحرف لا تهم. null إن لم يطابق شيء.
OilPickLine? matchOilPickLineByName(
  List<OilPickLine> lines, {
  required String name,
  String? viscosity,
}) {
  String norm(String s) =>
      s.trim().toLowerCase().replaceAll(RegExp(r'\s+'), '');
  final n = norm(name);
  if (n.isEmpty) return null;
  final v = norm(viscosity ?? '');
  OilPickLine? byName;
  for (final l in lines) {
    if (norm(l.parentName) != n) continue;
    if (v.isNotEmpty && norm(l.viscosity) == v) return l;
    byName ??= l;
  }
  return byName;
}
