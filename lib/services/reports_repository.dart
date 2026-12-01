import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

import 'database_helper.dart';
import 'tenant_context_service.dart';
import '../utils/app_logger.dart';
import '../utils/money_sql.dart';

// Step 9 (tenant isolation):
// Every aggregate, list, GROUP BY, and COUNT in this file now binds the active
// tenant id from [TenantContext] and applies it to the SQL WHERE clause via a
// parameterised placeholder. The previously-hardcoded fixed-tenant filters in
// the expenses queries are removed in favour of [TenantContext.requireTenantId]
// driving every read.
//
// The user-listed query bodies are extracted into [ReportsSqlOps] so unit
// tests can drive them directly against the in-memory FFI database in
// `test/helpers/in_memory_db`, without instantiating [DatabaseHelper].

/// SQL fragment for the sales-only filter (invoice `type` indices 0..3:
/// cash / installment / credit / quotation, but NOT receipt-style entries such
/// as debt collection or supplier payouts). Inlined as a literal because the
/// type indices are compile-time constants — there is no SQL injection risk.
/// Shared by [ReportsSqlOps] (static, testable) and [ReportsRepository] so
/// both stay in sync.
const String _kSalesTypeInSql = 'type IN (0,1,2,3)';
int _toFils(double value) => (value * 1000).round();

/// نطاق زمني للتقارير (مقارنة نصية ISO مع عمود `invoices.date`).
class ReportDateRange {
  const ReportDateRange({required this.from, required this.to});

  final DateTime from;
  final DateTime to;

  String get fromIso =>
      DateTime(from.year, from.month, from.day).toIso8601String();
  String get toIso {
    final e = DateTime(to.year, to.month, to.day, 23, 59, 59, 999);
    return e.toIso8601String();
  }
}

/// لقطة بيانات تقارير — تُحمَّل دفعة واحدة للفترة المحددة.
class ReportsSnapshot {
  const ReportsSnapshot({
    required this.range,
    required this.salesNet,
    required this.returnsTotal,
    required this.expensesTotal,
    required this.invoiceCount,
    required this.returnCount,
    required this.salesByType,
    required this.salesByTypeFils,
    required this.dailySales,
    required this.dailyExpenses,
    required this.dailySalesByType,
    required this.dailySalesByStaff,
    required this.dailyMargin,
    required this.productMargins,
    required this.topCustomers,
    required this.topProducts,
    required this.debtors,
    this.debtTotalFils = 0,
    this.debtorCount = 0,
    required this.installmentPlansInRange,
    required this.installmentTotals,
    required this.staffSales,
    required this.estimatedGrossMargin,
    required this.marginStats,
    required this.loyaltyRedeemedInRange,
    required this.loyaltyEarnedInRange,
  });

  final ReportDateRange range;
  final double salesNet;
  final double returnsTotal;
  final double expensesTotal;
  final int invoiceCount;
  final int returnCount;
  final Map<int, double> salesByType; // InvoiceType.index -> sum total
  final Map<int, int> salesByTypeFils; // InvoiceType.index -> sum total (fils)
  final List<DailySalesPoint> dailySales;
  final List<DailyAmountPoint> dailyExpenses;
  final List<DailyByTypePoint> dailySalesByType;
  final List<DailyByLabelPoint> dailySalesByStaff;
  final List<DailyMarginPoint> dailyMargin;
  final List<ProductMarginRow> productMargins;
  final List<NamedAmountRow> topCustomers;
  final List<ProductSalesRow> topProducts;
  final List<DebtorRow> debtors;

  /// إجمالي الديون المفتوحة وعدد المدينين كاملاً (القائمة أعلاه أول 100 فقط).
  final int debtTotalFils;
  final int debtorCount;
  final List<InstallmentPlanRow> installmentPlansInRange;
  final InstallmentTotals installmentTotals;
  final List<StaffSalesRow> staffSales;
  final double? estimatedGrossMargin;
  final MarginStats marginStats;
  final double loyaltyRedeemedInRange;
  final double loyaltyEarnedInRange;

  int get salesNetFils => _toFils(salesNet);
  int get returnsTotalFils => _toFils(returnsTotal);
  int get expensesTotalFils => _toFils(expensesTotal);
  int get loyaltyRedeemedInRangeFils => _toFils(loyaltyRedeemedInRange);
  int get loyaltyEarnedInRangeFils => _toFils(loyaltyEarnedInRange);
}

class DailySalesPoint {
  const DailySalesPoint({required this.dayLabel, required this.amount});
  final String dayLabel;
  final double amount;

  int get amountFils => _toFils(amount);
}

class DailyAmountPoint {
  const DailyAmountPoint({required this.dayLabel, required this.amount});
  final String dayLabel;
  final double amount;

  int get amountFils => _toFils(amount);
}

class DailyByTypePoint {
  const DailyByTypePoint({
    required this.dayLabel,
    required this.typeIdx,
    required this.amount,
  });
  final String dayLabel;
  final int typeIdx;
  final double amount;

  int get amountFils => _toFils(amount);
}

class DailyByLabelPoint {
  const DailyByLabelPoint({
    required this.dayLabel,
    required this.label,
    required this.amount,
  });
  final String dayLabel;
  final String label;
  final double amount;

  int get amountFils => _toFils(amount);
}

