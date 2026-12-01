// و6: قائمة الأسعار تحمل سعراً لكل وحدة: الكرتون للجملة بسعر غير القطعة.
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/services/database_helper.dart';
import 'package:naboo/services/price_list_repository.dart';
import 'package:naboo/services/product_repository.dart';
import 'package:naboo/services/stock_ledger.dart';
import 'package:naboo/services/tenant_context.dart';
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
  final repo = PriceListRepository();

  setUp(() async {
    TenantContext.instance.set('price-list-units-test');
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

  test('كرتون الجملة 105,000 في قائمة الجملة، والزبون العادي بلا سعر خاص',
      () async {
    final pid = await product('بيبسي');
    final carton = await ProductRepository().insertProductUnitVariant(
      productId: pid,
      unitName: 'كرتون',
      factorToBase: 48,
      sellPrice: 110000,
    );
    final retail = await repo.createPriceList('المفرد', '');
    final wholesale = await repo.createPriceList('الجملة', '');

    var rows = await repo.unitPricesFor(wholesale, pid);
    expect(rows.single.unit.name, 'كرتون');
    expect(rows.single.price, isNull);

    await repo.saveUnitPrice(
      priceListId: wholesale,
      productId: pid,
      unitVariantId: carton,
      price: 105000,
    );
    rows = await repo.unitPricesFor(wholesale, pid);
    expect(rows.single.price, 105000);

    // زبون الجملة: سعر القائمة.
    final w = await repo.resolveUnitVariantPrice(
      unitVariantId: carton,
      customerPriceListId: wholesale,
      defaultPriceListId: retail,
    );
    expect(w?.price, 105000);
    expect(w?.priceListId, wholesale);

    // زبون بلا قائمة، والافتراضية بلا سعر للكرتون: سعر البطاقة.
    expect(
      await repo.resolveUnitVariantPrice(
        unitVariantId: carton,
        defaultPriceListId: retail,
      ),
      isNull,
    );

    // مسح السعر يعيد الافتراضي.
    await repo.saveUnitPrice(
      priceListId: wholesale,
      productId: pid,
      unitVariantId: carton,
      price: null,
    );
    expect((await repo.unitPricesFor(wholesale, pid)).single.price, isNull);
  });

  test('حذف القائمة يحذف أسعار وحداتها', () async {
    final pid = await product('ماء');
    final pack = await ProductRepository().insertProductUnitVariant(
      productId: pid,
      unitName: 'شدّة',
      factorToBase: 12,
    );
    await repo.createPriceList('الأولى', '');
    final second = await repo.createPriceList('الثانية', '');
    await repo.saveUnitPrice(
      priceListId: second,
      productId: pid,
      unitVariantId: pack,
      price: 3000,
    );
    expect(await repo.deletePriceList(second), isTrue);
    final db = await h.database;
    final left = await db.query(PriceListRepository.unitTable,
        where: 'priceListId = ?', whereArgs: [second]);
    expect(left, isEmpty);
  });
}
