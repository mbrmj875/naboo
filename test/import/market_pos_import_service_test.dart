// خطة الاستيراد، المرحلة 0: استيراد Market POS عبر مستودع المواد.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/services/database_helper.dart';
import 'package:naboo/services/market_pos_import_service.dart';
import 'package:naboo/services/stock_ledger.dart';
import 'package:naboo/services/tenant_context.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../oil_change/helpers/oil_change_test_harness.dart';

void main() {
  setUpAll(() async {
    initOilChangeTestEnvironment();
    SharedPreferences.setMockInitialValues({});
    // خادم لا يجيب: إنشاء الصنف يلمس خدمة المتجر كما في التطبيق بلا إنترنت.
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
  late Directory tmp;
  final svc = MarketPosImportService.instance;

  setUp(() async {
    TenantContext.instance.set('market-pos-import-test');
    addTearDown(TenantContext.instance.clear);
    h = OilChangeTestHarness.instance;
    await h.reset();
    await h.configureHybrid();
    await DatabaseHelper().runStartupCriticalMigrations();
    tmp = await Directory.systemTemp.createTemp('mpos_');
    addTearDown(() => tmp.delete(recursive: true));
  });

  var srcSeq = 0;

  /// ملف Market POS بالبنية نفسها التي في القاعدة المضمّنة.
  Future<String> sourceDb(List<Map<String, Object?>> rows) async {
    final path = p.join(tmp.path, 'src_${srcSeq++}.db');
    final db = await databaseFactoryFfi.openDatabase(path);
    await db.execute('''
      CREATE TABLE products (
        rid INTEGER PRIMARY KEY AUTOINCREMENT,
        barcode TEXT,
        name TEXT,
        price REAL,
        stock INTEGER DEFAULT 0,
        category TEXT DEFAULT 'عام',
        pack_price REAL DEFAULT 0
      )
    ''');
    for (final r in rows) {
      await db.insert('products', r);
    }
    await db.close();
    return path;
  }

  Future<Map<String, Object?>> productByName(String name) async {
    final db = await h.database;
    final rows = await db.query(
      'products',
      where: 'name = ?',
      whereArgs: [name],
    );
    expect(rows, hasLength(1), reason: name);
    return rows.first;
  }

  test('كل مادة وتصنيف بمعرّف عام، والكمية والوحدة الافتراضية صحيحة', () async {
    final path = await sourceDb([
      {
        'barcode': '111',
        'name': 'بيبسي',
        'price': 500,
        'stock': 24,
        'category': 'مشروبات',
        'pack_price': 11000,
      },
      {
        'barcode': '',
        'name': 'خبز صمون',
        'price': 250,
        'stock': 10,
        'category': 'مخبوزات',
      },
      {
        'barcode': '222',
        'name': 'شاي',
        'price': 3000,
        'stock': 0,
        'category': 'مشروبات',
      },
    ]);
    final r = await svc.importFromMarketPosDb(sourceDbPath: path);

    expect(r.total, 3);
    expect(r.inserted, 3);
    expect(r.updated, 0);
    expect(r.skipped, 0);
    expect(r.createdCategories, 2);
    expect(r.stockRowsImported, 2);

    final db = await h.database;
    final pepsi = await productByName('بيبسي');
    expect((pepsi['global_id'] as String?)?.isNotEmpty, isTrue);
    expect((pepsi['qty'] as num).toDouble(), 24);
    expect((pepsi['sellPrice'] as num).toDouble(), 500);
    expect(pepsi['buyConversionLabel'], 'كارتون: 11000.0');

    // بلا باركود: يدخل، ويأخذ باركوداً داخلياً كما في شاشة إضافة الصنف.
    final bread = await productByName('خبز صمون');
    expect((bread['global_id'] as String?)?.isNotEmpty, isTrue);
    expect((bread['qty'] as num).toDouble(), 10);

    // وحدة افتراضية واحدة لكل مادة مستوردة.
    for (final pr in [pepsi, bread]) {
      final v = await db.query(
        'product_unit_variants',
        where: 'productId = ? AND isDefault = 1',
        whereArgs: [pr['id']],
      );
      expect(v, hasLength(1));
    }

    final cats = await db.query(
      'categories',
      where: "name IN ('مشروبات', 'مخبوزات')",
    );
    expect(cats, hasLength(2));
    for (final c in cats) {
      expect((c['global_id'] as String?)?.isNotEmpty, isTrue);
      expect(c['tenantId'], await h.tenantId());
    }
    expect(pepsi['categoryId'], (await productByName('شاي'))['categoryId']);
  });

  test(
    'الرصيد الافتتاحي في سجل المخزون = الكمية المستوردة، ولا يتضاعف',
    () async {
      final path = await sourceDb([
        {'barcode': '333', 'name': 'زيت 4 لتر', 'price': 25000, 'stock': 7},
      ]);
      await svc.importFromMarketPosDb(sourceDbPath: path);
      final db = await h.database;
      await StockLedger.ensureOpenings(db);
      await StockLedger.ensureOpenings(db);
      await StockLedger.recompute(db);

      final pr = await productByName('زيت 4 لتر');
      final gid = pr['global_id'] as String;
      final opening = await db.query(
        StockLedger.table,
        where: 'global_id = ?',
        whereArgs: [StockLedger.openingId(gid)],
      );
      expect(opening, hasLength(1));
      expect((opening.first['delta'] as num).toDouble(), 7);
      expect((pr['qty'] as num).toDouble(), 7);
      final after = await productByName('زيت 4 لتر');
      expect((after['qty'] as num).toDouble(), 7);
    },
  );

  test('عدّاد صادق: كل سطر مرفوض له سبب، والباقي يدخل', () async {
    final path = await sourceDb([
      {'barcode': '1', 'name': 'أ', 'price': 100, 'stock': 1},
      {'barcode': '1', 'name': 'أ مكرر', 'price': 100, 'stock': 1},
      {'barcode': '', 'name': 'بلا باركود', 'price': 100},
      {'barcode': '', 'name': 'بلا  باركود', 'price': 120},
      {'barcode': '2', 'name': '', 'price': 100},
      {'barcode': '3', 'name': 'سعر فارغ', 'price': null},
      {'barcode': '4', 'name': 'سعر سالب', 'price': -5},
      {'barcode': '5', 'name': 'كمية سالبة', 'price': 100, 'stock': -3},
    ]);
    final r = await svc.importFromMarketPosDb(sourceDbPath: path);

    final reasons = {for (final x in r.rejections) x.row: x.reason};
    expect(reasons, {
      2: MarketPosRejectReason.duplicateBarcodeInFile,
      4: MarketPosRejectReason.duplicateNameInFile,
      5: MarketPosRejectReason.noName,
      6: MarketPosRejectReason.badPrice,
      7: MarketPosRejectReason.badPrice,
    });
    expect(r.inserted, 3);
    expect(r.inserted + r.updated + r.skipped, r.total);
    expect(r.negativeStockZeroed, 1);
    expect(((await productByName('كمية سالبة'))['qty'] as num).toDouble(), 0);
  });

  test('مادة موجودة: يتحدث الاسم والسعر والتصنيف، والكمية لا تُمس', () async {
    final first = await sourceDb([
      {
        'barcode': '777',
        'name': 'عصير',
        'price': 750,
        'stock': 12,
        'category': 'مشروبات',
      },
      {'barcode': '', 'name': 'كيس نايلون', 'price': 50, 'stock': 100},
    ]);
    await svc.importFromMarketPosDb(sourceDbPath: first);
    final before = await productByName('عصير');

    final second = await sourceDb([
      {
        'barcode': '777',
        'name': 'عصير برتقال',
        'price': 1000,
        'stock': 99,
        'category': 'عصائر',
      },
      {'barcode': '', 'name': 'كيس  نايلون', 'price': 75, 'stock': 5},
      {'barcode': '888', 'name': 'جديد', 'price': 10},
    ]);
    final r = await svc.importFromMarketPosDb(sourceDbPath: second);
    expect(r.updated, 2);
    expect(r.inserted, 1);
    expect(r.skipped, 0);

    final after = await productByName('عصير برتقال');
    expect(after['id'], before['id']);
    expect(after['global_id'], before['global_id']);
    expect((after['sellPrice'] as num).toDouble(), 1000);
    expect((after['qty'] as num).toDouble(), 12);
    expect(after['categoryId'], isNot(before['categoryId']));

    final db = await h.database;
    final bags = await db.query('products', where: "name LIKE 'كيس%'");
    expect(bags, hasLength(1));
    expect((bags.first['sellPrice'] as num).toDouble(), 75);
    expect((bags.first['qty'] as num).toDouble(), 100);

    // كمية سالبة لمادة موجودة لا تُعدّ «دخلت صفراً»: الكمية لم تُمس.
    final third = await sourceDb([
      {'barcode': '777', 'name': 'عصير برتقال', 'price': 1000, 'stock': -4},
    ]);
    final r3 = await svc.importFromMarketPosDb(sourceDbPath: third);
    expect(r3.updated, 1);
    expect(r3.negativeStockZeroed, 0);
    expect(((await productByName('عصير برتقال'))['qty'] as num).toDouble(), 12);
  });

  test('باركود مستعمل لوحدة بيع مادة أخرى يُرفض ولا يُكرر', () async {
    final first = await sourceDb([
      {'barcode': '900', 'name': 'ماء', 'price': 250},
    ]);
    await svc.importFromMarketPosDb(sourceDbPath: first);
    final db = await h.database;
    final water = await productByName('ماء');
    await db.insert('product_unit_variants', {
      'productId': water['id'],
      'unitName': 'كارتون',
      'factorToBase': 12.0,
      'barcode': '901',
      'isDefault': 0,
      'isActive': 1,
      'createdAt': DateTime.now().toIso8601String(),
    });

    final second = await sourceDb([
      {'barcode': '901', 'name': 'شيء آخر', 'price': 100},
    ]);
    final r = await svc.importFromMarketPosDb(sourceDbPath: second);
    expect(r.inserted, 0);
    expect(r.rejections.single.reason, MarketPosRejectReason.barcodeTaken);
  });

  test(
    'سطر يفشل بعد كتابة جزء منه لا يترك أثراً، وجيرانه في الدفعة تُحفظ',
    () async {
      final db = await h.database;
      // فشل مصطنع عند إنشاء الوحدة الافتراضية: بعد أن كُتبت المادة وسجل المزامنة.
      await db.execute(
        'CREATE TEMP TRIGGER fail_one_variant BEFORE INSERT ON product_unit_variants '
        "WHEN (SELECT name FROM products WHERE id = NEW.productId) = 'سطر يفشل' "
        "BEGIN SELECT RAISE(ABORT, 'boom'); END",
      );
      addTearDown(
        () => db.execute('DROP TRIGGER IF EXISTS temp.fail_one_variant'),
      );

      final path = await sourceDb([
        {'barcode': '501', 'name': 'قبله', 'price': 100, 'stock': 3},
        {'barcode': '502', 'name': 'سطر يفشل', 'price': 100, 'stock': 4},
        {'barcode': '503', 'name': 'بعده', 'price': 100, 'stock': 5},
      ]);
      final r = await svc.importFromMarketPosDb(sourceDbPath: path);

      expect(r.inserted, 2);
      expect(r.rejections.single.row, 2);
      expect(r.rejections.single.reason, MarketPosRejectReason.error);
      expect(r.inserted + r.updated + r.skipped, r.total);

      expect(await db.query('products', where: "barcode = '502'"), isEmpty);
      final queued = await db.rawQuery(
        'SELECT COUNT(*) AS c FROM sync_queue WHERE payload LIKE ?',
        ['%"barcode":"502"%'],
      );
      expect(queued.first['c'], 0);
      final orphans = await db.rawQuery(
        'SELECT COUNT(*) AS c FROM product_unit_variants v '
        'LEFT JOIN products p ON p.id = v.productId WHERE p.id IS NULL',
      );
      expect(orphans.first['c'], 0);

      expect(((await productByName('قبله'))['qty'] as num).toDouble(), 3);
      expect(((await productByName('بعده'))['qty'] as num).toDouble(), 5);
    },
  );

  test('ملف ليس قاعدة بيانات يُرفض بوضوح', () async {
    expect(
      () => svc.importFromBytes(Uint8List.fromList('hello'.codeUnits)),
      throwsA(isA<FormatException>()),
    );
  });

  test(
    'القاعدة المضمّنة كاملة، ومرة ثانية لا تكرر شيئاً',
    () async {
      final gz = File('assets/data/market_pos_seed.db.gz').readAsBytesSync();
      final sw = Stopwatch()..start();
      final r1 = await svc.importFromBytes(gz);
      final firstMs = sw.elapsedMilliseconds;

      expect(r1.total, 3544);
      expect(r1.inserted + r1.updated + r1.skipped, r1.total);
      expect(r1.updated, 0);

      final db = await h.database;
      final noGid = await db.rawQuery(
        "SELECT COUNT(*) AS c FROM products WHERE global_id IS NULL OR TRIM(global_id) = ''",
      );
      expect(noGid.first['c'], 0);
      final count = await db.rawQuery('SELECT COUNT(*) AS c FROM products');
      final afterFirst = (count.first['c'] as num).toInt();

      final r2 = await svc.importFromBytes(gz);
      final count2 = await db.rawQuery('SELECT COUNT(*) AS c FROM products');
      expect((count2.first['c'] as num).toInt(), afterFirst);
      expect(r2.inserted, 0);
      expect(r2.updated, r1.inserted);

      // ignore: avoid_print
      print(
        'seed import: first=${firstMs}ms inserted=${r1.inserted} '
        'rejected=${r1.skipped} reasons=${{for (final x in r1.rejections) x.reason}}',
      );
    },
    timeout: const Timeout(Duration(minutes: 10)),
  );
}