/// نقطة يومية للهامش — تعطينا إيراد وتكلفة وهامش في اليوم الواحد.
class DailyMarginPoint {
  const DailyMarginPoint({
    required this.dayLabel,
    required this.revenue,
    required this.cost,
  });
  final String dayLabel;
  final double revenue;
  final double cost;
  double get margin => revenue - cost;
  int get revenueFils => _toFils(revenue);
  int get costFils => _toFils(cost);
  int get marginFils => revenueFils - costFils;
}

/// صف هامش لمنتج — يُستخدم في قوائم Top/Bottom.
class ProductMarginRow {
  const ProductMarginRow({
    required this.productId,
    required this.name,
    required this.qty,
    required this.revenue,
    required this.cost,
  });
  final int? productId;
  final String name;
  final double qty;
  final double revenue;
  final double cost;
  double get margin => revenue - cost;
  double? get marginPct => revenue > 0 ? (margin / revenue) * 100.0 : null;
  int get revenueFils => _toFils(revenue);
  int get costFils => _toFils(cost);
  int get marginFils => revenueFils - costFils;
}

class NamedAmountRow {
  const NamedAmountRow({required this.name, required this.amount, this.count});
  final String name;
  final double amount;
  final int? count;

  int get amountFils => _toFils(amount);
}

class ProductSalesRow {
  const ProductSalesRow({
    required this.name,
    required this.qty,
    required this.revenue,
  });
  final String name;
  final double qty;
  final double revenue;

  int get revenueFils => _toFils(revenue);
}

class DebtorRow {
  const DebtorRow({
    required this.customerId,
    required this.name,
    required this.balance,
  });
  final int customerId;
  final String name;
  final double balance;

  int get balanceFils => _toFils(balance);
}

class InstallmentPlanRow {
  const InstallmentPlanRow({
    required this.planId,
    required this.customerName,
    required this.totalAmount,
    required this.paidAmount,
    required this.remaining,
    required this.invoiceId,
  });
  final int planId;
  final String customerName;
  final double totalAmount;
  final double paidAmount;
  final double remaining;
  final int? invoiceId;

  int get totalAmountFils => _toFils(totalAmount);
  int get paidAmountFils => _toFils(paidAmount);
  int get remainingFils => _toFils(remaining);
}

/// إحصائيات الهامش الذكية — تشمل الإيراد والتكلفة والهامش والصافي بعد المصروفات
/// ومؤشرات جودة البيانات (Coverage) حتى يعرف المستخدم مدى دقة الرقم.
class MarginStats {
  const MarginStats({
    required this.revenueNet,
    required this.cost,
    required this.grossMargin,
    required this.expenses,
    required this.netProfit,
    required this.marginPct,
    required this.totalLines,
    required this.linesStamped,
    required this.linesFallbackBuyPrice,
    required this.linesZeroCost,
    required this.available,
  });

  /// إيراد البنود في الفترة (بعد استبعاد المرتجعات وسندات التحصيل).
  final double revenueNet;

  /// تكلفة البضاعة المباعة (Cost of Goods Sold) المحتسبة.
  final double cost;

  /// الهامش الإجمالي = revenueNet - cost
  final double grossMargin;

  /// مجموع مصروفات الفترة (يُطرح من الهامش لحساب الصافي).
  final double expenses;

  /// الصافي بعد طرح المصروفات.
  final double netProfit;

  /// نسبة الهامش الإجمالي من الإيراد ×100 (null إذا الإيراد = 0).
  final double? marginPct;

  /// عدد سطور البنود (invoice_items) الداخلة في الحساب.
  final int totalLines;

  /// سطور تكلفتها مثبّتة من البيع (unitCost موجود على السطر).
  final int linesStamped;

  /// سطور اعتمدت على products.buyPrice الحالي (Fallback).
  final int linesFallbackBuyPrice;

  /// سطور تكلفتها صفر — لا منتج مربوط ولا buyPrice → غير دقيقة.
  final int linesZeroCost;

  /// هل الحساب تم بنجاح؟ false فقط عند خطأ قاعدة بيانات.
  final bool available;

  int get revenueNetFils => _toFils(revenueNet);
  int get costFils => _toFils(cost);
  int get grossMarginFils => revenueNetFils - costFils;
  int get expensesFils => _toFils(expenses);
  int get netProfitFils => grossMarginFils - expensesFils;

  /// نسبة جودة البيانات (0..100).
  double get coveragePct {
    if (totalLines <= 0) return 0;
    final known = linesStamped + linesFallbackBuyPrice;
    return (known / totalLines) * 100.0;
  }
}

class InstallmentTotals {
  const InstallmentTotals({
    required this.planCount,
    required this.totalDue,
    required this.totalPaid,
    required this.totalRemaining,
  });
  final int planCount;
  final double totalDue;
  final double totalPaid;
  final double totalRemaining;

  int get totalDueFils => _toFils(totalDue);
  int get totalPaidFils => _toFils(totalPaid);
  int get totalRemainingFils => _toFils(totalRemaining);
}

class StaffSalesRow {
  const StaffSalesRow({
    required this.staffLabel,
    required this.invoiceCount,
    required this.salesTotal,
  });
  final String staffLabel;
  final int invoiceCount;
  final double salesTotal;

  int get salesTotalFils => _toFils(salesTotal);
}

/// Pure SQL operations for the reports domain, parameterised over `tenantId`
/// so they can be unit-tested against the in-memory FFI schema without
/// touching [DatabaseHelper] or its on-disk file. Production callers go
/// through [ReportsRepository.loadSnapshot], which gates on
/// [TenantContextService.requireActiveTenantId] before invoking these helpers.
@visibleForTesting
class ReportsSqlOps {
  ReportsSqlOps._();

