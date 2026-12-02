// خطة الاستيراد، المرحلة 1: المعاينة ثم الحفظ ثم التراجع، على قاعدة حقيقية.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/import/column_mapper.dart';
import 'package:naboo/import/committer.dart';
import 'package:naboo/import/entity_schema.dart';
import 'package:naboo/import/product_preview.dart';
import 'package:naboo/import/raw_table.dart';
import 'package:naboo/import/sources/import_file_reader.dart';
import 'package:naboo/import/staging_store.dart';
import 'package:naboo/import/undo.dart';
import 'package:naboo/services/database_helper.dart';
import 'package:naboo/services/product_repository.dart';
import 'package:naboo/services/stock/stock_engine.dart';
import 'package:naboo/services/stock_ledger.dart';
import 'package:naboo/services/sync_tables.dart';
import 'package:naboo/services/tenant_context.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:naboo/services/oil_product_grades_repository.dart';
import 'package:naboo/utils/iqd_money.dart';
import 'package:naboo/verticals/oil_change/models/oil_change_filter_kind.dart';
import 'package:naboo/verticals/oil_change/services/oil_change_filter_catalog_repository.dart';
import 'package:naboo/verticals/oil_change/services/oil_filter_stock_catalog.dart';

import '../oil_change/helpers/oil_change_test_harness.dart';

