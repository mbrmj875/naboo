// و3 و4: الشراء بالكرتون في قائمة المشتريات، وقفل حجم الوحدة بعد أول حركة.
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/services/database_helper.dart';
import 'package:naboo/services/product_repository.dart';
import 'package:naboo/services/stock/purchase_list_repository.dart';
import 'package:naboo/services/stock/stock_engine.dart';
import 'package:naboo/services/stock_ledger.dart';
import 'package:naboo/services/tenant_context.dart';
import 'package:naboo/screens/inventory/stock/purchase_list_printer.dart';
import 'package:naboo/services/units/product_units.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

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
  final lists = PurchaseListRepository.instance;

  setUp(() async {
    TenantContext.instance.set('purchase-units-test');
    addTearDown(TenantContext.instance.clear);
    h = OilChangeTestHarness.instance;
    await h.reset();
    await h.configureHybrid();
    await DatabaseHelper().runStartupCriticalMigrations();
  });

  Future<int> product(String name) async {
    final db = await h.database;
    final id = await db.insert('products', {
      'tenantId': await h.tenantId(),
      'name': name,
      'qty': 0,
      'lowStockThreshold': 0,
      'isActive': 1,
      'trackInventory': 1,
      'isService': 0,
      'stockBaseKind': 0,
      'buyPrice': 2000,
      'sellPrice': 2500,
      'global_id': 'g-$name',
      'createdAt': DateTime.now().toUtc().toIso8601String(),
    });
    await StockLedger.ensureOpenings(db);
    return id;
  }

  test('20 كرتون × 48 بـ 96,000 → 960 قطعة بكلفة 2,000، والإذن يحفظ الكرتون',
      () async {
    final pid = await product('بيبسي');
    final carton = await ProductRepository().insertProductUnitVariant(
      productId: pid,
      unitName: 'كرتون',
      factorToBase: 48,
      sellPrice: 110000,
    );
    final db = await h.database;
    // أول مرة: أكبر وحدة هي الافتراضية.
    expect((await ProductUnits.defaultPurchaseUnit(db, pid))?.id, carton);

    final sid = await DatabaseHelper().insertSupplier(name: 'مورد');
    final l = await lists.createDraft(
      supplierId: sid,
      supplierName: 'مورد',
      listDate: DateTime.now(),
      place: StockPlace.shop,
    );
    await lists.saveLines(l.globalId, [
      PurchaseLine(
        productId: pid,
        name: 'بيبسي',
        qty: 20 * 48,
        unitCost: 96000 / 48,
        unitVariantId: carton,
        unitName: 'كرتون',
        unitFactor: 48,
      ),
    ]);
    final saved = (await lists.lines(l.globalId)).single;
    expect(saved.boughtByUnit, isTrue);
    expect(saved.enteredQty, 20);
    expect(saved.enteredCost, 96000);
    expect(saved.enteredUnit, 'كرتون');
    expect(saved.lineTotal, 1920000);

    final res = await lists.receive(l.globalId, actor: 'المالك');
    expect(res.ok, isTrue, reason: res.message);
    final b = await StockEngine.balances(db, pid);
    expect(b.shop, 960);
    expect(b.avgCost, closeTo(2000, 0.01));

    final vi = await db.query('stock_voucher_items',
        where: 'productId = ?', whereArgs: [pid]);
    expect(vi.single['enteredQty'], 20);
    expect(vi.single['unitFactor'], 48);
    expect(vi.single['unitLabel'], 'كرتون');
    expect(vi.single['qty'], 960);

    // و3: حجم الكرتون مقفل بعد الشراء به، والاسم والسعر يتغيران.
    await expectLater(
      ProductRepository().updateProductUnitVariant(id: carton, factorToBase: 24),
      throwsA(isA<StateError>().having(
          (e) => e.message, 'message', 'unit_factor_locked')),
    );
    await ProductRepository()
        .updateProductUnitVariant(id: carton, sellPrice: 112000);

    // الشراء الثاني يقترح آخر وحدة اشترى بها.
    expect((await ProductUnits.defaultPurchaseUnit(db, pid))?.id, carton);
  });

  test('الوحدة غير المستعملة يتغير حجمها، وآخر شراء بالقطعة يقترح القطعة',
      () async {
    final pid = await product('ماء');
    final pack = await ProductRepository().insertProductUnitVariant(
      productId: pid,
      unitName: 'شدّة',
      factorToBase: 6,
    );
    await ProductRepository().updateProductUnitVariant(id: pack, factorToBase: 12);
    final db = await h.database;
    final sid = await DatabaseHelper().insertSupplier(name: 'مورد');
    final l = await lists.createDraft(
      supplierId: sid,
      supplierName: 'مورد',
      listDate: DateTime.now(),
      place: StockPlace.shop,
    );
    await lists.saveLines(l.globalId, [
      PurchaseLine(productId: pid, name: 'ماء', qty: 10, unitCost: 250),
    ]);
    expect(await ProductUnits.defaultPurchaseUnit(db, pid), isNull);
  });

  test('طباعة القائمة تبني ورقة PDF بالكرتون', () async {
    final pid = await product('عصير');
    final carton = await ProductRepository().insertProductUnitVariant(
      productId: pid,
      unitName: 'كرتون',
      factorToBase: 24,
    );
    final sid = await DatabaseHelper().insertSupplier(name: 'مورد');
    final l = await lists.createDraft(
      supplierId: sid,
      supplierName: 'مورد',
      listDate: DateTime.now(),
      place: StockPlace.shop,
    );
    await lists.saveLines(l.globalId, [
      PurchaseLine(
        productId: pid,
        name: 'عصير',
        qty: 5 * 24,
        unitCost: 1000,
        unitVariantId: carton,
        unitName: 'كرتون',
        unitFactor: 24,
      ),
    ]);
    final bytes = await PurchaseListPrinter.buildPdf(l.globalId);
    expect(bytes, isNotNull);
    expect(String.fromCharCodes(bytes!.take(5)), '%PDF-');
    expect(await PurchaseListPrinter.buildPdf('missing'), isNull);
  });
}