  /// Total *paid* expenses for the active tenant inside `[from, to]`.
  /// A pending (due, unpaid) expense does not reduce profit until it is paid.
  ///
  /// Replaces the previous hardcoded fixed-tenant filter, which was the most
  /// dangerous bug in the file: it returned tenant one's expenses to every
  /// caller regardless of session.
  static Future<int> sumExpensesFils(
    DatabaseExecutor db,
    int tenantId,
    String from,
    String to,
  ) async {
    final rows = await db.rawQuery(
      '''
      SELECT COALESCE(SUM(${MoneySql.expenseProfitFils}), 0) AS s_fils
      FROM expenses
      WHERE tenantId = ?
        AND deleted_at IS NULL
        AND IFNULL(status, 'paid') = 'paid'
        AND occurredAt >= ? AND occurredAt <= ?
      ''',
      [tenantId, from, to],
    );
    return (rows.first['s_fils'] as num?)?.toInt() ?? 0;
  }

  static Future<double> sumExpenses(
    DatabaseExecutor db,
    int tenantId,
    String from,
    String to,
  ) async {
    final fils = await sumExpensesFils(db, tenantId, from, to);
    return fils / 1000.0;
  }

  /// Net sales total for the active tenant — non-returned sales-type invoices.
  static Future<int> sumSalesNetFils(
    DatabaseExecutor db,
    int tenantId,
    String from,
    String to,
  ) async {
    final rows = await db.rawQuery(
      '''
      SELECT COALESCE(SUM(${MoneySql.invoiceTotalFils}), 0) AS s_fils FROM invoices
      WHERE tenantId = ?
        AND deleted_at IS NULL
        AND IFNULL(isReturned, 0) = 0
        AND $_kSalesTypeInSql
        AND date >= ? AND date <= ?
      ''',
      [tenantId, from, to],
    );
    return (rows.first['s_fils'] as num?)?.toInt() ?? 0;
  }

  static Future<double> sumSalesNet(
    DatabaseExecutor db,
    int tenantId,
    String from,
    String to,
  ) async {
    final fils = await sumSalesNetFils(db, tenantId, from, to);
    return fils / 1000.0;
  }

  /// Invoice totals grouped by `type` for the active tenant.
  static Future<Map<int, int>> salesByTypeFils(
    DatabaseExecutor db,
    int tenantId,
    String from,
    String to,
  ) async {
    final rows = await db.rawQuery(
      '''
      SELECT type, COALESCE(SUM(${MoneySql.invoiceTotalFils}), 0) AS s_fils FROM invoices
      WHERE tenantId = ?
        AND deleted_at IS NULL
        AND IFNULL(isReturned, 0) = 0
        AND $_kSalesTypeInSql
        AND date >= ? AND date <= ?
      GROUP BY type
      ''',
      [tenantId, from, to],
    );
    final m = <int, int>{};
    for (final r in rows) {
      m[(r['type'] as num).toInt()] = (r['s_fils'] as num?)?.toInt() ?? 0;
    }
    return m;
  }

  static Future<Map<int, double>> salesByType(
    DatabaseExecutor db,
    int tenantId,
    String from,
    String to,
  ) async {
    final filsMap = await salesByTypeFils(db, tenantId, from, to);
    return {for (final e in filsMap.entries) e.key: e.value / 1000.0};
  }

  /// Sum of *returned* sales invoices for the active tenant.
  static Future<int> returnsTotalsFils(
    DatabaseExecutor db,
    int tenantId,
    String from,
    String to,
  ) async {
    final rows = await db.rawQuery(
      '''
      SELECT COALESCE(SUM(${MoneySql.invoiceTotalFils}), 0) AS s_fils FROM invoices
      WHERE tenantId = ?
        AND deleted_at IS NULL
        AND IFNULL(isReturned, 0) = 1
        AND $_kSalesTypeInSql
        AND date >= ? AND date <= ?
      ''',
      [tenantId, from, to],
    );
    return (rows.first['s_fils'] as num?)?.toInt() ?? 0;
  }

  static Future<double> returnsTotals(
    DatabaseExecutor db,
    int tenantId,
    String from,
    String to,
  ) async {
    final fils = await returnsTotalsFils(db, tenantId, from, to);
    return fils / 1000.0;
  }

  /// Count of invoices for the active tenant, optionally filtering by
  /// returned status.
  static Future<int> countInvoices(
    DatabaseExecutor db,
    int tenantId,
    String from,
    String to, {
    required bool returned,
  }) async {
    final rows = await db.rawQuery(
      '''
      SELECT COUNT(*) AS c FROM invoices
      WHERE tenantId = ?
        AND deleted_at IS NULL
        AND IFNULL(isReturned, 0) = ?
        AND $_kSalesTypeInSql
        AND date >= ? AND date <= ?
      ''',
      [tenantId, returned ? 1 : 0, from, to],
    );
    return (rows.first['c'] as num?)?.toInt() ?? 0;
  }

  /// Customers with positive balance for the active tenant. The customers
  /// table is shared across tenants, so this filter is mandatory to prevent
  /// cross-tenant debtor leakage.
  static Future<List<DebtorRow>> debtors(
    DatabaseExecutor db,
    int tenantId,
  ) async {
    // من الفواتير المفتوحة كشاشة الديون؛ customers.balance لا يحدّثه شيء.
    final rows = await OpenCreditDebtQueries.topDebtors(db, tenantId);
    return [
      for (final r in rows)
        DebtorRow(
          customerId: r.customerId,
          name: r.name,
          balance: r.openFils / 1000.0,
        ),
    ];
  }
}

