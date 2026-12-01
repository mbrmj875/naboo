// خطة المصروفات م1: قواعد المال.
// المتكرر يولد مستحقاً لا يمس الصندوق، «دُفع» وحده يخصم، المستحق والمحذوف لا
// يدخلان في الربح، الحذف ناعم يعيد المبلغ للصندوق، وصلاحيات المصروفات ترث
// حكم مفاتيح الصندوق القديمة حتى يُحفظ لها قرار.
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart' show ConflictAlgorithm;
import 'package:naboo/services/database_helper.dart';
import 'package:naboo/services/permission_service.dart';
import 'package:naboo/services/reports_repository.dart';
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
    TenantContext.instance.set('expenses-money-rules-test');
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

  Future<Map<String, Object?>> row(int id) async {
    final db = await h.database;
    return (await db.query('expenses', where: 'id = ?', whereArgs: [id])).first;
  }

  Future<int> profitExpensesFils() async {
    final db = await h.database;
    return ReportsSqlOps.sumExpensesFils(
      db,
      tid,
      DateTime(2000).toIso8601String(),
      DateTime(2100).toIso8601String(),
    );
  }

  test('المتكرر يولد مستحقاً لا يمس الصندوق، و«دُفع» وحده يخصم', () async {
    final now = DateTime.now();
    final lastMonth = DateTime(now.year, now.month - 1, 1);
    final templateId = await dbh.insertExpense(
      tenantId: tid,
      categoryId: catId,
      amount: 250000,
      occurredAt: lastMonth,
      status: 'paid',
      isRecurring: true,
      recurringDay: 1,
    );
    expect(await cashRows(), 1, reason: 'الأصل مدفوع فعلاً');

    final created = await dbh.generateDueRecurringExpenses(tenantId: tid);
    expect(created, 1);
    final db = await h.database;
    final copies = await db.query(
      'expenses',
      where: 'recurringOriginId = ?',
      whereArgs: [templateId],
    );
    expect(copies, hasLength(1));
    expect(copies.first['status'], 'pending');
    expect(await cashRows(), 1, reason: 'المستحق لا يخرج من الصندوق');

    // إعادة فتح الشاشة لا تكرر المستحق.
    expect(await dbh.generateDueRecurringExpenses(tenantId: tid), 0);

    final copyId = (copies.first['id'] as num).toInt();
    expect(await dbh.markExpensePaid(id: copyId, tenantId: tid), isTrue);
    expect((await row(copyId))['status'], 'paid');
    expect(await cashRows(), 2, reason: 'الدفع يكتب قيد الصندوق');

    // بعد الدفع لا يُولَّد مستحق آخر لنفس الشهر.
    expect(await dbh.generateDueRecurringExpenses(tenantId: tid), 0);
    // ولا يُدفع مرتين.
    expect(await dbh.markExpensePaid(id: copyId, tenantId: tid), isFalse);
    expect(await cashRows(), 2);
  });

  test('مصروف من خارج الصندوق يبقى خارجه عند الدفع والتعديل', () async {
    final id = await dbh.insertExpense(
      tenantId: tid,
      categoryId: catId,
      amount: 40000,
      occurredAt: DateTime.now(),
      status: 'pending',
      affectsCash: false,
    );
    await dbh.markExpensePaid(id: id, tenantId: tid);
    final r = await row(id);
    expect(r['status'], 'paid');
    expect(r['affectsCash'], 0);
    expect(await cashRows(), 0);
  });

  test('الربح يعدّ المدفوع فقط، لا المستحق ولا المحذوف', () async {
    final today = DateTime.now();
    await dbh.insertExpense(
      tenantId: tid,
      categoryId: catId,
      amount: 10000,
      occurredAt: today,
      status: 'paid',
    );
    await dbh.insertExpense(
      tenantId: tid,
      categoryId: catId,
      amount: 7000,
      occurredAt: today,
      status: 'pending',
    );
    final deleted = await dbh.insertExpense(
      tenantId: tid,
      categoryId: catId,
      amount: 3000,
      occurredAt: today,
      status: 'paid',
    );
    await dbh.deleteExpense(id: deleted, tenantId: tid, actorName: 'المالك');

    expect(await profitExpensesFils(), 10000 * 1000);

    final paid = await dbh.sumExpensesFiltered(
      from: today,
      to: today,
      status: 'paid',
      tenantId: tid,
    );
    expect(paid, 10000);
    final count = await dbh.countExpensesFiltered(
      from: today,
      to: today,
      status: 'paid',
      tenantId: tid,
    );
    expect(count, 1);

    final quick = await dbh.expenseQuickTotals(tenantId: tid);
    expect(quick.todayPaid, 10000);
    expect(quick.monthPaid, 10000);
    expect(quick.pendingTotal, 7000);
    expect(quick.pendingCount, 1);
  });

  test('الحذف ناعم: يبقى في القاعدة، يختفي من القوائم، ويعيد المبلغ للصندوق',
      () async {
    final today = DateTime.now();
    final id = await dbh.insertExpense(
      tenantId: tid,
      categoryId: catId,
      amount: 15000,
      occurredAt: today,
      status: 'paid',
    );
    expect(await cashRows(), 1);

    await dbh.deleteExpense(id: id, tenantId: tid, actorName: 'المالك');

    final r = await row(id);
    expect(r['deleted_at'], isNotNull);
    expect(r['cashLedgerId'], isNull);
    expect(await cashRows(), 0);
    final listed = await dbh.getExpenses(from: today, to: today, tenantId: tid);
    expect(listed.where((e) => e['id'] == id), isEmpty);

    final db = await h.database;
    final log = await db.query(
      'activity_logs',
      where: "type = 'expense_deleted' AND refId = ?",
      whereArgs: [id],
    );
    expect(log.single['details'].toString(), contains('المالك'));
  });

  test('صلاحيات المصروفات ترث حكم مفاتيح الصندوق حتى يُحفظ لها قرار', () async {
    final db = await h.database;
    for (final id in [7, 8]) {
      await db.insert('users', {
        'id': id,
        'username': 'staff$id',
        'role': 'staff',
        'createdAt': DateTime.now().toUtc().toIso8601String(),
      });
    }
    Future<void> allow(int userId, String key, bool v) => db.insert('user_permissions', {
          'tenantId': tid,
          'userId': userId,
          'permissionKey': key,
          'isAllowed': v ? 1 : 0,
          'updatedAt': DateTime.now().toUtc().toIso8601String(),
        }, conflictAlgorithm: ConflictAlgorithm.replace);

    // موظف كان يملك القيد اليدوي في الصندوق → يملك تعديل المصروفات.
    await allow(7, PermissionKeys.cashManual, true);
    var map = await PermissionService.instance
        .getUserPermissionMapForEdit(userId: 7, roleKey: 'staff');
    expect(map[PermissionKeys.expensesManage], isTrue);

    // قرار صريح يغلب الوراثة.
    await allow(7, PermissionKeys.expensesManage, false);
    map = await PermissionService.instance
        .getUserPermissionMapForEdit(userId: 7, roleKey: 'staff');
    expect(map[PermissionKeys.expensesManage], isFalse);

    // موظف جديد بلا صفوف: يرى ويسجّل، ولا يعدّل ولا يحذف.
    map = await PermissionService.instance
        .getUserPermissionMapForEdit(userId: 8, roleKey: 'staff');
    expect(map[PermissionKeys.expensesView], isTrue);
    expect(map[PermissionKeys.expensesManage], isFalse);
  });
}
