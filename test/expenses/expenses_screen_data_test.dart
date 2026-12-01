// خطة المصروفات م3: ما تقرؤه الشاشة الجديدة.
// فلتر «من أين دُفع»، ملف Excel، والمقارنة بالفترة السابقة.
import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:naboo/models/expense.dart';
import 'package:naboo/screens/expenses/expenses_export.dart';
import 'package:naboo/services/database_helper.dart';
import 'package:naboo/services/expense_analytics.dart';
import 'package:naboo/services/tenant_context.dart';
import 'package:naboo/utils/simple_xlsx.dart';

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
    TenantContext.instance.set('expenses-screen-data-test');
    addTearDown(TenantContext.instance.clear);
    h = OilChangeTestHarness.instance;
    await h.reset();
    tid = await h.tenantId();
    final cats = await dbh.getExpenseCategories();
    catId = (cats.first['id'] as num).toInt();
  });

  test('فلتر «من أين دُفع» في القائمة والمجموع، والصفوف القديمة تُعدّ من الصندوق',
      () async {
    final now = DateTime.now();
    await dbh.insertExpense(
        tenantId: tid, categoryId: catId, amount: 1000, occurredAt: now, status: 'paid');
    await dbh.insertExpense(
        tenantId: tid,
        categoryId: catId,
        amount: 2000,
        occurredAt: now,
        status: 'paid',
        affectsCash: false,
        extra: const {'paymentSource': 'outside'});
    // صف قديم بلا مصدر محفوظ.
    final db = await h.database;
    final oldId = await dbh.insertExpense(
        tenantId: tid, categoryId: catId, amount: 4000, occurredAt: now, status: 'paid');
    await db.update('expenses', {'paymentSource': null}, where: 'id = ?', whereArgs: [oldId]);

    final from = DateTime(now.year, now.month, now.day);
    Future<double> sum(String? src) => dbh.sumExpensesFiltered(
        from: from, to: from, status: 'paid', paySource: src, tenantId: tid);
    expect(await sum(null), 7000);
    expect(await sum(ExpensePaySource.cash), 5000);
    expect(await sum(ExpensePaySource.outside), 2000);
    final rows = await dbh.getExpenses(
        from: from, to: from, paySource: ExpensePaySource.outside, tenantId: tid);
    expect(rows.length, 1);
    expect((rows.single['amount'] as num).toDouble(), 2000);
  });

  test('ملف Excel: صف عناوين، أرقام تُجمع، اتجاه من اليمين', () async {
    final now = DateTime.now();
    final id = await dbh.insertExpense(
        tenantId: tid,
        categoryId: catId,
        amount: 12500,
        occurredAt: now,
        status: 'pending',
        description: 'فاتورة <كهرباء> & ماء');
    final e = ExpenseEntry.fromJoinedRow((await dbh.getExpenseJoinedById(id, tenantId: tid))!);
    final bytes = ExpensesExport.buildXlsx([e]);
    final zip = ZipDecoder().decodeBytes(bytes);
    final names = zip.files.map((f) => f.name).toSet();
    expect(names, containsAll(['[Content_Types].xml', 'xl/workbook.xml', 'xl/worksheets/sheet1.xml', 'xl/styles.xml']));
    final sheet = utf8.decode(zip.findFile('xl/worksheets/sheet1.xml')!.content as List<int>);
    expect(sheet, contains('rightToLeft="1"'));
    expect(sheet, contains('<v>12500.0</v>'));
    expect(sheet, contains('فاتورة &lt;كهرباء&gt; &amp; ماء'));
    expect(sheet, contains('مستحق'));
    expect(sheet.split('<row ').length - 1, 2);
    // عمود واحد لكل عنوان.
    expect(ExpensesExport.rowOf(e).length, ExpensesExport.headers.length);
    expect(SimpleXlsx.build(sheetName: 'x', headers: const ['a'], rows: const []).isNotEmpty, isTrue);
  });

  test('الفترة السابقة بنفس عدد الأيام وتنتهي قبل البداية بيوم', () {
    final r = ExpenseAnalytics.previousRange(DateTime(2026, 11, 1), DateTime(2026, 11, 30));
    expect(r.to, DateTime(2026, 10, 31));
    expect(r.from, DateTime(2026, 10, 2));
    final d = ExpenseAnalytics.previousRange(DateTime(2026, 3, 5), DateTime(2026, 3, 5));
    expect(d.from, DateTime(2026, 3, 4));
    expect(d.to, DateTime(2026, 3, 4));
  });

  test('التحليلات: المدفوع فقط، مقارنة بالسابقة، وتصنيف غاب هذه الفترة يظهر بصفر',
      () async {
    final cats = await dbh.getExpenseCategories();
    final other = (cats[1]['id'] as num).toInt();
    final from = DateTime(2026, 6, 1);
    final to = DateTime(2026, 6, 30);
    await dbh.insertExpense(
        tenantId: tid, categoryId: catId, amount: 3000, occurredAt: DateTime(2026, 6, 10), status: 'paid');
    await dbh.insertExpense(
        tenantId: tid, categoryId: catId, amount: 9999, occurredAt: DateTime(2026, 6, 11), status: 'pending');
    await dbh.insertExpense(
        tenantId: tid, categoryId: catId, amount: 2000, occurredAt: DateTime(2026, 5, 20), status: 'paid');
    await dbh.insertExpense(
        tenantId: tid, categoryId: other, amount: 500, occurredAt: DateTime(2026, 5, 21), status: 'paid');
    final a = await ExpenseAnalytics.load(from: from, to: to, tenantId: tid);
    expect(a.total, 3000);
    expect(a.previousTotal, 2500);
    final main = a.byCategory.firstWhere((r) => r.categoryId == catId);
    expect(main.total, 3000);
    expect(main.previous, 2000);
    expect(main.changePct, closeTo(50, 0.01));
    final gone = a.byCategory.firstWhere((r) => r.categoryId == other);
    expect(gone.total, 0);
    expect(gone.previous, 500);
    expect(a.monthly.length, 12);
  });
}
