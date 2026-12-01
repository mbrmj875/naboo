// و1: البيع بلا رصيد ممنوع افتراضياً في كل المسارات (يلغي ق-6).
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/models/invoice.dart';
import 'package:naboo/services/app_settings_repository.dart';
import 'package:naboo/services/database_helper.dart';
import 'package:naboo/services/stock/negative_stock_policy.dart';
import 'package:naboo/services/stock/stock_engine.dart';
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

  setUp(() async {
    TenantContext.instance.set('negative-policy-test');
    addTearDown(TenantContext.instance.clear);
    h = OilChangeTestHarness.instance;
    await h.reset();
    await h.configureHybrid();
    await DatabaseHelper().runStartupCriticalMigrations();
    final db = await h.database;
    await db.delete('app_settings',
        where: 'key = ?', whereArgs: [NegativeStockPolicy.key]);
  });

  Future<int> product(
    String name, {
    double qty = 0,
    bool track = true,
    int kind = 0,
    double store = 0,
  }) async {
    final db = await h.database;
    final id = await db.insert('products', {
      'tenantId': await h.tenantId(),
      'name': name,
      'qty': qty,
      'lowStockThreshold': 0,
      'isActive': 1,
      'trackInventory': track ? 1 : 0,
      'isService': 0,
      'stockBaseKind': kind,
      'buyPrice': 1000,
      'sellPrice': 2000,
      'global_id': 'g-$name',
      'createdAt': DateTime.now().toUtc().toIso8601String(),
    });
    if (store > 0) {
      await db.update('products', {StockLedger.storeQtyCol: store},
          where: 'id = ?', whereArgs: [id]);
    }
    await StockLedger.ensureOpenings(db);
    return id;
  }

  Future<double> shop(int id) async =>
      (await StockEngine.balances(await h.database, id)).shop;

  Future<int> sell(List<(int, String, double)> lines) {
    final items = [
      for (final l in lines)
        InvoiceItem(
          productName: l.$2,
          quantity: l.$3,
          price: 1000,
          total: 1000 * l.$3,
          productId: l.$1,
        ),
    ];
    final total = items.fold<double>(0, (s, i) => s + i.total);
    return DatabaseHelper().insertInvoiceWithPolicy(
      Invoice(
        customerName: 'زبون',
        date: DateTime.now(),
        type: InvoiceType.cash,
        items: items,
        discount: 0,
        tax: 0,
        advancePayment: total,
        total: total,
        isReturned: false,
      ),
      enforceStockNonZero: false,
    );
  }

  test('الافتراضي ممنوع، والقيمة تُحفظ في app_settings', () async {
    expect(await NegativeStockPolicy.load(), isTrue);
    await NegativeStockPolicy.set(blockSales: false);
    expect(
      await AppSettingsRepository.instance.get(NegativeStockPolicy.key),
      'allow',
    );
    expect(await NegativeStockPolicy.load(), isFalse);
    await NegativeStockPolicy.set(blockSales: true);
    expect(await NegativeStockPolicy.load(), isTrue);
  });

  test('رسالة النقص: الرصيد 30 قطعة، والمطلوب 48. ينقص 18 قطعة', () {
    const s = StockShortage(
      productId: 1,
      name: 'ماء',
      available: 30,
      needed: 48,
      unit: 'قطعة',
    );
    expect(s.message, 'الرصيد 30 قطعة، والمطلوب 48. ينقص 18 قطعة');
    const neg = StockShortage(
      productId: 1,
      name: 'ماء',
      available: -5,
      needed: 2,
      unit: 'لتر',
    );
    expect(neg.message, 'الرصيد 0 لتر، والمطلوب 2. ينقص 2 لتر');
  });

  test('الفاتورة تُمنع ولا يُحفظ منها شيء', () async {
    final id = await product('ماء', qty: 30);
    final db = await h.database;
    final before = (await db.rawQuery('SELECT COUNT(*) c FROM invoices'))
        .first['c'] as int;
    await expectLater(
      sell([(id, 'ماء', 48)]),
      throwsA(
        isA<InsufficientStockException>().having(
          (e) => e.message,
          'message',
          contains('الرصيد 30 قطعة، والمطلوب 48. ينقص 18 قطعة'),
        ),
      ),
    );
    expect(await shop(id), 30);
    final after = (await db.rawQuery('SELECT COUNT(*) c FROM invoices'))
        .first['c'] as int;
    expect(after, before, reason: 'المعاملة كلها تُلغى');
  });

  test('سطران لنفس الصنف يُجمعان', () async {
    final id = await product('شمعة', qty: 5);
    await expectLater(
      sell([(id, 'شمعة', 3), (id, 'شمعة', 3)]),
      throwsA(isA<InsufficientStockException>()),
    );
    await sell([(id, 'شمعة', 2), (id, 'شمعة', 3)]);
    expect(await shop(id), 0);
  });

  test('الزيت باللتر والكسور', () async {
    final id = await product('زيت', qty: 4, kind: 3);
    await expectLater(
      sell([(id, 'زيت', 4.5)]),
      throwsA(
        isA<InsufficientStockException>().having(
          (e) => e.message,
          'message',
          contains('الرصيد 4 لتر، والمطلوب 4.5. ينقص 0.5 لتر'),
        ),
      ),
    );
    await sell([(id, 'زيت', 3.5)]);
    expect(await shop(id), 0.5);
  });

  test('صنف بلا تتبع مخزون لا يُمنع', () async {
    final id = await product('غسيل', qty: 0, track: false);
    await sell([(id, 'غسيل', 3)]);
  });

  test('عند «مسموح» يمر ويصير الرصيد سالباً', () async {
    await NegativeStockPolicy.set(blockSales: false);
    addTearDown(() => NegativeStockPolicy.set(blockSales: true));
    final id = await product('منظف', qty: 1);
    await sell([(id, 'منظف', 3)]);
    expect(await shop(id), -2);
  });

  test('الإرجاع لا يُمنع', () async {
    final id = await product('كفر', qty: 0);
    await DatabaseHelper().insertInvoiceWithPolicy(
      Invoice(
        customerName: 'زبون',
        date: DateTime.now(),
        type: InvoiceType.cash,
        items: [
          InvoiceItem(
            productName: 'كفر',
            quantity: 1,
            price: 1000,
            total: 1000,
            productId: id,
          ),
        ],
        discount: 0,
        tax: 0,
        advancePayment: 1000,
        total: 1000,
        isReturned: true,
      ),
      enforceStockNonZero: false,
    );
  });

  test('الإذن الصادر يُمنع من المكان الذي يخرج منه', () async {
    final id = await product('بطارية', qty: 10, store: 2);
    final tid = await h.tenantId();
    final db = await h.database;
    final wh = await StockEngine.warehouseOf(db, tid, StockPlace.store);
    final r = await DatabaseHelper().commitOutboundStockVoucherWithLines(
      tenantId: tid,
      warehouseFromId: wh,
      voucherNo: 'OUT-1',
      voucherDate: DateTime.now(),
      lines: [(productId: id, qty: 3, unitPrice: 0)],
    );
    expect(r.ok, isFalse);
    expect(r.message, contains('الرصيد في المخزن 2 قطعة، والمطلوب 3'));
    final ok = await DatabaseHelper().commitOutboundStockVoucherWithLines(
      tenantId: tid,
      warehouseFromId: wh,
      voucherNo: 'OUT-2',
      voucherDate: DateTime.now(),
      lines: [(productId: id, qty: 2, unitPrice: 0)],
    );
    expect(ok.ok, isTrue, reason: ok.message);
  });
}
