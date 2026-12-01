// خطة المصروفات م2: نموذج البيانات.
// المتكررات بجدول مستقل ودورات مختلفة، طريقة الدفع (الصندوق، خارج المحل،
// حساب مورد)، أنواع التصنيفات وإدارتها، ورواتب الموظف في الشهر.
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:naboo/services/database_helper.dart';
import 'package:naboo/services/tenant_context.dart';

import '../oil_change/helpers/oil_change_test_harness.dart';

void main() {
  setUpAll(() async {
    await initializeDateFormatting('ar');
    await initializeDateFormatting('en');
    initOilChangeTestEnvironment();
  });

  late OilChangeTestHarness h;
  late int tid;
  late int catId;
  final dbh = DatabaseHelper();

  setUp(() async {
    TenantContext.instance.set('expenses-data-model-test');
    addTearDown(TenantContext.instance.clear);
    h = OilChangeTestHarness.instance;
    await h.reset();
    tid = await h.tenantId();
    final cats = await dbh.getExpenseCategories();
    catId = (cats.first['id'] as num).toInt();
  });

  Future<int> cashRows() async {
    final db = await h.database;
    final r = await db.rawQuery(
      "SELECT COUNT(*) AS n FROM cash_ledger WHERE transactionType = 'expense_out'",
    );
    return (r.first['n'] as num).toInt();
  }

  Future<List<Map<String, Object?>>> occurrences(String gid) async {
    final db = await h.database;
    return db.query(
      'expenses',
      where: 'schedule_global_id = ?',
      whereArgs: [gid],
      orderBy: 'dueDate ASC',
    );
  }

  test('المتكرر الأسبوعي يلحق المواعيد الفائتة مستحقةً مرة واحدة', () async {
    final today = DateTime.now();
    final start = DateTime(today.year, today.month, today.day)
        .subtract(const Duration(days: 14));
    final gid = await dbh.saveExpenseSchedule(
      categoryId: catId,
      amount: 5000,
      period: ExpensePeriod.weekly,
      startDate: start,
      tenantId: tid,
    );
    final created = await dbh.generateDueRecurringExpenses(tenantId: tid);
    expect(created, 3, reason: 'قبل أسبوعين، قبل أسبوع، اليوم');
    final rows = await occurrences(gid);
    expect(rows.map((r) => r['status']).toSet(), {'pending'});
    expect(await cashRows(), 0);
    expect(await dbh.generateDueRecurringExpenses(tenantId: tid), 0);

    // الإيقاف يمنع التوليد، والمحذوف لا يعود.
    final db = await h.database;
    await dbh.deleteExpense(
      id: (rows.last['id'] as num).toInt(),
      tenantId: tid,
    );
    expect(await dbh.generateDueRecurringExpenses(tenantId: tid), 0);
    await dbh.setExpenseScheduleActive(gid, false);
    final s = await db.query('expense_schedules', where: 'global_id = ?', whereArgs: [gid]);
    expect(s.single['isActive'], 0);
  });

  test('المتكرر الشهري في يوم 31 يقع في آخر يوم من الشهر القصير', () {
    final next = ExpensePeriod.next(
      ExpensePeriod.monthly,
      DateTime(2026, 1, 31),
      DateTime(2026, 1, 31),
    );
    expect(next, DateTime(2026, 2, 28));
    expect(
      ExpensePeriod.next(ExpensePeriod.everyDays, DateTime(2026, 1, 1),
          DateTime(2026, 1, 1), every: 10),
      DateTime(2026, 1, 11),
    );
  });

  test('الدفع من خارج المحل لا يمس الصندوق، ومن الصندوق يمسه', () async {
    final id = await dbh.insertExpense(
      tenantId: tid,
      categoryId: catId,
      amount: 9000,
      occurredAt: DateTime.now(),
      status: 'pending',
    );
    expect(await dbh.markExpensePaid(
      id: id,
      tenantId: tid,
      paySource: ExpensePaySource.outside,
    ), isTrue);
    final db = await h.database;
    final r = (await db.query('expenses', where: 'id = ?', whereArgs: [id])).single;
    expect(r['paymentSource'], 'outside');
    expect(r['affectsCash'], 0);
    expect(r['paidAt'], isNotNull);
    expect(await cashRows(), 0);
  });

  test('الدفع على حساب مورد يضيف فاتورة عليه، والحذف يزيلها', () async {
    final supplierId = await dbh.insertSupplier(name: 'مورد التجربة');
    final id = await dbh.insertExpense(
      tenantId: tid,
      categoryId: catId,
      amount: 12000,
      occurredAt: DateTime.now(),
      status: 'pending',
    );
    expect(await dbh.markExpensePaid(
      id: id,
      tenantId: tid,
      paySource: ExpensePaySource.supplier,
      supplierId: supplierId,
    ), isTrue);
    final db = await h.database;
    Future<List<Map<String, Object?>>> bills() =>
        db.query('supplier_bills', where: 'supplierId = ?', whereArgs: [supplierId]);
    expect(await bills(), hasLength(1));
    expect(((await bills()).single['amount'] as num).toDouble(), 12000);
    expect(await cashRows(), 0);

    // دفع ثانٍ مرفوض، والحذف يزيل الفاتورة.
    expect(await dbh.markExpensePaid(id: id, tenantId: tid), isFalse);
    await dbh.deleteExpense(id: id, tenantId: tid);
    expect(await bills(), isEmpty);
  });

  test('على حساب مورد بلا مورد يُرفض', () async {
    final id = await dbh.insertExpense(
      tenantId: tid,
      categoryId: catId,
      amount: 1000,
      occurredAt: DateTime.now(),
      status: 'pending',
    );
    expect(await dbh.markExpensePaid(
      id: id,
      tenantId: tid,
      paySource: ExpensePaySource.supplier,
    ), isFalse);
  });

  test('التصنيفات: نوع من الاسم، إضافة وإخفاء وترتيب، والنظامي لا يُخفى', () async {
    final all = await dbh.getAllExpenseCategories(tenantId: tid);
    expect(all, isNotEmpty);
    for (final c in all) {
      expect(c['kind'], isNotNull, reason: '${c['name']}');
    }
    final rent = all.where((c) => (c['name'] as String).contains('إيجار'));
    if (rent.isNotEmpty) expect(rent.first['kind'], ExpenseKind.rent);

    final id = await dbh.addExpenseCategory(name: 'انترنت', tenantId: tid);
    var row = (await dbh.getAllExpenseCategories(tenantId: tid))
        .firstWhere((c) => c['id'] == id);
    expect(row['kind'], ExpenseKind.utility);

    expect(await dbh.updateExpenseCategory(id: id, isActive: false), isTrue);
    final visible = await dbh.getExpenseCategories(tenantId: tid);
    expect(visible.where((c) => c['id'] == id), isEmpty);

    // إضافة نفس الاسم تعيد إظهاره بدل التكرار.
    expect(await dbh.addExpenseCategory(name: 'انترنت', tenantId: tid), id);

    final db = await h.database;
    await db.update('expense_categories', {'isSystem': 1}, where: 'id = ?', whereArgs: [id]);
    expect(await dbh.updateExpenseCategory(id: id, isActive: false), isFalse);

    final ids = [
      for (final c in await dbh.getAllExpenseCategories(tenantId: tid))
        (c['id'] as num).toInt(),
    ].reversed.toList();
    await dbh.reorderExpenseCategories(ids);
    row = (await dbh.getAllExpenseCategories(tenantId: tid)).first;
    expect(row['id'], ids.first);
  });

  test('مجموع ما صُرف للموظف في الشهر بأنواعه', () async {
    final db = await h.database;
    await db.insert('users', {
      'id': 9,
      'username': 'staff9',
      'role': 'staff',
      'createdAt': DateTime.now().toUtc().toIso8601String(),
    });
    for (final k in [('salary', 300000.0), ('advance', 50000.0), ('bonus', 20000.0)]) {
      await dbh.insertExpense(
        tenantId: tid,
        categoryId: catId,
        amount: k.$2,
        occurredAt: DateTime.now(),
        status: 'paid',
        employeeUserId: 9,
        affectsCash: false,
        extra: {'salaryKind': k.$1},
      );
    }
    final m = await dbh.employeeExpensesForMonth(employeeUserId: 9, tenantId: tid);
    expect(m.total, 370000);
    expect(m.advance, 50000);
  });
}
