import 'database_helper.dart';
import 'reports_repository.dart';

/// سطر تصنيف في التحليلات: مجموع الفترة ومجموع الفترة السابقة بنفس الطول.
class ExpenseCategoryCompare {
  const ExpenseCategoryCompare({
    required this.categoryId,
    required this.name,
    required this.icon,
    required this.total,
    required this.previous,
  });

  final int categoryId;
  final String name;
  final String? icon;
  final double total;
  final double previous;

  /// التغير بالنسبة المئوية عن الفترة السابقة (null إن لم يكن قبلها شيء).
  double? get changePct =>
      previous <= 0 ? null : ((total - previous) / previous) * 100;
}

class ExpenseAnalytics {
  const ExpenseAnalytics({
    required this.from,
    required this.to,
    required this.total,
    required this.previousTotal,
    required this.byCategory,
    required this.monthly,
    required this.sales,
  });

  final DateTime from;
  final DateTime to;

  /// المدفوع في الفترة وفي الفترة السابقة بنفس الطول.
  final double total;
  final double previousTotal;
  final List<ExpenseCategoryCompare> byCategory;

  /// آخر 12 شهراً: (أول الشهر، المدفوع).
  final List<({DateTime month, double total})> monthly;

  /// صافي المبيعات في الفترة.
  final double sales;

  double? get shareOfSalesPct => sales <= 0 ? null : (total / sales) * 100;

  /// الفترة السابقة بنفس عدد الأيام وتنتهي قبل [from] بيوم.
  static ({DateTime from, DateTime to}) previousRange(DateTime from, DateTime to) {
    final f = DateTime(from.year, from.month, from.day);
    final t = DateTime(to.year, to.month, to.day);
    final days = t.difference(f).inDays + 1;
    final pTo = f.subtract(const Duration(days: 1));
    return (from: pTo.subtract(Duration(days: days - 1)), to: pTo);
  }

  static Future<ExpenseAnalytics> load({
    required DateTime from,
    required DateTime to,
    int tenantId = 1,
  }) async {
    final dbh = DatabaseHelper();
    final prev = previousRange(from, to);
    final cur = await dbh.sumExpensesByCategory(
      from: from,
      to: to,
      status: 'paid',
      tenantId: tenantId,
    );
    final before = await dbh.sumExpensesByCategory(
      from: prev.from,
      to: prev.to,
      status: 'paid',
      tenantId: tenantId,
    );
    final cats = await dbh.getAllExpenseCategories(tenantId: tenantId);
    final iconOf = {
      for (final c in cats) (c['id'] as num).toInt(): c['icon'] as String?,
    };
    final prevOf = {
      for (final r in before)
        (r['categoryId'] as num).toInt(): (r['total'] as num?)?.toDouble() ?? 0,
    };
    final rows = <ExpenseCategoryCompare>[];
    final seen = <int>{};
    for (final r in cur) {
      final id = (r['categoryId'] as num).toInt();
      seen.add(id);
      rows.add(ExpenseCategoryCompare(
        categoryId: id,
        name: (r['categoryName'] ?? '').toString(),
        icon: iconOf[id],
        total: (r['total'] as num?)?.toDouble() ?? 0,
        previous: prevOf[id] ?? 0,
      ));
    }
    // تصنيف صُرف عليه قبل ولم يُصرف الآن: يظهر بصفر ليُرى النقص.
    for (final r in before) {
      final id = (r['categoryId'] as num).toInt();
      if (seen.contains(id)) continue;
      final p = (r['total'] as num?)?.toDouble() ?? 0;
      if (p <= 0) continue;
      rows.add(ExpenseCategoryCompare(
        categoryId: id,
        name: (r['categoryName'] ?? '').toString(),
        icon: iconOf[id],
        total: 0,
        previous: p,
      ));
    }
    rows.removeWhere((r) => r.total <= 0 && r.previous <= 0);
    rows.sort((a, b) => b.total.compareTo(a.total));

    final monthly = await monthlyTotals(months: 12, tenantId: tenantId);
    final sales = await _salesTotal(from, to);
    return ExpenseAnalytics(
      from: from,
      to: to,
      total: rows.fold(0.0, (s, r) => s + r.total),
      previousTotal: rows.fold(0.0, (s, r) => s + r.previous),
      byCategory: rows,
      monthly: monthly,
      sales: sales,
    );
  }

  static Future<List<({DateTime month, double total})>> monthlyTotals({
    int months = 12,
    DateTime? now,
    int tenantId = 1,
  }) async {
    final dbh = DatabaseHelper();
    final db = await dbh.database;
    await ensureExpensesSchema(db);
    final n = now ?? DateTime.now();
    final first = DateTime(n.year, n.month - (months - 1), 1);
    final rows = await db.rawQuery(
      '''
      SELECT substr(occurredAt, 1, 7) AS ym, SUM(amount) AS s
      FROM expenses
      WHERE tenantId = ? AND deleted_at IS NULL AND status = 'paid'
        AND occurredAt >= ?
      GROUP BY ym
      ''',
      [tenantId, first.toIso8601String()],
    );
    final byYm = {
      for (final r in rows) r['ym'].toString(): (r['s'] as num?)?.toDouble() ?? 0,
    };
    return [
      for (var i = 0; i < months; i++)
        () {
          final m = DateTime(first.year, first.month + i, 1);
          final key = '${m.year.toString().padLeft(4, '0')}-${m.month.toString().padLeft(2, '0')}';
          return (month: m, total: byYm[key] ?? 0.0);
        }(),
    ];
  }

  static Future<double> _salesTotal(DateTime from, DateTime to) async {
    try {
      return await ReportsRepository.instance.netSalesBetween(from, to);
    } catch (_) {
      return 0;
    }
  }
}