/// استعلامات تجميعية للتقارير — لا تُحمّل كل الجدول في الذاكرة.
class ReportsRepository {
  ReportsRepository._();
  static final ReportsRepository instance = ReportsRepository._();

  final DatabaseHelper _db = DatabaseHelper();

  Future<int> _tenantId() async {
    final t = TenantContextService.instance;
    if (!t.loaded) {
      await t.load();
    }
    return t.requireActiveTenantId();
  }

  /// صافي المبيعات بين يومين (شاملين) — لنسبة المصاريف من المبيعات.
  Future<double> netSalesBetween(DateTime from, DateTime to) async {
    final db = await DatabaseHelper().database;
    final tid = await _tenantId();
    return ReportsSqlOps.sumSalesNet(
      db,
      tid,
      DateTime(from.year, from.month, from.day).toIso8601String(),
      DateTime(to.year, to.month, to.day, 23, 59, 59).toIso8601String(),
    );
  }

  /// SQL fragment for the sales-only filter, mirrored on the class for
  /// historical readability inside `loadSnapshot`'s helpers.
  static const String _salesTypeInSql = _kSalesTypeInSql;

  Future<ReportsSnapshot> loadSnapshot(ReportDateRange range) async {
    final tid = await _tenantId();
    final db = await _db.database;
    final from = range.fromIso;
    final to = range.toIso;

    // Ensure expenses tables exist on older DBs before any read touches them.
    await ensureExpensesSchema(db);

    final salesByTypeFils = await ReportsSqlOps.salesByTypeFils(
      db,
      tid,
      from,
      to,
    );
    final salesByType = {
      for (final e in salesByTypeFils.entries) e.key: e.value / 1000.0,
    };
    final netReturnsFils = await ReportsSqlOps.returnsTotalsFils(
      db,
      tid,
      from,
      to,
    );
    final expensesTotalFils = await ReportsSqlOps.sumExpensesFils(
      db,
      tid,
      from,
      to,
    );
    final netReturns = netReturnsFils / 1000.0;
    final expensesTotal = expensesTotalFils / 1000.0;
    final invCount = await ReportsSqlOps.countInvoices(
      db,
      tid,
      from,
      to,
      returned: false,
    );
    final retCount = await ReportsSqlOps.countInvoices(
      db,
      tid,
      from,
      to,
      returned: true,
    );
    final daily = await _dailySales(db, tid, from, to);
    final dailyExpenses = await _dailyExpenses(db, tid, from, to);
    final dailySalesByType = await _dailySalesByType(db, tid, from, to);
    final topCust = await _topCustomers(db, tid, from, to);
    final topProd = await _topProducts(db, tid, from, to);
    final debtors = await ReportsSqlOps.debtors(db, tid);
    final debtSummary = await OpenCreditDebtQueries.summary(db, tid);
    final inst = await _installmentsInRange(db, tid, from, to);
    final staff = await _staffSales(db, tid, from, to);
    final dailyStaff = await _dailySalesByStaff(db, tid, from, to);
    final marginStats = await _marginStats(
      db,
      tid,
      from,
      to,
      expensesTotal: expensesTotal,
    );
    final dailyMargin = await _dailyMargin(db, tid, from, to);
    final productMargins = await _productMargins(db, tid, from, to);
    final loyalty = await _loyaltyInvoiceTotals(db, tid, from, to);

    final netSalesFils = await ReportsSqlOps.sumSalesNetFils(db, tid, from, to);
    final netSales = netSalesFils / 1000.0;

    return ReportsSnapshot(
      range: range,
      salesNet: netSales,
      returnsTotal: netReturns,
      expensesTotal: expensesTotal,
      invoiceCount: invCount,
      returnCount: retCount,
      salesByType: salesByType,
      salesByTypeFils: salesByTypeFils,
      dailySales: daily,
      dailyExpenses: dailyExpenses,
      dailySalesByType: dailySalesByType,
      dailySalesByStaff: dailyStaff,
      dailyMargin: dailyMargin,
      productMargins: productMargins,
      topCustomers: topCust,
      topProducts: topProd,
      debtors: debtors,
      debtTotalFils: (debtSummary.totalOpen * 1000).round(),
      debtorCount: debtSummary.debtorCount,
      installmentPlansInRange: inst.plans,
      installmentTotals: inst.totals,
      staffSales: staff,
      estimatedGrossMargin: marginStats.available
          ? marginStats.grossMargin
          : null,
      marginStats: marginStats,
      loyaltyRedeemedInRange: loyalty.$1,
      loyaltyEarnedInRange: loyalty.$2,
    );
  }

  Future<List<DailyAmountPoint>> _dailyExpenses(
    Database db,
    int tenantId,
    String from,
    String to,
  ) async {
    final rows = await db.rawQuery(
      '''
      SELECT substr(occurredAt, 1, 10) AS d,
             COALESCE(SUM(${MoneySql.expenseProfitFils}), 0) AS s_fils
      FROM expenses
      WHERE tenantId = ?
        AND deleted_at IS NULL
        AND IFNULL(status, 'paid') = 'paid'
        AND occurredAt >= ? AND occurredAt <= ?
      GROUP BY substr(occurredAt, 1, 10)
      ORDER BY d ASC
      ''',
      [tenantId, from, to],
    );
    return rows
        .map(
          (r) => DailyAmountPoint(
            dayLabel: r['d']?.toString() ?? '',
            amount: ((r['s_fils'] as num?)?.toInt() ?? 0) / 1000.0,
          ),
        )
        .toList();
  }