void main() {
  setUpAll(() async {
    initOilChangeTestEnvironment();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'http://127.0.0.1:9',
      anonKey: 'offline-test',
      authOptions: const FlutterAuthClientOptions(
        localStorage: EmptyLocalStorage(),
        autoRefreshToken: false,
      ),
    );
  });

  late OilChangeTestHarness h;
  late int tenantId;

  setUp(() async {
    TenantContext.instance.set('import-engine-test');
    addTearDown(TenantContext.instance.clear);
    h = OilChangeTestHarness.instance;
    await h.reset();
    await h.configureHybrid();
    await DatabaseHelper().runStartupCriticalMigrations();
    tenantId = await h.tenantId();
  });

  RawTable sheet(List<List<String?>> rows) => RawTable.fromGrid('ورقة', [
    [
      'اسم المادة',
      'الباركود',
      'سعر الشراء',
      'سعر البيع',
      'الكمية',
      'القسم',
      'العبوة',
    ],
    ...rows,
  ]);

  Future<ImportPreview> preview(
    RawTable t, {
    ImportPolicy policy = const ImportPolicy(),
  }) async => ProductPreviewBuilder.build(
    db: await h.database,
    table: t,
    mapping: ColumnMapper.suggest(t),
    tenantId: tenantId,
    policy: policy,
  );

  Future<ImportCommitResult> commit(ImportPreview p) => ProductImportCommitter()
      .commit(p, tenantId: tenantId, fileName: 'test.xlsx');

  Future<Map<String, Object?>> product(String name) async {
    final db = await h.database;
    final r = await db.query('products', where: 'name = ?', whereArgs: [name]);
    expect(r, hasLength(1), reason: name);
    return r.first;
  }

  Future<List<Map<String, Object?>>> ledger(String gid) async {
    final db = await h.database;
    return db.query(
      StockLedger.table,
      where: 'product_global_id = ?',
      whereArgs: [gid],
      orderBy: 'created_at',
    );
  }

  test('جداول الاستيراد محلية لا تُزامن', () {
    for (final t in [
      ImportStagingStore.batches,
      ImportStagingStore.rows,
      ImportStagingStore.templates,
    ]) {
      expect(SyncTables.isSynced(t), isFalse, reason: t);
    }
  });

  test('المعاينة لا تكتب شيئاً، وتعطي كل سطر حكمه وسببه', () async {
    final db = await h.database;
    final before = (await db.rawQuery(
      'SELECT COUNT(*) c FROM products',
    )).first['c'];
    final p = await preview(
      sheet([
        [
          'زيت موبيل 1',
          '6281001',
          '25,000',
          '32,000',
          '12',
          'زيوت',
          'كارتون 4',
        ],
        ['زيت مكرر', '6281001', null, '30000', '5', 'زيوت', null],
        [null, '6281002', null, '1000', null, null, null],
        ['بلا سعر', '6281003', null, null, null, null, null],
        ['سعر نص', '6281004', null, 'غالي', null, null, null],
        ['بيع تحت الشراء', '6281005', '5000', '4000', '1', null, null],
        ['سالب', '6281006', null, '1.500', '-3', null, null],
      ]),
    );
    expect(
      (await db.rawQuery('SELECT COUNT(*) c FROM products')).first['c'],
      before,
    );
    // ينجح الاستيراد دائماً: يُرفض فقط ما ليس مادة (بلا اسم).
    expect(p.rows.map((r) => r.action).toList(), [
      PreviewAction.insert,
      PreviewAction.insert,
      PreviewAction.reject,
      PreviewAction.insert,
      PreviewAction.insert,
      PreviewAction.insert,
      PreviewAction.insert,
    ]);
    expect(p.rows.map((r) => r.reject).whereType<RejectReason>().toList(), [
      RejectReason.noName,
    ]);
    expect(p.rows[1].draft!.barcode, isEmpty);
    expect(
      p.rows[1].warnings,
      contains(PreviewWarning.barcodeDroppedDuplicate),
    );
    expect(p.rows[3].draft!.sellPrice, 0);
    expect(p.rows[3].warnings, contains(PreviewWarning.noPriceZero));
    expect(p.rows[4].warnings, contains(PreviewWarning.noPriceZero));
    expect(p.rows[0].draft!.pack!.factor, 4);
    expect(p.rows[0].draft!.buyPrice, 25000);
    expect(p.rows[5].warnings, contains(PreviewWarning.sellBelowBuy));
    expect(
      p.rows[6].warnings,
      containsAll([
        PreviewWarning.ambiguousNumber,
        PreviewWarning.negativeQtyZeroed,
      ]),
    );
    expect(p.rows[6].draft!.sellPrice, 1500);
    expect(p.rows[6].draft!.qty, 0);
  });

  test(
    'الحفظ: معرّف عام، الكمية حركة «استيراد» برقم الدفعة، العبوة وحدة بيع، ولا تضاعف',
    () async {
      final p = await preview(
        sheet([
          [
            'زيت موبيل 1',
            '6281001',
            '25000',
            '32000',
            '12',
            'زيوت',
            'كارتون 4',
          ],
          ['فلتر هواء', null, null, '8000', '0', 'فلاتر', null],
        ]),
      );
      final r = await commit(p);
      expect(r.inserted, 2);
      expect(r.createdCategories, 2);

      final oil = await product('زيت موبيل 1');
      final gid = oil['global_id'] as String;
      expect(gid, isNotEmpty);
      expect((oil['qty'] as num).toDouble(), 12);
      expect((oil['buyPrice'] as num).toDouble(), 25000);
      expect(oil['buyConversionLabel'], 'كارتون: 4');

      final moves = await ledger(gid);
      expect(moves, hasLength(1));
      expect(moves.single['kind'], StockMoveKind.importIn);
      expect(moves.single['ref'], 'import:${r.batchId}');
      expect((moves.single['delta'] as num).toDouble(), 12);

      final db = await h.database;
      await StockLedger.ensureOpenings(db);
      await StockLedger.ensureOpenings(db);
      await StockLedger.recompute(db);
      expect(((await product('زيت موبيل 1'))['qty'] as num).toDouble(), 12);
      final opening = await db.query(
        StockLedger.table,
        where: 'global_id = ?',
        whereArgs: [StockLedger.openingId(gid)],
      );
      expect(opening.where((o) => ((o['delta'] as num?) ?? 0) != 0), isEmpty);

      final units = await db.query(
        'product_unit_variants',
        where: 'productId = ?',
        whereArgs: [oil['id']],
        orderBy: 'factorToBase',
      );
      expect(units.map((u) => (u['factorToBase'] as num).toDouble()), [1, 4]);

      final logged = await db.query(
        ImportStagingStore.rows,
        where: 'batch_id = ?',
        whereArgs: [r.batchId],
      );
      expect(logged, hasLength(2));
    },
  );

  test(
    'مادة موجودة: السعر يتحدث والاسم والكمية لا تُمس، ومادة بلا باركود تأخذ الباركود',
    () async {
      final repo = ProductRepository();
      final dot4 = await repo.insertProductComplete(
        name: 'زيت فرامل DOT4',
        tenantId: tenantId,
        buyPrice: 3000,
        sellPrice: 5000,
        qty: 8,
        lowStockThreshold: 0,
        stockBaseKind: 0,
      );
      final p = await preview(
        sheet([
          ['زيت فرامل  dot4', '6281007', null, '5500', '2', null, null],
        ]),
      );
      expect(p.rows.single.action, PreviewAction.update);
      expect(
        p.rows.single.warnings,
        contains(PreviewWarning.barcodeAddedToExisting),
      );
      await commit(p);
      final after = await product('زيت فرامل DOT4');
      expect(after['id'], dot4);
      expect(after['barcode'], '6281007');
      expect((after['sellPrice'] as num).toDouble(), 5500);
      expect((after['qty'] as num).toDouble(), 8);

      // نفس الملف مرة ثانية: لا تغيير ولا تكرار.
      final again = await preview(
        sheet([
          ['زيت فرامل  dot4', '6281007', null, '5500', '2', null, null],
        ]),
      );
      expect(again.rows.single.action, PreviewAction.unchanged);
    },
  );

  test(
    'اسم موجود بباركود مختلف: مادة جديدة مع تنبيه، ويمكن اختيار الدمج',
    () async {
      final repo = ProductRepository();
      await repo.insertProductComplete(
        name: 'فلتر زيت',
        barcode: '111',
        tenantId: tenantId,
        buyPrice: 0,
        sellPrice: 5000,
        qty: 3,
        lowStockThreshold: 0,
        stockBaseKind: 0,
      );
      final p = await preview(
        sheet([
          ['فلتر زيت', '222', null, '6000', '1', null, null],
        ]),
      );
      final row = p.rows.single;
      expect(row.action, PreviewAction.insert);
      expect(row.warnings, contains(PreviewWarning.sameNameOtherBarcode));
      ProductPreviewBuilder.chooseMerge(p, row, merge: true);
      expect(row.action, PreviewAction.update);
      expect(row.changes['sellPrice'], 6000);
      ProductPreviewBuilder.chooseMerge(p, row, merge: false);
      expect(row.action, PreviewAction.insert);
    },
  );

  test('سياسة الجرد: كمية الملف تصير الكمية بحركة، والتراجع يرجعها', () async {
    final repo = ProductRepository();
    await repo.insertProductComplete(
      name: 'زيت توتال',
      barcode: '333',
      tenantId: tenantId,
      buyPrice: 0,
      sellPrice: 20000,
      qty: 10,
      lowStockThreshold: 0,
      stockBaseKind: 0,
    );
    final p = await preview(
      sheet([
        ['زيت توتال', '333', null, '22000', '7', null, null],
      ]),
      policy: const ImportPolicy(qtyOnUpdate: QtyPolicy.replace),
    );
    expect(p.rows.single.qtyDelta, -3);
    final r = await commit(p);
    var t = await product('زيت توتال');
    expect((t['qty'] as num).toDouble(), 7);
    expect((t['sellPrice'] as num).toDouble(), 22000);

    final u = await ImportUndo().undo(r.batchId, tenantId: tenantId);
    expect(u.restored, 1);
    expect(u.kept, isEmpty);
    t = await product('زيت توتال');
    expect((t['qty'] as num).toDouble(), 10);
    expect((t['sellPrice'] as num).toDouble(), 20000);
    final kinds = (await ledger(
      t['global_id'] as String,
    )).map((m) => m['kind']).toList();
    expect(
      kinds,
      containsAll([StockMoveKind.importIn, StockMoveKind.importUndo]),
    );
  });

  test(
    'التراجع: الجديد يُزال والتصنيف الفارغ يُعطّل، والمبيع والمعدَّل يبقيان مع السبب',
    () async {
      final p = await preview(
        sheet([
          ['مادة تُزال', '501', null, '1000', '5', 'قسم مؤقت', null],
          ['مادة بيعت', '502', null, '1000', '5', 'قسم باق', null],
          ['مادة عُدّلت', '503', null, '1000', '5', 'قسم باق', null],
        ]),
      );
      final r = await commit(p);
      final db = await h.database;

      // بيع: سطر فاتورة للمادة (والبيع يحرك الكمية أيضاً).
      final sold = await product('مادة بيعت');
      await db.insert('invoice_items', {
        'productId': sold['id'],
        'product_global_id': sold['global_id'],
        'productName': 'مادة بيعت',
        'quantity': 1,
        'price': 1000,
        'total': 1000,
      });
      // تعديل سعر بعد الاستيراد.
      final edited = await product('مادة عُدّلت');
      await db.update(
        'products',
        {'sellPrice': 1250},
        where: 'id = ?',
        whereArgs: [edited['id']],
      );

      final u = await ImportUndo().undo(r.batchId, tenantId: tenantId);
      expect(u.removed, 1);
      expect(u.kept.map((k) => k.sourceRow).toSet(), {3, 4});
      expect(
        u.kept.firstWhere((k) => k.sourceRow == 3).reasonAr,
        contains('بيعت'),
      );
      expect(
        u.kept.firstWhere((k) => k.sourceRow == 4).reasonAr,
        contains('عُدّلت'),
      );

      final gone = await product('مادة تُزال');
      expect(gone['isActive'], 0);
      expect((gone['qty'] as num).toDouble(), 0);
      expect((await product('مادة بيعت'))['isActive'], 1);
      expect((await product('مادة عُدّلت'))['isActive'], 1);

      final cats = {
        for (final c in await db.query(
          'categories',
          where: "name IN ('قسم مؤقت', 'قسم باق')",
        ))
          c['name']: c['isActive'],
      };
      expect(cats, {'قسم مؤقت': 0, 'قسم باق': 1});

      final b = await ImportStagingStore.batch(db, r.batchId);
      expect(b!['status'], 'partially_undone');
      expect(ImportUndo.blockReason(b), isNotNull);
      await expectLater(
        ImportUndo().undo(r.batchId, tenantId: tenantId),
        throwsA(isA<ImportUndoException>()),
      );

      // إعادة استيراد مادة أُزيلت: تعود نفسها (لا مادة ثانية).
      final again = await preview(
        sheet([
          ['مادة تُزال', '501', null, '1000', '5', null, null],
        ]),
      );
      expect(again.rows.single.action, PreviewAction.update);
      expect(again.rows.single.changes['isActive'], 1);
      // تأخذ كمية الملف حتى مع «لا تُمس» (السياسة الافتراضية).
      final archivedQty = ((await product('مادة تُزال'))['qty'] as num)
          .toDouble();
      expect(again.rows.single.qtyDelta, closeTo(5 - archivedQty, 1e-9));
    },
  );

  test(
    'ملفات حقيقية من LibreOffice (xlsx وcsv وxls القديم): عنوان فوق الجدول، أرقام عربية، معادلة، سطر مجموع',
    () async {
      for (final f in ['oil_shop.xlsx', 'oil_shop.csv', 'oil_shop.xls']) {
        final c = await ImportFileReader.read(
          File('test/fixtures/import/$f').readAsBytesSync(),
          fileName: f,
        );
        final t = c.tables.reduce(
          (a, b) => a.rows.length >= b.rows.length ? a : b,
        );
        expect(t.headers.take(6), [
          'ت',
          'اسم المادة',
          'الباركود',
          'سعر الشراء',
          'سعر البيع',
          'الرصيد',
        ], reason: f);
        final p = await preview(t);
        final byName = {for (final r in p.rows) r.raw['اسم المادة']: r};
        final mobil = byName['زيت موبيل 1 5W-30 4 لتر']!;
        expect(mobil.action, PreviewAction.insert, reason: f);
        expect(mobil.draft!.barcode, '6281001000012');
        expect(mobil.draft!.sellPrice, 32000);
        expect(mobil.draft!.qty, 12);
        final castrol = byName['زيت كاسترول 5W-40']!;
        expect(
          castrol.draft?.barcode ?? castrol.raw['الباركود'],
          '06281001000029',
          reason: f,
        );
        final filter = byName['فلتر زيت تويوتا']!;
        expect(filter.draft!.buyPrice, 4000, reason: f);
        expect(filter.draft!.sellPrice, 6000, reason: f);
        expect(byName['ماء راديتر']!.draft!.sellPrice, 3000, reason: f);
        expect(byName['المجموع']!.reject, RejectReason.totalRow, reason: f);
      }
    },
  );

  test(
    'المربع: ثلاث تعبئات بباركوداتها، والجملة والخاص قوائم أسعار، والتراجع يزيلها',
    () async {
      final t = RawTable.fromGrid('المربع', [
        [
          'اسم المادة',
          'الباركود',
          'سعر الشراء',
          'سعر البيع',
          'سعر الجملة',
          'السعر الخاص',
          'الكمية',
          'الوحدة',
          'العبوة',
          'عدد الحبات',
          'سعر العبوة',
          'باركود العبوة',
          'جملة العبوة',
          'خاص العبوة',
          'العبوة 2',
          'عدد الحبات 2',
          'سعر العبوة 2',
          'باركود العبوة 2',
        ],
        [
          'زيت توتال 10W-40',
          '7001',
          '4000',
          '5500',
          null,
          null,
          '60',
          'لتر',
          'كارتون',
          '20',
          '100000',
          '7020',
          '95000',
          '92000',
          'دبة 5 لتر',
          '5',
          '26000',
          '7005',
        ],
        [
          'بيبسي',
          '7100',
          '300',
          '500',
          '450',
          '480',
          '24',
          'قطعة',
          null,
          null,
          null,
          null,
          null,
          null,
          null,
          null,
          null,
          null,
        ],
      ]);
      final m = ColumnMapper.suggest(t);
      expect(m.columnOf(ProductField.wholesalePrice), 4);
      expect(m.columnOf(ProductField.privatePrice), 5);
      expect(m.columnOf(ProductField.pack2), 14);
      expect(m.columnOf(ProductField.pack2Barcode), 17);
      final p = await preview(t);
      expect(p.rows.every((r) => r.action == PreviewAction.insert), isTrue);
      final r = await commit(p);
      expect(r.inserted, 2);
      final db = await h.database;

      final oil = await product('زيت توتال 10W-40');
      expect((oil['qty'] as num).toDouble(), 60);
      expect((oil['sellPrice'] as num).toDouble(), 5500);
      final units = await db.query(
        'product_unit_variants',
        where: 'productId = ? AND isActive = 1 AND factorToBase > 1',
        whereArgs: [oil['id']],
        orderBy: 'factorToBase',
      );
      expect([for (final u in units) u['factorToBase']], [5.0, 20.0]);
      expect([for (final u in units) u['barcode']], ['7005', '7020']);
      expect([for (final u in units) u['sellPrice']], [26000.0, 100000.0]);

      final lists = {
        for (final l in await db.query('price_lists'))
          l['name']: (l['id'] as num).toInt(),
      };
      expect(lists.keys, containsAll(['الجملة', 'الخاص']));
      final def = await db.query('price_lists', where: 'isDefault = 1');
      expect(def, isEmpty, reason: 'قائمة الاستيراد لا تصير الافتراضية');
      final pepsi = await product('بيبسي');
      final base = await db.query(
        'price_list_items',
        where: 'productId = ?',
        whereArgs: [pepsi['id']],
      );
      expect(
        {for (final b in base) b['priceListId']: b['price']},
        {lists['الجملة']: 450.0, lists['الخاص']: 480.0},
      );
      final carton = await db.query(
        'price_list_unit_items',
        where: 'productId = ?',
        whereArgs: [oil['id']],
      );
      expect(
        {for (final c in carton) c['priceListId']: c['price']},
        {lists['الجملة']: 95000.0, lists['الخاص']: 92000.0},
      );

      final u = await ImportUndo().undo(r.batchId, tenantId: tenantId);
      expect(u.removed, 2);
      expect(await db.query('price_list_items'), isEmpty);
      expect(await db.query('price_list_unit_items'), isEmpty);
      expect(await db.query('price_lists'), isEmpty);
    },
  );

  test(
    'محل الزيت: الجالون والعلبة لزيت واحد ← عائلة ولزوجة باللتر، والتراجع يزيلها',
    () async {
      final t = RawTable.fromGrid('المربع', [
        [
          'اسم المادة',
          'الباركود',
          'سعر الشراء',
          'سعر البيع',
          'الكمية',
          'التصنيف',
        ],
        ['زيت كاسترول 5W-30 4 لتر', '8001', '30000', '35000', '10', 'زيوت'],
        ['زيت كاسترول 5W-30 1 لتر', '8002', '8000', '9500', '6', 'زيوت'],
        ['زيت كاسترول 10W-40 4 لتر', '8003', '28000', '33000', '2', 'زيوت'],
        ['زيت محرك فرط - برميل 208 لتر', '8004', null, '1500000', '1', 'زيوت'],
        ['فلتر زيت تويوتا', '8005', '3000', '5000', '20', 'فلاتر'],
        ['فلتر هواء كيا', '8006', '4000', '7000', '5', 'فلاتر'],
        ['هيدروليك توتال 68 - 20 لتر', '8007', '80000', '100000', '3', 'زيوت'],
        ['ماء راديتر أخضر 4 لتر', '8008', '4000', '6000', '8', 'سوائل'],
      ]);
      final p = await ProductPreviewBuilder.build(
        db: await h.database,
        table: t,
        mapping: ColumnMapper.suggest(t),
        tenantId: tenantId,
        fluidShop: true,
      );
      final byRow = {for (final r in p.rows) r.sourceRow: r};
      expect(byRow[3]!.reject, RejectReason.mergedFluid);
      expect(byRow[2]!.draft!.fluid!.liters, 46);
      expect(byRow[5]!.draft!.fluid, isNull);
      expect(byRow[5]!.warnings, contains(PreviewWarning.fluidNeedsReview));
      expect(byRow[6]!.draft!.fluid, isNull);

      expect(byRow[6]!.warnings, contains(PreviewWarning.filterForCard));
      expect(byRow[6]!.draft!.category, 'فلتر المحرك');
      expect(byRow[7]!.draft!.category, 'فلتر الهواء');

      final r = await commit(p);
      expect(r.inserted, 7);
      expect(r.failures, isEmpty);
      final db = await h.database;
      final parent = await product('زيت كاسترول');
      expect(parent['variantKind'], 3);
      final g530 = await product('زيت كاسترول — 5W30');
      expect(g530['parentProductId'], parent['id']);
      expect(g530['barcode'], '8002');
      expect((g530['qty'] as num).toDouble(), 46);
      expect((g530['sellPrice'] as num).toDouble(), 9500);
      final gallon = await db.query(
        'product_unit_variants',
        where: 'productId = ? AND factorToBase = 4',
        whereArgs: [g530['id']],
      );
      expect(gallon.single['barcode'], '8001');
      expect(gallon.single['sellPrice'], 35000);
      final grades = await db.query(
        'product_oil_grades',
        where: 'parentProductId = ?',
        whereArgs: [parent['id']],
        orderBy: 'sortOrder',
      );
      expect([for (final g in grades) g['viscosity']], ['5W30', '10W40']);
      expect((await product('زيت محرك فرط - برميل 208 لتر'))['qty'], 1);

      // كما تحفظ «إضافة منتج»: وحدة «لتر» صريحة، والجالون «4 لترات».
      final units = await db.query(
        'product_unit_variants',
        columns: ['unitName', 'factorToBase'],
        where: 'productId = ? AND isActive = 1',
        whereArgs: [g530['id']],
      );
      expect(units.map((u) => u['unitName']), containsAll(['لتر', '4 لترات']));

      // تصل إلى بطاقة تبديل الزيت: الزيت بلزوجاته، والهيدروليك بدرجته.
      final oils = await OilProductGradesRepository.instance.listOilPickLines();
      expect(
        {
          for (final l in oils.where((l) => l.parentName == 'زيت كاسترول'))
            l.viscosity,
        },
        {'5W30', '10W40'},
      );
      final hyd = await OilProductGradesRepository.instance
          .listHydraulicPickLines();
      expect(hyd.single.parentName, 'هيدروليك توتال');
      expect(hyd.single.viscosity, 'ISO VG 68');
      expect(
        (await product('هيدروليك توتال — ISO VG 68'))['qty'],
        60,
        reason: '3 دبات × 20 لتر',
      );
      // ماء الراديتر صنف باللتر مثل «حجم (لتر كأساس)» في إضافة منتج.
      final coolant = await product('ماء راديتر أخضر');
      expect(coolant['stockBaseKind'], 3);
      expect((coolant['qty'] as num).toDouble(), 32);

      // الفلاتر: في المخزون بتصنيف نوعها، وفي «قائمة الفلاتر» للبطاقة.
      final fromStock = await OilFilterStockCatalog.load(
        OilChangeFilterKind.builtins,
      );
      expect(
        {for (final e in fromStock) '${e.kind.code}:${e.name}'},
        {'engine:فلتر زيت تويوتا', 'air:فلتر هواء كيا'},
      );
      final catalog = await OilChangeFilterCatalogRepository.instance
          .listActive();
      expect(
        {for (final e in catalog) '${e.kind.code}:${e.name}:${e.priceFils}'},
        {
          'engine:فلتر زيت تويوتا:${IqdMoney.toFils(5000)}',
          'air:فلتر هواء كيا:${IqdMoney.toFils(7000)}',
        },
      );

      final u = await ImportUndo().undo(r.batchId, tenantId: tenantId);
      expect(u.removed, 7);
      expect((await product('زيت كاسترول'))['isActive'], 0);
      expect((await product('زيت كاسترول — 5W30'))['isActive'], 0);
      expect(
        await OilChangeFilterCatalogRepository.instance.listActive(),
        isEmpty,
      );
      final left = await db.query(
        'product_oil_grades',
        where: 'parentProductId = ? AND deleted_at IS NULL',
        whereArgs: [parent['id']],
      );
      expect(left, isEmpty);
    },
  );

  test('لزوجة موجودة في المحل: تُضاف الكمية عليها، والتراجع يرجعها', () async {
    final db = await h.database;
    Future<ImportPreview> oilPreview(List<List<String?>> rows) {
      final t = RawTable.fromGrid('المربع', [
        ['اسم المادة', 'الباركود', 'سعر البيع', 'الكمية'],
        ...rows,
      ]);
      return ProductPreviewBuilder.build(
        db: db,
        table: t,
        mapping: ColumnMapper.suggest(t),
        tenantId: tenantId,
        fluidShop: true,
      );
    }

    final r1 = await commit(
      await oilPreview([
        ['زيت كاسترول 5W-30 4 لتر', '8001', '35000', '10'],
      ]),
    );
    expect(r1.inserted, 1);
    expect(
      ((await product('زيت كاسترول — 5W30'))['qty'] as num).toDouble(),
      40,
    );

    final p2 = await oilPreview([
      ['زيت كاسترول 5w30 4 لتر', '', '35000', '2'],
    ]);
    expect(p2.rows.single.warnings, contains(PreviewWarning.fluidGradeAddQty));
    final r2 = await commit(p2);
    expect(r2.updated, 1);
    expect(r2.inserted, 0);
    expect(r2.failures, isEmpty);
    expect(
      ((await product('زيت كاسترول — 5W30'))['qty'] as num).toDouble(),
      48,
    );
    final grades = await db.query(
      'product_oil_grades',
      where: 'deleted_at IS NULL',
    );
    expect(grades, hasLength(1));

    await ImportUndo().undo(r2.batchId, tenantId: tenantId);
    expect(
      ((await product('زيت كاسترول — 5W30'))['qty'] as num).toDouble(),
      40,
    );
  });

  test('التراجع ممنوع بعد 7 أيام', () {
    final old = DateTime.now().toUtc().subtract(const Duration(days: 8));
    expect(
      ImportUndo.blockReason({
        'status': 'committed',
        'committed_at': old.toIso8601String(),
      }),
      contains('7'),
    );
    expect(
      ImportUndo.blockReason({
        'status': 'committed',
        'committed_at': DateTime.now().toUtc().toIso8601String(),
      }),
      isNull,
    );
  });

  test('سطر يفشل عند الحفظ يُلغى وحده ويُسجَّل سببه', () async {
    final db = await h.database;
    await db.execute(
      'CREATE TEMP TRIGGER fail_one BEFORE INSERT ON product_unit_variants '
      "WHEN (SELECT name FROM products WHERE id = NEW.productId) = 'يفشل' "
      "BEGIN SELECT RAISE(ABORT, 'boom'); END",
    );
    addTearDown(() => db.execute('DROP TRIGGER IF EXISTS temp.fail_one'));
    final p = await preview(
      sheet([
        ['قبله', '701', null, '100', '3', null, null],
        ['يفشل', '702', null, '100', '4', null, null],
        ['بعده', '703', null, '100', '5', null, null],
      ]),
    );
    final r = await commit(p);
    expect(r.inserted, 2);
    expect(r.failures.single.sourceRow, 3);
    expect(await db.query('products', where: "barcode = '702'"), isEmpty);
    final logged = await db.query(
      ImportStagingStore.rows,
      where: "batch_id = ? AND action = 'failed'",
      whereArgs: [r.batchId],
    );
    expect(logged, hasLength(1));
  });

  test(
    'توقف الحفظ في المنتصف: ما حُفظ يبقى، والدفعة «توقفت» ويمكن التراجع عنها',
    () async {
      final db = await h.database;
      // يكسر معاملة الدفعة الثانية كلها (لا سطراً واحداً): تسجيل السطر 600
      // يفشل حتى وهو يُسجَّل «failed».
      await db.execute(
        'CREATE TEMP TRIGGER stop_chunk BEFORE INSERT ON import_rows '
        "WHEN NEW.source_row = 600 BEGIN SELECT RAISE(ABORT, 'disk'); END",
      );
      addTearDown(() => db.execute('DROP TRIGGER IF EXISTS temp.stop_chunk'));
      final p = await preview(
        sheet([
          for (var i = 0; i < 700; i++)
            ['مادة توقف $i', '${880000 + i}', null, '1000', '2', null, null],
        ]),
      );
      Object? error;
      try {
        await commit(p);
      } catch (e) {
        error = e;
      }
      expect(error, isNotNull);
      final batches = await ImportStagingStore.recentBatches(
        db,
        tenantId: tenantId,
      );
      final b = batches.first;
      expect(b['status'], 'stopped');
      expect(ImportUndo.blockReason(b), isNull);
      final saved = await db.rawQuery(
        "SELECT COUNT(*) c FROM products WHERE name LIKE 'مادة توقف %' AND isActive = 1",
      );
      expect(
        saved.first['c'],
        500,
        reason: 'الدفعة الأولى حُفظت، والثانية أُلغيت كلها',
      );

      final u = await ImportUndo().undo(
        (b['id'] as num).toInt(),
        tenantId: tenantId,
      );
      expect(u.removed, 500);
      final left = await db.rawQuery(
        "SELECT COUNT(*) c FROM products WHERE name LIKE 'مادة توقف %' AND isActive = 1",
      );
      expect(left.first['c'], 0);
    },
  );

  test(
    'دفعة «committing» حديثة لا يُتراجع عنها، وقديمة (أُغلق التطبيق) يُتراجع عنها',
    () {
      final now = DateTime.now().toUtc();
      expect(
        ImportUndo.blockReason({
          'status': 'committing',
          'created_at': now.toIso8601String(),
        }),
        contains('جارياً'),
      );
      expect(
        ImportUndo.blockReason({
          'status': 'committing',
          'created_at': now
              .subtract(const Duration(hours: 1))
              .toIso8601String(),
        }),
        isNull,
      );
    },
  );

  test(
    'افتتاحية المزامنة بعد الاستيراد لا تمنع التراجع (خلل وُجد على المحاكي)',
    () async {
      final db = await h.database;
      final p = await preview(
        sheet([
          ['فلتر افتتاحية', '990001', '4000', '6000', '20', null, null],
        ]),
      );
      final r = await commit(p);
      expect(r.inserted, 1);
      // ما تفعله المزامنة بعد كل استيراد.
      await StockLedger.ensureOpenings(db);
      final u = await ImportUndo().undo(r.batchId, tenantId: tenantId);
      expect(u.kept, isEmpty, reason: u.kept.map((k) => k.reasonAr).join());
      expect(u.removed, 1);
    },
  );

  test('أداء: 10,000 مادة', () async {
    final rows = [
      for (var i = 0; i < 10000; i++)
        [
          'مادة رقم $i',
          '${900000000 + i}',
          '${1000 + i}',
          '${1500 + i}',
          '${i % 50}',
          'قسم ${i % 20}',
          null,
        ],
    ];
    final sw = Stopwatch()..start();
    final p = await preview(sheet(rows));
    final previewMs = sw.elapsedMilliseconds;
    sw.reset();
    final r = await commit(p);
    final commitMs = sw.elapsedMilliseconds;
    expect(r.inserted, 10000);
    expect(r.notImported, 0);
    sw.reset();
    final u = await ImportUndo().undo(r.batchId, tenantId: tenantId);
    final undoMs = sw.elapsedMilliseconds;
    expect(u.removed, 10000);
    final db = await h.database;
    final active = await db.rawQuery(
      "SELECT COUNT(*) c FROM products WHERE isActive = 1 AND name LIKE 'مادة رقم %'",
    );
    expect(active.first['c'], 0);
    // ignore: avoid_print
    print('10k: preview=${previewMs}ms commit=${commitMs}ms undo=${undoMs}ms');
  }, timeout: const Timeout(Duration(minutes: 15)));
}
