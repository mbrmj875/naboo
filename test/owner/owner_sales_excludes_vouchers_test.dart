import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/home/home_kpi_repository.dart';
import 'package:naboo/models/invoice.dart';
import 'package:naboo/owner/models/owner_date_range.dart';
import 'package:naboo/owner/owner_command_center_repository.dart';
import 'package:naboo/owner/owner_trend_repository.dart';
import 'package:naboo/services/database_helper.dart';
import 'package:naboo/verticals/oil_change/owner/owner_oil_dashboard_repository.dart';
import 'package:sqflite/sqflite.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// السندات (دفع مورد، تحصيل دين، تسديد قسط) والرصيد الافتتاحي ليست مبيعات:
/// لا تدخل مجاميع لوحة المالك ولا رسم آخر 7 أيام ولا قائمة «مبيعات الأسبوع».
/// حادثة 2026-12-01: سند دفع المورد 580 (201,000) ظهر أعلى يوم مبيعات.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const tenantId = 1;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  });

  test('saleInvoiceTypes matches the reports sales panel', () {
    expect(saleInvoiceTypes, [
      InvoiceType.cash,
      InvoiceType.credit,
      InvoiceType.installment,
      InvoiceType.delivery,
    ]);
    for (final t in [
      InvoiceType.debtCollection,
      InvoiceType.installmentCollection,
      InvoiceType.supplierPayment,
      InvoiceType.openingDebt,
    ]) {
      expect(isSaleInvoiceType(t), isFalse, reason: t.name);
    }
  });

  group('owner sales exclude vouchers', () {
    late DatabaseHelper dbHelper;

    setUp(() async {
      dbHelper = DatabaseHelper();
      await dbHelper.closeAndDeleteDatabaseFile();
      await dbHelper.ensureServiceOrdersReadRepair();
      final db = await dbHelper.database;
      await db.delete('service_orders');
      await db.delete('invoices');
    });

    tearDown(() async {
      await dbHelper.closeAndDeleteDatabaseFile();
    });

    // اليوم 10:00 — داخل «اليوم» ونافذة آخر 7 أيام.
    DateTime today10() {
      final n = DateTime.now();
      return DateTime(n.year, n.month, n.day, 10);
    }

    Future<int> insertInvoice(
      Database db, {
      required InvoiceType? type,
      required double total,
      required String customer,
    }) {
      final d = today10().toIso8601String();
      return db.insert('invoices', {
        'tenantId': tenantId,
        'date': d,
        'customerName': customer,
        'total': total,
        'totalFils': (total * 1000).round(),
        'isReturned': 0,
        'type': type?.index,
        'updatedAt': d,
      });
    }

    Future<void> seed() async {
      final db = await dbHelper.database;
      await insertInvoice(db, type: InvoiceType.cash, total: 10000, customer: 'نقدي');
      await insertInvoice(db, type: InvoiceType.credit, total: 5000, customer: 'آجل');
      // فاتورة قديمة بلا نوع تبقى بيعاً نقدياً.
      await insertInvoice(db, type: null, total: 1000, customer: 'قديمة');
      await insertInvoice(db, type: InvoiceType.supplierPayment, total: 201000, customer: 'مورد');
      await insertInvoice(db, type: InvoiceType.debtCollection, total: 7000, customer: 'تحصيل');
      await insertInvoice(db, type: InvoiceType.installmentCollection, total: 3000, customer: 'قسط');
      await insertInvoice(db, type: InvoiceType.openingDebt, total: 50000, customer: 'افتتاحي');
    }

    const salesFils = 16000 * 1000;

    test('period total and week list count only sales', () async {
      await seed();
      final repo = OwnerCommandCenterRepository(db: dbHelper);
      final range = OwnerDateRange.custom(today10(), today10());

      final kpi = await repo.loadSales(tenantId: tenantId, range: range);
      expect(kpi.salesFils, salesFils);

      final rows = await repo.listPeriodSales(
        tenantId: tenantId,
        range: range,
        profile: null,
      );
      expect(
        rows.map((r) => r.title).toSet(),
        {'نقدي', 'آجل', 'قديمة'},
      );
      expect(rows.fold<int>(0, (s, r) => s + r.amountFils), salesFils);
    });

    test('7-day sparkline ignores the supplier voucher', () async {
      await seed();
      final series = await OwnerTrendRepository(db: dbHelper)
          .loadSalesSparklineFils(tenantId: tenantId);
      expect(series, hasLength(7));
      expect(series.last, salesFils);
      expect(series.reduce((a, b) => a > b ? a : b), salesFils);
    });

    test('home today sales ignore vouchers', () async {
      await seed();
      final today = await HomeKpiRepository.instance
          .loadTodaySalesForTenantFils(tenantId: tenantId);
      expect(today, salesFils);
    });

    test('oil hybrid split ignores vouchers', () async {
      await seed();
      final split = await OwnerOilDashboardRepository(db: dbHelper)
          .loadHybridRevenueSplit(
        tenantId: tenantId,
        range: OwnerDateRange.custom(today10(), today10()),
      );
      expect(split.serviceFils + split.posRetailFils, salesFils);
    });
  });
}