  Future<List<DailyByTypePoint>> _dailySalesByType(
    Database db,
    int tenantId,
    String from,
    String to,
  ) async {
    final rows = await db.rawQuery(
      '''
      SELECT substr(date, 1, 10) AS d,
             type AS t,
             COALESCE(SUM(${MoneySql.invoiceTotalFils}), 0) AS s_fils
      FROM invoices
      WHERE tenantId = ?
        AND deleted_at IS NULL
        AND IFNULL(isReturned, 0) = 0
        AND $_salesTypeInSql
        AND date >= ? AND date <= ?
      GROUP BY substr(date, 1, 10), type
      ORDER BY d ASC
      ''',
      [tenantId, from, to],
    );
    return rows
        .map(
          (r) => DailyByTypePoint(
            dayLabel: r['d']?.toString() ?? '',
            typeIdx: (r['t'] as num?)?.toInt() ?? -1,
            amount: ((r['s_fils'] as num?)?.toInt() ?? 0) / 1000.0,
          ),
        )
        .toList();
  }

  Future<List<DailyByLabelPoint>> _dailySalesByStaff(
    Database db,
    int tenantId,
    String from,
    String to,
  ) async {
    // نقيّد السلاسل إلى أعلى 5 موظفين لتفادي ازدحام الرسم/الاستعلام.
    final rows = await db.rawQuery(
      '''
      WITH top_staff AS (
        SELECT IFNULL(NULLIF(TRIM(createdByUserName), ''), '(غير معروف)') AS u,
               COALESCE(SUM(${MoneySql.invoiceTotalFils}), 0) AS s_fils
        FROM invoices
        WHERE tenantId = ?
          AND deleted_at IS NULL
          AND IFNULL(isReturned, 0) = 0
          AND $_salesTypeInSql
          AND date >= ? AND date <= ?
        GROUP BY 1
        ORDER BY s_fils DESC
        LIMIT 5
      )
      SELECT substr(date, 1, 10) AS d,
             IFNULL(NULLIF(TRIM(createdByUserName), ''), '(غير معروف)') AS u,
             COALESCE(SUM(${MoneySql.invoiceTotalFils}), 0) AS s_fils
      FROM invoices
      WHERE tenantId = ?
        AND deleted_at IS NULL
        AND IFNULL(isReturned, 0) = 0
        AND $_salesTypeInSql
        AND date >= ? AND date <= ?
        AND IFNULL(NULLIF(TRIM(createdByUserName), ''), '(غير معروف)') IN (SELECT u FROM top_staff)
      GROUP BY substr(date, 1, 10), u
      ORDER BY d ASC
      ''',
      [tenantId, from, to, tenantId, from, to],
    );
    return rows
        .map(
          (r) => DailyByLabelPoint(
            dayLabel: r['d']?.toString() ?? '',
            label: r['u']?.toString() ?? '',
            amount: ((r['s_fils'] as num?)?.toInt() ?? 0) / 1000.0,
          ),
        )
        .toList();
  }

  Future<List<DailySalesPoint>> _dailySales(
    Database db,
    int tenantId,
    String from,
    String to,
  ) async {
    final rows = await db.rawQuery(
      '''
      SELECT substr(date, 1, 10) AS d, COALESCE(SUM(${MoneySql.invoiceTotalFils}), 0) AS s_fils
      FROM invoices
      WHERE tenantId = ?
        AND deleted_at IS NULL
        AND IFNULL(isReturned, 0) = 0
        AND $_salesTypeInSql
        AND date >= ? AND date <= ?
      GROUP BY substr(date, 1, 10)
      ORDER BY d ASC
      ''',
      [tenantId, from, to],
    );
    return rows
        .map(
          (r) => DailySalesPoint(
            dayLabel: r['d']?.toString() ?? '',
            amount: ((r['s_fils'] as num?)?.toInt() ?? 0) / 1000.0,
          ),
        )
        .toList();
  }

  Future<List<NamedAmountRow>> _topCustomers(
    Database db,
    int tenantId,
    String from,
    String to,
  ) async {
    final rows = await db.rawQuery(
      '''
      SELECT TRIM(customerName) AS n,
             COALESCE(SUM(${MoneySql.invoiceTotalFils}), 0) AS s_fils,
             COUNT(*) AS c
      FROM invoices
      WHERE tenantId = ?
        AND deleted_at IS NULL
        AND IFNULL(isReturned, 0) = 0
        AND $_salesTypeInSql
        AND date >= ? AND date <= ?
        AND IFNULL(customerName, '') != ''
      GROUP BY TRIM(customerName)
      ORDER BY s_fils DESC
      LIMIT 20
      ''',
      [tenantId, from, to],
    );
    return rows
        .map(
          (r) => NamedAmountRow(
            name: r['n']?.toString() ?? '',
            amount: ((r['s_fils'] as num?)?.toInt() ?? 0) / 1000.0,
            count: (r['c'] as num?)?.toInt(),
          ),
        )
        .toList();
  }

