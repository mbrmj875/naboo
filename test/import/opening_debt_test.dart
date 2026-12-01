// خطة الاستيراد، م3-أ: الدين الافتتاحي يدخل الديون ويُسدَّد، ولا يدخل المبيعات.
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/models/customer_debt_models.dart';
import 'package:naboo/models/invoice.dart';
import 'package:naboo/services/database_helper.dart';
import 'package:naboo/services/reports_repository.dart';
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
  late int tenantId;

  setUp(() async {
    TenantContext.instance.set('opening-debt-test');
    addTearDown(TenantContext.instance.clear);
    h = OilChangeTestHarness.instance;
    await h.reset();
    await h.configureHybrid();
    await DatabaseHelper().runStartupCriticalMigrations();
    tenantId = await h.tenantId();
  });

  test('الدين الافتتاحي يُحسب ديناً ويُسدَّد ولا يظهر في المبيعات', () async {
    final helper = DatabaseHelper();
    final db = await h.database;
    final cid = await helper.insertCustomer(
      name: 'أبو علي',
      phone: '07701234567',
      tenantId: tenantId,
    );
    final day = DateTime(2026, 1, 15, 10);
    await db.transaction(
      (txn) => DbDebtsSqlOps.insertOpeningDebt(
        txn,
        tenantId,
        customerId: cid,
        customerName: 'أبو علي',
        amountFils: 250000 * 1000,
        date: day,
        actor: 'استيراد',
      ),
    );

    expect(
      await helper.sumOpenCreditDebtForCustomer(cid),
      closeTo(250000, 0.01),
    );
    final summary = await DbDebtsSqlOps.summarizeOpenCreditDebt(db, tenantId);
    expect(summary.totalOpen, closeTo(250000, 0.01));
    expect(summary.debtorCount, 1);

    final sales = await ReportsSqlOps.sumSalesNetFils(
      db,
      tenantId,
      DateTime(2026, 1, 1).toIso8601String(),
      DateTime(2026, 2, 1).toIso8601String(),
    );
    expect(sales, 0, reason: 'الرصيد الافتتاحي ليس بيعاً');

    final series = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM invoices WHERE tenantId = ? AND type = ?',
      [tenantId, InvoiceType.openingDebt.index],
    );
    expect(series.first['c'], 1);

    final res = await helper.recordCustomerDebtPayment(
      party: CustomerDebtParty(
        customerId: cid,
        displayName: 'أبو علي',
        normalizedName: 'أبو علي',
      ),
      amount: 100000,
      recordedByUserName: 'الكاشير',
    );
    expect(res, isNotNull);
    expect(
      await helper.sumOpenCreditDebtForCustomer(cid),
      closeTo(150000, 0.01),
    );
  });
}
