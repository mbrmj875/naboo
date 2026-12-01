// خطة الاستيراد، الجزء الرابع: التقارير قبل الاستيراد وبعده (المبيعات والأرباح
// والصندوق لا تتغير؛ الديون والمخزون تتغير بالضبط)، والأداء بألفي زبون.
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/import/column_mapper.dart';
import 'package:naboo/import/committer.dart';
import 'package:naboo/import/parties/party_committer.dart';
import 'package:naboo/import/parties/party_mapper.dart';
import 'package:naboo/import/parties/party_preview.dart';
import 'package:naboo/import/parties/party_schema.dart';
import 'package:naboo/import/product_preview.dart';
import 'package:naboo/import/raw_table.dart';
import 'package:naboo/import/undo.dart';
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
    TenantContext.instance.set('import-reports-test');
    addTearDown(TenantContext.instance.clear);
    h = OilChangeTestHarness.instance;
    await h.reset();
    await h.configureHybrid();
    await DatabaseHelper().runStartupCriticalMigrations();
    tenantId = await h.tenantId();
  });

  final from = DateTime(2000).toIso8601String();
  final to = DateTime(2100).toIso8601String();

  /// ما يجب ألا يتغير بالاستيراد.
  Future<Map<String, Object?>> untouched() async {
    final db = await h.database;
    return {
      'sales': await ReportsSqlOps.sumSalesNetFils(db, tenantId, from, to),
      'byType': await ReportsSqlOps.salesByTypeFils(db, tenantId, from, to),
      'returns': await ReportsSqlOps.returnsTotalsFils(db, tenantId, from, to),
      'invoices': await ReportsSqlOps.countInvoices(
        db,
        tenantId,
        from,
        to,
        returned: false,
      ),
      'expenses': await ReportsSqlOps.sumExpensesFils(db, tenantId, from, to),
      'cash': await DbCashSqlOps.getCashSummary(db, tenantId),
    };
  }

  /// الديون كما تحسبها شاشة الديون (من الفواتير).
  Future<double> debtTotal() async =>
      (await DbDebtsSqlOps.summarizeOpenCreditDebt(
        await h.database,
        tenantId,
      )).totalOpen;

  Future<double> stockTotal() async {
    final r = await (await h.database).rawQuery(
      'SELECT COALESCE(SUM(qty), 0) AS q FROM products WHERE tenantId = ? AND isActive = 1',
      [tenantId],
    );
    return (r.first['q'] as num).toDouble();
  }

  Future<PartyPreview> partyPreview(PartyKind k, List<List<String?>> g) async {
    final t = RawTable.fromGrid('ورقة', g);
    return PartyPreviewBuilder.build(
      db: await h.database,
      kind: k,
      table: t,
      mapping: PartyMapper.suggest(k, t),
      tenantId: tenantId,
    );
  }

  test(
    'الاستيراد لا يمس المبيعات والصندوق، والديون والمخزون بالضبط، والتراجع يعيدها',
    () async {
      final before = await untouched();
      final debt0 = await debtTotal();
      final stock0 = await stockTotal();

      final pt = RawTable.fromGrid('ورقة', [
        ['اسم المادة', 'سعر الشراء', 'سعر البيع', 'الكمية'],
        ['فلتر زيت أ', '3000', '5000', '10'],
        ['فلتر زيت ب', '3500', '6000', '4.5'],
        ['زيت 4 لتر', '20000', '26000', '7'],
      ]);
      final pr = await ProductImportCommitter().commit(
        await ProductPreviewBuilder.build(
          db: await h.database,
          table: pt,
          mapping: ColumnMapper.suggest(pt),
          tenantId: tenantId,
        ),
        tenantId: tenantId,
        fileName: 'مواد.xlsx',
      );
      final cr = await PartyImportCommitter().commit(
        await partyPreview(PartyKind.customer, [
          ['الاسم', 'الهاتف', 'الدين'],
          ['زبون 1', '07700000001', '150000'],
          ['زبون 2', '07700000002', '25,500'],
          ['زبون 3', '07700000003', '0'],
        ]),
        tenantId: tenantId,
        fileName: 'زبائن.xlsx',
        actor: 'المالك',
      );
      final sr = await PartyImportCommitter().commit(
        await partyPreview(PartyKind.supplier, [
          ['اسم المورد', 'الهاتف', 'المستحق'],
          ['مورد 1', '07800000001', '900000'],
        ]),
        tenantId: tenantId,
        fileName: 'موردون.xlsx',
        actor: 'المالك',
      );

      expect(await untouched(), before, reason: 'المبيعات والصندوق كما هي');
      expect(await debtTotal(), closeTo(debt0 + 175500, 0.01));
      expect(await stockTotal(), closeTo(stock0 + 21.5, 1e-6));

      // تقرير «المدينون» يقرأ من الفواتير كشاشة الديون.
      final debtors = await ReportsSqlOps.debtors(await h.database, tenantId);
      final byName = {for (final d in debtors) d.name: d.balanceFils};
      expect(byName['زبون 1'], 150000000);
      expect(byName['زبون 2'], 25500000);
      expect(byName.containsKey('زبون 3'), isFalse, reason: 'بلا دين');
      expect(debtors.every((d) => d.customerId > 0), isTrue);

      await PartyImportCommitter().undo(sr.batchId, tenantId: tenantId);
      await PartyImportCommitter().undo(cr.batchId, tenantId: tenantId);
      await ImportUndo().undo(pr.batchId, tenantId: tenantId);

      expect(await untouched(), before, reason: 'التراجع لا يمس شيئاً آخر');
      expect(await debtTotal(), closeTo(debt0, 0.01));
      expect(await stockTotal(), closeTo(stock0, 1e-6));
    },
  );

  test('ألفا زبون بديونهم: معاينة وحفظ وتراجع في وقت معقول', () async {
    final grid = <List<String?>>[
      ['الاسم', 'الهاتف', 'العنوان', 'الدين'],
      for (var i = 0; i < 2000; i++)
        [
          'زبون رقم $i',
          '0770${(1000000 + i).toString().padLeft(7, '0')}',
          'المنطقة ${i % 40}',
          '${(i % 50) * 1000}',
        ],
    ];
    final sw = Stopwatch()..start();
    final p = await partyPreview(PartyKind.customer, grid);
    final previewMs = sw.elapsedMilliseconds;
    expect(p.rows.where((r) => r.action == PreviewAction.insert).length, 2000);

    sw.reset();
    final res = await PartyImportCommitter().commit(
      p,
      tenantId: tenantId,
      fileName: 'كبير.xlsx',
      actor: 'المالك',
    );
    final commitMs = sw.elapsedMilliseconds;
    expect(res.inserted, 2000);

    sw.reset();
    await PartyImportCommitter().undo(res.batchId, tenantId: tenantId);
    final undoMs = sw.elapsedMilliseconds;
    // ignore: avoid_print
    print(
      '2000 زبون: معاينة $previewMs ms، حفظ $commitMs ms، تراجع $undoMs ms',
    );
    // حدود سخية للماك؛ المحاكي يُقاس يدوياً.
    expect(previewMs, lessThan(10000));
    expect(commitMs, lessThan(120000));
    expect(undoMs, lessThan(120000));
  }, timeout: const Timeout(Duration(minutes: 5)));
}