  Future<List<ProductSalesRow>> _topProducts(
    Database db,
    int tenantId,
    String from,
    String to,
  ) async {
    final rows = await db.rawQuery(
      '''
      SELECT ii.productName AS n,
             COALESCE(SUM(ii.quantity), 0) AS q,
             COALESCE(SUM(${MoneySql.invoiceItemTotalFilsOf('ii')}), 0) AS t_fils
      FROM invoice_items ii
      INNER JOIN invoices inv ON inv.id = ii.invoiceId
      WHERE inv.tenantId = ?
        AND inv.deleted_at IS NULL
        AND ii.deleted_at IS NULL
        AND IFNULL(inv.isReturned, 0) = 0
        AND inv.$_salesTypeInSql
        AND inv.date >= ? AND inv.date <= ?
      GROUP BY ii.productName
      ORDER BY t_fils DESC
      LIMIT 20
      ''',
      [tenantId, from, to],
    );
    return rows
        .map(
          (r) => ProductSalesRow(
            name: r['n']?.toString() ?? '',
            qty: (r['q'] as num?)?.toDouble() ?? 0,
            revenue: ((r['t_fils'] as num?)?.toInt() ?? 0) / 1000.0,
          ),
        )
        .toList();
  }

  Future<({List<InstallmentPlanRow> plans, InstallmentTotals totals})>
  _installmentsInRange(
    Database db,
    int tenantId,
    String from,
    String to,
  ) async {
    List<Map<String, Object?>> rows;
    try {
      rows = await db.rawQuery(
        '''
      SELECT p.id AS pid,
             p.customerName AS cn,
             p.totalAmount AS ta,
             p.paidAmount AS pa,
             p.invoiceId AS iid
      FROM installment_plans p
      INNER JOIN invoices i ON i.id = p.invoiceId
      WHERE i.tenantId = ?
        AND i.deleted_at IS NULL
        AND i.date >= ? AND i.date <= ?
      ORDER BY (p.totalAmount - p.paidAmount) DESC
      ''',
        [tenantId, from, to],
      );
    } catch (e, st) {
      AppLogger.warn(
        'ReportsRepository',
        'installmentsInRange failed for tenant=$tenantId: $e',
      );
      AppLogger.error(
        'ReportsRepository',
        'installmentsInRange stacktrace',
        null,
        st,
      );
      rows = const [];
    }
    double sumDue = 0, sumPaid = 0, sumRem = 0;
    final plans = <InstallmentPlanRow>[];
    for (final r in rows) {
      final ta = (r['ta'] as num?)?.toDouble() ?? 0;
      final pa = (r['pa'] as num?)?.toDouble() ?? 0;
      final rem = ta - pa;
      sumDue += ta;
      sumPaid += pa;
      sumRem += rem;
      plans.add(
        InstallmentPlanRow(
          planId: (r['pid'] as num).toInt(),
          customerName: r['cn']?.toString() ?? '',
          totalAmount: ta,
          paidAmount: pa,
          remaining: rem,
          invoiceId: r['iid'] as int?,
        ),
      );
    }
    final totals = InstallmentTotals(
      planCount: plans.length,
      totalDue: sumDue,
      totalPaid: sumPaid,
      totalRemaining: sumRem,
    );
    return (plans: plans, totals: totals);
  }

  Future<List<StaffSalesRow>> _staffSales(
    Database db,
    int tenantId,
    String from,
    String to,
  ) async {
    final rows = await db.rawQuery(
      '''
      SELECT IFNULL(NULLIF(TRIM(createdByUserName), ''), '(غير معروف)') AS u,
             COUNT(*) AS c,
             COALESCE(SUM(${MoneySql.invoiceTotalFils}), 0) AS s_fils
      FROM invoices
      WHERE tenantId = ?
        AND deleted_at IS NULL
        AND IFNULL(isReturned, 0) = 0
        AND $_salesTypeInSql
        AND date >= ? AND date <= ?
      GROUP BY 1
      ORDER BY s_fils DESC
      ''',
      [tenantId, from, to],
    );
    return rows
        .map(
          (r) => StaffSalesRow(
            staffLabel: r['u']?.toString() ?? '',
            invoiceCount: (r['c'] as num?)?.toInt() ?? 0,
            salesTotal: ((r['s_fils'] as num?)?.toInt() ?? 0) / 1000.0,
          ),
        )
        .toList();
  }

