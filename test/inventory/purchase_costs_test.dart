// مصاريف قائمة المشتريات (الكلفة الواصلة): المراحل 1 و3 و4.
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/services/database_helper.dart';
import 'package:naboo/services/reports_repository.dart';
import 'package:naboo/services/stock/purchase_costs_repository.dart';
import 'package:naboo/services/stock/purchase_list_repository.dart';
import 'package:naboo/services/stock/stock_engine.dart';
import 'package:naboo/services/stock_ledger.dart';
import 'package:naboo/services/tenant_context.dart';
import 'package:naboo/models/invoice.dart';
import 'package:naboo/services/stock/negative_stock_policy.dart';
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
  final costs = PurchaseCostsRepository.instance;

  setUp(() async {
    TenantContext.instance.set('purchase-costs-test');
    addTearDown(TenantContext.instance.clear);
    h = OilChangeTestHarness.instance;
    await h.reset();
    await h.configureHybrid();
    await DatabaseHelper().runStartupCriticalMigrations();
  });

  Future<int> product(String name, {double qty = 0, double buy = 1000}) async {
    final db = await h.database;
    final id = await db.insert('products', {
      'tenantId': await h.tenantId(),
      'name': name,
      'qty': qty,
      'lowStockThreshold': 0,
      'isActive': 1,
      'trackInventory': 1,
      'isService': 0,
      'stockBaseKind': 0,
      'buyPrice': buy,
      'sellPrice': buy * 2,
      'global_id': 'g-$name',
      'createdAt': DateTime.now().toUtc().toIso8601String(),
    });
    await StockLedger.ensureOpenings(db);
    return id;
  }

  Future<({double shop, double store, double avgCost, bool track})> bal(
    int id,
  ) async =>
      StockEngine.balances(await h.database, id);

  Future<double> cash() async {
    final db = await h.database;
    final r = await db.rawQuery(
      'SELECT COALESCE(SUM(amount), 0) AS s FROM cash_ledger '
      'WHERE deleted_at IS NULL',
    );
    return (r.first['s'] as num).toDouble();
  }

  Future<int> profitExpensesFils() async {
    final db = await h.database;
    return ReportsSqlOps.sumExpensesFils(
      db,
      await h.tenantId(),
      DateTime(2000).toIso8601String(),
      DateTime(2100).toIso8601String(),
    );
  }

  Future<double> sumExpenseAmounts() async {
    final db = await h.database;
    final r = await db.rawQuery(
      'SELECT COALESCE(SUM(amount), 0) AS s FROM expenses '
      'WHERE deleted_at IS NULL',
    );
    return (r.first['s'] as num).toDouble();
  }

  Future<({String gid, int a, int b, int sid})> twoLineList() async {
    final a = await product('أ', buy: 1000);
    final b = await product('ب', buy: 30000);
    final sid = await DatabaseHelper().insertSupplier(name: 'المورد');
    final l = await lists.createDraft(
      supplierId: sid,
      supplierName: 'المورد',
      listDate: DateTime.now(),
      place: StockPlace.shop,
    );
    await lists.saveLines(l.globalId, [
      PurchaseLine(productId: a, name: 'أ', qty: 10, unitCost: 1000),
      PurchaseLine(productId: b, name: 'ب', qty: 1, unitCost: 30000),
    ]);
    return (gid: l.globalId, a: a, b: b, sid: sid);
  }

  test('الاستلام بالكلفة الواصلة، وفاتورة المورد بثمن البضاعة فقط', () async {
    final t = await twoLineList();
    await costs.saveDraftCost(PurchaseCost(
      listGid: t.gid,
      typeName: 'نقل',
      amount: 4000,
      payMode: CostPayMode.cash,
    ));
    final cashBefore = await cash();
    final res = await lists.receive(t.gid, actor: 'المالك');
    expect(res.ok, isTrue, reason: res.message);

    expect((await bal(t.a)).avgCost, closeTo(1100, 1e-6));
    expect((await bal(t.b)).avgCost, closeTo(33000, 1e-6));

    final s = (await DatabaseHelper().getSupplierApSummaries())
        .firstWhere((x) => x.supplier.id == t.sid);
    expect(s.totalBilled, 40000, reason: 'المصاريف لا تدخل فاتورة المورد');

    expect(await cash(), closeTo(cashBefore - 4000, 1e-6),
        reason: 'النقدي يخرج من الصندوق');
    expect(await sumExpenseAmounts(), 4000,
        reason: 'يظهر في المصروفات');
    expect(await profitExpensesFils(), 0,
        reason: 'دخل كله في الكلفة فلا يُخصم من الربح');

    final list = await lists.getList(t.gid);
    expect(list!.costsTotal, 4000);
    expect(list.needsFinish, isFalse);
    final c = (await costs.costs(t.gid)).single;
    expect(c.isPosted, isTrue);
    expect(c.capitalized, 4000);

    // لا يتكرر.
    expect((await lists.receive(t.gid, actor: 'المالك')).ok, isTrue);
    expect(await sumExpenseAmounts(), 4000);
  });

  test('على الحساب يضيف ديناً للمورد المختار، ومن الخارج لا يمس شيئاً',
      () async {
    final t = await twoLineList();
    final carrier = await DatabaseHelper().insertSupplier(name: 'شركة النقل');
    await costs.saveDraftCost(PurchaseCost(
      listGid: t.gid,
      typeName: 'نقل',
      amount: 2000,
      payMode: CostPayMode.account,
      creditorSupplierId: carrier,
    ));
    await costs.saveDraftCost(PurchaseCost(
      listGid: t.gid,
      typeName: 'جمرك',
      amount: 2000,
      payMode: CostPayMode.outside,
    ));
    final cashBefore = await cash();
    expect((await lists.receive(t.gid, actor: 'المالك')).ok, isTrue);
    expect(await cash(), closeTo(cashBefore, 1e-6));
    final sums = await DatabaseHelper().getSupplierApSummaries();
    expect(sums.firstWhere((x) => x.supplier.id == carrier).openPayable, 2000);
    expect(sums.firstWhere((x) => x.supplier.id == t.sid).totalBilled, 40000);
    expect((await bal(t.a)).avgCost, closeTo(1100, 1e-6));
    expect(await profitExpensesFils(), 0);
  });

  test('الاستثناء: المصروف على الأصناف المشمولة فقط', () async {
    final t = await twoLineList();
    final lines = await lists.lines(t.gid);
    final lineB = lines.firstWhere((l) => l.productId == t.b).globalId;
    await costs.saveDraftCost(PurchaseCost(
      listGid: t.gid,
      typeName: 'عمال تحميل وتنزيل',
      amount: 1000,
      payMode: CostPayMode.outside,
      excluded: {lineB},
    ));
    expect((await lists.receive(t.gid, actor: 'المالك')).ok, isTrue);
    expect((await bal(t.a)).avgCost, closeTo(1100, 1e-6));
    expect((await bal(t.b)).avgCost, closeTo(30000, 1e-6));
  });

  Future<void> sell(int pid, String name, double qty) async {
    await DatabaseHelper().insertInvoiceWithPolicy(
      Invoice(
        customerName: 'زبون',
        date: DateTime.now(),
        type: InvoiceType.cash,
        items: [
          InvoiceItem(
            productName: name,
            quantity: qty,
            price: 5000,
            total: 5000 * qty,
            productId: pid,
          ),
        ],
        discount: 0,
        tax: 0,
        advancePayment: 5000 * qty,
        total: 5000 * qty,
        isReturned: false,
      ),
      enforceStockNonZero: false,
    );
  }

  test('مصروف متأخر: 6 من 10 باقية، 600 للكلفة و400 مصروف', () async {
    final a = await product('أ', buy: 1000);
    final l = await lists.createDraft(
      supplierId: null,
      supplierName: '',
      listDate: DateTime.now(),
      place: StockPlace.shop,
    );
    await lists.saveLines(l.globalId, [
      PurchaseLine(productId: a, name: 'أ', qty: 10, unitCost: 1000),
    ]);
    expect((await lists.receive(l.globalId, actor: 'م')).ok, isTrue);
    await sell(a, 'أ', 4);

    final c = PurchaseCost(
      listGid: l.globalId,
      typeName: 'جمرك',
      amount: 1000,
      payMode: CostPayMode.cash,
    );
    final p = await costs.previewLate(c);
    expect(p.capitalized, 600);
    expect(p.expensed, 400);
    final cashBefore = await cash();
    final r = await costs.addLateCost(c, actor: 'المالك');
    expect(r.ok, isTrue, reason: r.message);
    expect((await bal(a)).avgCost, closeTo(1100, 1e-6));
    expect(await profitExpensesFils(), 400000);
    expect(await cash(), closeTo(cashBefore - 1000, 1e-6));

    // الحذف بلا بيع بينهما يعيد كل شيء كما كان.
    final del = await costs.deletePostedCost(c.globalId, actor: 'المالك');
    expect(del.ok, isTrue, reason: del.message);
    expect((await bal(a)).avgCost, closeTo(1000, 1e-6));
    expect(await profitExpensesFils(), 0);
    expect(await cash(), closeTo(cashBefore, 1e-6));
    final all = await costs.costs(l.globalId, includeDeleted: true);
    expect(all.single.isDeleted, isTrue, reason: 'يبقى في السجل');
    expect(all.single.deletedBy, 'المالك');
  });

  test('رصيد صفر: المصروف المتأخر كله مصروف عادي', () async {
    final a = await product('أ', buy: 1000);
    final l = await lists.createDraft(
      supplierId: null,
      supplierName: '',
      listDate: DateTime.now(),
      place: StockPlace.shop,
    );
    await lists.saveLines(l.globalId, [
      PurchaseLine(productId: a, name: 'أ', qty: 2, unitCost: 1000),
    ]);
    expect((await lists.receive(l.globalId, actor: 'م')).ok, isTrue);
    await sell(a, 'أ', 2);
    final r = await costs.addLateCost(
      PurchaseCost(
        listGid: l.globalId,
        typeName: 'نقل',
        amount: 500,
        payMode: CostPayMode.outside,
      ),
      actor: 'المالك',
    );
    expect(r.ok, isTrue);
    expect(await profitExpensesFils(), 500000);
    expect((await bal(a)).avgCost, closeTo(1000, 1e-6));
  });

  test('حذف مصروف على الحساب يُنقص دين المورد', () async {
    final t = await twoLineList();
    final carrier = await DatabaseHelper().insertSupplier(name: 'ناقل');
    final c = PurchaseCost(
      listGid: t.gid,
      typeName: 'نقل',
      amount: 4000,
      payMode: CostPayMode.account,
      creditorSupplierId: carrier,
    );
    await costs.saveDraftCost(c);
    expect((await lists.receive(t.gid, actor: 'المالك')).ok, isTrue);
    final del = await costs.deletePostedCost(c.globalId, actor: 'المالك');
    expect(del.ok, isTrue, reason: del.message);
    final s = (await DatabaseHelper().getSupplierApSummaries())
        .firstWhere((x) => x.supplier.id == carrier);
    expect(s.openPayable, 0);
    expect((await bal(t.a)).avgCost, closeTo(1000, 1e-6));
    expect((await bal(t.b)).avgCost, closeTo(30000, 1e-6));
  });

  test('تقرير مصاريف الشراء بالنوع: المجموع والكلفة وطريقة الدفع', () async {
    final t = await twoLineList();
    await costs.saveDraftCost(PurchaseCost(
      listGid: t.gid,
      typeName: 'نقل',
      amount: 4000,
      payMode: CostPayMode.cash,
    ));
    await costs.saveDraftCost(PurchaseCost(
      listGid: t.gid,
      typeName: 'تحميل',
      amount: 1000,
      payMode: CostPayMode.outside,
    ));
    // المسودة لا تدخل التقرير قبل الاستلام.
    final now = DateTime.now();
    final from = DateTime(now.year, now.month);
    final to = DateTime(now.year, now.month + 1, 0);
    expect(await costs.totalsByType(from, to), isEmpty);

    expect((await lists.receive(t.gid, actor: 'المالك')).ok, isTrue);
    final rows = await costs.totalsByType(from, to);
    expect(rows.map((r) => r.typeName), ['نقل', 'تحميل']);
    expect(rows.first.amount, 4000);
    expect(rows.first.capitalized, 4000);
    expect(rows.first.cash, 4000);
    expect(rows.last.outside, 1000);

    // الشهر السابق فارغ.
    expect(
      await costs.totalsByType(
        DateTime(now.year, now.month - 1),
        DateTime(now.year, now.month, 0),
      ),
      isEmpty,
    );
  });

  test('الأنواع: الجاهزة ثم المضافة ثم «أخرى»', () async {
    await costs.addType('تأمين');
    final names = await costs.typeNames();
    expect(names.first, 'نقل');
    expect(names.last, 'أخرى');
    expect(names, contains('تأمين'));
  });

  tearDown(() => NegativeStockPolicy.set(blockSales: true));
}