  /// حساب الهامش الإجمالي والصافي مع مؤشرات جودة البيانات.
  ///
  /// التسلسل الهرمي للتكلفة (من الأدق للأقل):
  ///   1) `invoice_items.unitCost` — تكلفة مثبّتة لحظة البيع.
  ///   2) `products.buyPrice` — آخر سعر شراء حالي (Fallback).
  ///   3) 0 — يُعدّ كسطر بدون تكلفة ويُعلَّم في الإحصائيات.
  ///
  /// معالجات متقدمة:
  ///   - توزيع الخصم على الفاتورة (discount + loyaltyDiscount) نسبياً على كل سطر.
  ///   - المرتجعات: تُطرح إيراداتها وتكلفتها من الصافي (sign = -1).
  ///
  /// التغطية: نحسب كم سطر مثبّت vs. Fallback vs. بدون تكلفة حتى يظهر للمستخدم
  /// مدى موثوقية الرقم.
  Future<MarginStats> _marginStats(
    Database db,
    int tenantId,
    String from,
    String to, {
    required double expensesTotal,
  }) async {
    try {
      final rows = await db.rawQuery(
        '''
        SELECT
          COALESCE(SUM(
            (CASE WHEN IFNULL(inv.isReturned, 0) = 0 THEN 1 ELSE -1 END) *
            (
              ii.total -
              CASE WHEN IFNULL(t.gross, 0) > 0
                   THEN ii.total * (IFNULL(inv.discount, 0) + IFNULL(inv.loyaltyDiscount, 0)) / t.gross
                   ELSE 0
              END
            )
          ), 0) AS revenue,
          COALESCE(SUM(
            (CASE WHEN IFNULL(inv.isReturned, 0) = 0 THEN 1 ELSE -1 END) *
            CASE
              WHEN ii.unitCost IS NOT NULL THEN ii.unitCost * ii.quantity
              WHEN p.buyPrice IS NOT NULL   THEN p.buyPrice * ii.quantity
              ELSE 0
            END
          ), 0) AS cost,
          SUM(CASE WHEN IFNULL(inv.isReturned,0) = 0 THEN 1 ELSE 0 END) AS totalLines,
          SUM(CASE WHEN IFNULL(inv.isReturned,0) = 0 AND ii.unitCost IS NOT NULL THEN 1 ELSE 0 END) AS stamped,
          SUM(CASE WHEN IFNULL(inv.isReturned,0) = 0 AND ii.unitCost IS NULL AND p.buyPrice IS NOT NULL THEN 1 ELSE 0 END) AS fallback,
          SUM(CASE WHEN IFNULL(inv.isReturned,0) = 0 AND ii.unitCost IS NULL AND p.buyPrice IS NULL THEN 1 ELSE 0 END) AS zeroCost
        FROM invoice_items ii
        INNER JOIN invoices inv ON inv.id = ii.invoiceId
        LEFT JOIN products p ON p.id = ii.productId
        LEFT JOIN (
          SELECT invoiceId, SUM(total) AS gross
          FROM invoice_items
          WHERE deleted_at IS NULL
          GROUP BY invoiceId
        ) t ON t.invoiceId = inv.id
        WHERE inv.tenantId = ?
          AND inv.deleted_at IS NULL
          AND ii.deleted_at IS NULL
          AND inv.$_salesTypeInSql
          AND inv.date >= ? AND inv.date <= ?
        ''',
        [tenantId, from, to],
      );
      if (rows.isEmpty) {
        return MarginStats(
          revenueNet: 0,
          cost: 0,
          grossMargin: 0,
          expenses: expensesTotal,
          netProfit: -expensesTotal,
          marginPct: null,
          totalLines: 0,
          linesStamped: 0,
          linesFallbackBuyPrice: 0,
          linesZeroCost: 0,
          available: true,
        );
      }
      final r = rows.first;
      final revenue = (r['revenue'] as num?)?.toDouble() ?? 0.0;
      final cost = (r['cost'] as num?)?.toDouble() ?? 0.0;
      final total = (r['totalLines'] as num?)?.toInt() ?? 0;
      final stamped = (r['stamped'] as num?)?.toInt() ?? 0;
      final fb = (r['fallback'] as num?)?.toInt() ?? 0;
      final zc = (r['zeroCost'] as num?)?.toInt() ?? 0;
      final gross = revenue - cost;
      return MarginStats(
        revenueNet: revenue,
        cost: cost,
        grossMargin: gross,
        expenses: expensesTotal,
        netProfit: gross - expensesTotal,
        marginPct: revenue > 0 ? (gross / revenue) * 100.0 : null,
        totalLines: total,
        linesStamped: stamped,
        linesFallbackBuyPrice: fb,
        linesZeroCost: zc,
        available: true,
      );
    } catch (e, st) {
      AppLogger.warn(
        'ReportsRepository',
        'marginStats failed for tenant=$tenantId: $e',
      );
      AppLogger.error('ReportsRepository', 'marginStats stacktrace', null, st);
      return MarginStats(
        revenueNet: 0,
        cost: 0,
        grossMargin: 0,
        expenses: expensesTotal,
        netProfit: -expensesTotal,
        marginPct: null,
        totalLines: 0,
        linesStamped: 0,
        linesFallbackBuyPrice: 0,
        linesZeroCost: 0,
        available: false,
      );
    }
  }

  /// سلسلة يومية للهامش (إيراد، تكلفة) — تستخدم نفس منطق _marginStats
  /// (توزيع الخصم + معالجة المرتجعات + سلسلة Fallback للتكلفة).
  Future<List<DailyMarginPoint>> _dailyMargin(
    Database db,
    int tenantId,
    String from,
    String to,
  ) async {
    try {
      final rows = await db.rawQuery(
        '''
        SELECT
          substr(inv.date, 1, 10) AS d,
          COALESCE(SUM(
            (CASE WHEN IFNULL(inv.isReturned, 0) = 0 THEN 1 ELSE -1 END) *
            (
              ii.total -
              CASE WHEN IFNULL(t.gross, 0) > 0
                   THEN ii.total * (IFNULL(inv.discount, 0) + IFNULL(inv.loyaltyDiscount, 0)) / t.gross
                   ELSE 0
              END
            )
          ), 0) AS revenue,
          COALESCE(SUM(
            (CASE WHEN IFNULL(inv.isReturned, 0) = 0 THEN 1 ELSE -1 END) *
            CASE
              WHEN ii.unitCost IS NOT NULL THEN ii.unitCost * ii.quantity
              WHEN p.buyPrice IS NOT NULL   THEN p.buyPrice * ii.quantity
              ELSE 0
            END
          ), 0) AS cost
        FROM invoice_items ii
        INNER JOIN invoices inv ON inv.id = ii.invoiceId
        LEFT JOIN products p ON p.id = ii.productId
        LEFT JOIN (
          SELECT invoiceId, SUM(total) AS gross
          FROM invoice_items
          WHERE deleted_at IS NULL
          GROUP BY invoiceId
        ) t ON t.invoiceId = inv.id
        WHERE inv.tenantId = ?
          AND inv.deleted_at IS NULL
          AND ii.deleted_at IS NULL
          AND inv.$_salesTypeInSql
          AND inv.date >= ? AND inv.date <= ?
        GROUP BY substr(inv.date, 1, 10)
        ORDER BY d ASC
        ''',
        [tenantId, from, to],
      );
      return rows
          .map(
            (r) => DailyMarginPoint(
              dayLabel: r['d']?.toString() ?? '',
              revenue: (r['revenue'] as num?)?.toDouble() ?? 0.0,
              cost: (r['cost'] as num?)?.toDouble() ?? 0.0,
            ),
          )
          .toList();
    } catch (e, st) {
      AppLogger.warn(
        'ReportsRepository',
        'dailyMargin failed for tenant=$tenantId: $e',
      );
      AppLogger.error('ReportsRepository', 'dailyMargin stacktrace', null, st);
      return const [];
    }
  }

  /// أعلى/أدنى المنتجات هامشاً — نعيد كل المنتجات في الفترة ويُرتّب في الـ UI.
  Future<List<ProductMarginRow>> _productMargins(
    Database db,
    int tenantId,
    String from,
    String to,
  ) async {
    try {
      final rows = await db.rawQuery(
        '''
        SELECT
          ii.productId AS pid,
          COALESCE(NULLIF(TRIM(ii.productName), ''), p.name, '(بدون اسم)') AS name,
          COALESCE(SUM(
            (CASE WHEN IFNULL(inv.isReturned, 0) = 0 THEN 1 ELSE -1 END) * ii.quantity
          ), 0) AS qty,
          COALESCE(SUM(
            (CASE WHEN IFNULL(inv.isReturned, 0) = 0 THEN 1 ELSE -1 END) *
            (
              ii.total -
              CASE WHEN IFNULL(t.gross, 0) > 0
                   THEN ii.total * (IFNULL(inv.discount, 0) + IFNULL(inv.loyaltyDiscount, 0)) / t.gross
                   ELSE 0
              END
            )
          ), 0) AS revenue,
          COALESCE(SUM(
            (CASE WHEN IFNULL(inv.isReturned, 0) = 0 THEN 1 ELSE -1 END) *
            CASE
              WHEN ii.unitCost IS NOT NULL THEN ii.unitCost * ii.quantity
              WHEN p.buyPrice IS NOT NULL   THEN p.buyPrice * ii.quantity
              ELSE 0
            END
          ), 0) AS cost
        FROM invoice_items ii
        INNER JOIN invoices inv ON inv.id = ii.invoiceId
        LEFT JOIN products p ON p.id = ii.productId
        LEFT JOIN (
          SELECT invoiceId, SUM(total) AS gross
          FROM invoice_items
          WHERE deleted_at IS NULL
          GROUP BY invoiceId
        ) t ON t.invoiceId = inv.id
        WHERE inv.tenantId = ?
          AND inv.deleted_at IS NULL
          AND ii.deleted_at IS NULL
          AND inv.$_salesTypeInSql
          AND inv.date >= ? AND inv.date <= ?
        GROUP BY ii.productId, name
        HAVING ABS(revenue) > 0.0001 OR ABS(cost) > 0.0001
        ORDER BY (revenue - cost) DESC
        LIMIT 200
        ''',
        [tenantId, from, to],
      );
      return rows
          .map(
            (r) => ProductMarginRow(
              productId: (r['pid'] as num?)?.toInt(),
              name: r['name']?.toString() ?? '',
              qty: (r['qty'] as num?)?.toDouble() ?? 0.0,
              revenue: (r['revenue'] as num?)?.toDouble() ?? 0.0,
              cost: (r['cost'] as num?)?.toDouble() ?? 0.0,
            ),
          )
          .toList();
    } catch (e, st) {
      AppLogger.warn(
        'ReportsRepository',
        'productMargins failed for tenant=$tenantId: $e',
      );
      AppLogger.error(
        'ReportsRepository',
        'productMargins stacktrace',
        null,
        st,
      );
      return const [];
    }
  }

  Future<(double redeemed, double earned)> _loyaltyInvoiceTotals(
    Database db,
    int tenantId,
    String from,
    String to,
  ) async {
    try {
      final rows = await db.rawQuery(
        '''
        SELECT COALESCE(ROUND(SUM(loyaltyDiscount) * 1000), 0) AS r_fils,
               COALESCE(SUM(loyaltyPointsEarned), 0) AS e
        FROM invoices
        WHERE tenantId = ?
          AND deleted_at IS NULL
          AND IFNULL(isReturned, 0) = 0
          AND $_salesTypeInSql
          AND date >= ? AND date <= ?
        ''',
        [tenantId, from, to],
      );
      if (rows.isEmpty) return (0.0, 0.0);
      final r = ((rows.first['r_fils'] as num?)?.toInt() ?? 0) / 1000.0;
      final e = (rows.first['e'] as num?)?.toDouble() ?? 0;
      return (r, e);
    } catch (e, st) {
      AppLogger.warn(
        'ReportsRepository',
        'loyaltyInvoiceTotals failed for tenant=$tenantId: $e',
      );
      AppLogger.error(
        'ReportsRepository',
        'loyaltyInvoiceTotals stacktrace',
        null,
        st,
      );
      return (0.0, 0.0);
    }
  }
}
