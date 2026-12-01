// خطة الاستيراد، المرحلة 3: استيراد الزبائن والموردين وأرصدتهم ثم التراجع.
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/import/parties/party_committer.dart';
import 'package:naboo/import/parties/party_mapper.dart';
import 'package:naboo/import/parties/party_preview.dart';
import 'package:naboo/import/parties/party_schema.dart';
import 'package:naboo/import/parties/vehicle_import.dart';
import 'package:naboo/verticals/oil_change/services/vehicle_registry.dart';
import 'package:naboo/import/product_preview.dart' show PreviewAction;
import 'package:naboo/import/raw_table.dart';
import 'package:naboo/models/customer_debt_models.dart';
import 'package:naboo/services/database_helper.dart';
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
    TenantContext.instance.set('party-import-test');
    addTearDown(TenantContext.instance.clear);
    h = OilChangeTestHarness.instance;
    await h.reset();
    await h.configureHybrid();
    await DatabaseHelper().runStartupCriticalMigrations();
    tenantId = await h.tenantId();
  });

  Future<PartyPreview> preview(
    PartyKind kind,
    List<List<String?>> grid, {
    PartyPolicy policy = const PartyPolicy(),
  }) async {
    final t = RawTable.fromGrid('ورقة', grid);
    return PartyPreviewBuilder.build(
      db: await h.database,
      kind: kind,
      table: t,
      mapping: PartyMapper.suggest(kind, t),
      tenantId: tenantId,
      policy: policy,
    );
  }

  test('ربط الأعمدة من العناوين', () {
    final t = RawTable.fromGrid('ورقة', [
      ['اسم الزبون', 'رقم الهاتف', 'هاتف 2', 'العنوان', 'الدين'],
      ['علي', '07701111111', '', 'البصرة', '5000'],
    ]);
    final m = PartyMapper.suggest(PartyKind.customer, t);
    expect(m.columnOf(PartyField.name), 0);
    expect(m.columnOf(PartyField.phone), 1);
    expect(m.columnOf(PartyField.phone2), 2);
    expect(m.columnOf(PartyField.address), 3);
    expect(m.columnOf(PartyField.balance), 4);
    expect(m.missingRequired, isEmpty);
  });

  test(
    'زبائن جدد بديونهم، ومطابقة الموجود بالهاتف، ورفض المكرر والدولار',
    () async {
      final helper = DatabaseHelper();
      final existingId = await helper.insertCustomer(
        name: 'حسن كريم',
        phone: '07809999999',
        tenantId: tenantId,
      );
      final p = await preview(PartyKind.customer, [
        ['الاسم', 'الهاتف', 'العنوان', 'المبلغ المتبقي'],
        ['أبو علي', '0770 123 4567', 'العشار', '250,000'],
        ['أبو حسين', '+9647701112222', '', '75 الف'],
        ['حسن', '07809999999', 'الجزائر', '40000'],
        ['أبو علي ثاني', '07701234567', '', '1000'],
        ['زبون دولار', '07705556666', '', '100\$'],
        ['المجموع', '', '', '325000'],
      ]);
      expect(p.rows[0].action, PreviewAction.insert);
      expect(p.rows[0].balanceFils, 250000 * 1000);
      expect(p.rows[1].balanceFils, 75000 * 1000);
      expect(p.rows[2].action, PreviewAction.update, reason: 'يملأ العنوان');
      expect(p.rows[2].existingId, existingId);
      expect(
        p.rows[2].addBalance,
        isFalse,
        reason: 'الدين للموجود مطفأ افتراضياً',
      );
      expect(p.rows[3].action, PreviewAction.reject, reason: 'الهاتف مكرر');
      expect(
        p.rows[4].action,
        PreviewAction.reject,
        reason: 'دولار بلا سعر صرف',
      );
      expect(p.rows[5].action, PreviewAction.reject, reason: 'سطر مجموع');

      final res = await PartyImportCommitter().commit(
        p,
        tenantId: tenantId,
        fileName: 'زبائن.xlsx',
        actor: 'المالك',
      );
      expect(res.inserted, 2);
      expect(res.updated, 1);
      expect(res.notImported, 3);
      expect(res.balanceFils, 325000 * 1000);

      final db = await h.database;
      final ali = await db.query(
        'customers',
        where: 'name = ?',
        whereArgs: ['أبو علي'],
      );
      expect(ali.single['phone'], '07701234567');
      final aliId = ali.single['id'] as int;
      expect(
        await helper.sumOpenCreditDebtForCustomer(aliId),
        closeTo(250000, 0.01),
      );
      final hasan = await db.query(
        'customers',
        where: 'id = ?',
        whereArgs: [existingId],
      );
      expect(hasan.single['address'], 'الجزائر');
      expect(await helper.sumOpenCreditDebtForCustomer(existingId), 0);

      // التراجع: يُحذف الجديدان وديناهما، ويعود عنوان الموجود فارغاً.
      final u = await PartyImportCommitter().undo(
        res.batchId,
        tenantId: tenantId,
      );
      expect(u.removed, 2);
      expect(u.restored, 1);
      expect(u.balancesRemoved, 2);
      expect(u.kept, isEmpty);
      expect(
        await db.query('customers', where: 'name = ?', whereArgs: ['أبو علي']),
        isEmpty,
      );
      final hasan2 = await db.query(
        'customers',
        where: 'id = ?',
        whereArgs: [existingId],
      );
      expect(hasan2.single['address'], isNull);
      final open = await db.rawQuery(
        'SELECT COUNT(*) AS c FROM invoices WHERE tenantId = ? AND type = 7 AND deleted_at IS NULL',
        [tenantId],
      );
      expect(open.first['c'], 0);
    },
  );

  test(
    'الدولار بسعر صرف، والدين للموجود عند الطلب، والتراجع يُبقي ما سُدّد منه',
    () async {
      final helper = DatabaseHelper();
      final existingId = await helper.insertCustomer(
        name: 'حسن كريم',
        phone: '07809999999',
        tenantId: tenantId,
      );
      final p = await preview(
        PartyKind.customer,
        [
          ['الاسم', 'الهاتف', 'الرصيد', 'العملة'],
          ['زبون دولار', '07705556666', '100', 'دولار'],
          ['حسن كريم', '', '40000', ''],
        ],
        policy: const PartyPolicy(debtForExisting: true, usdRate: 1500),
      );
      expect(p.rows[0].balanceFils, 150000 * 1000);
      expect(p.rows[1].existingId, existingId, reason: 'مطابقة بالاسم الفريد');
      expect(p.rows[1].addBalance, isTrue);
      final res = await PartyImportCommitter().commit(
        p,
        tenantId: tenantId,
        fileName: 'x.csv',
      );
      expect(res.balanceCount, 2);
      expect(
        await helper.sumOpenCreditDebtForCustomer(existingId),
        closeTo(40000, 0.01),
      );

      final db = await h.database;
      final usd = await db.query(
        'customers',
        where: 'name = ?',
        whereArgs: ['زبون دولار'],
      );
      final usdId = usd.single['id'] as int;
      await helper.recordCustomerDebtPayment(
        party: CustomerDebtParty(
          customerId: usdId,
          displayName: 'زبون دولار',
          normalizedName: 'زبون دولار',
        ),
        amount: 10000,
        recordedByUserName: 'الكاشير',
      );
      final u = await PartyImportCommitter().undo(
        res.batchId,
        tenantId: tenantId,
      );
      expect(u.kept, hasLength(1));
      expect(u.kept.single.reasonAr, contains('سُدّد'));
      expect(await helper.sumOpenCreditDebtForCustomer(existingId), 0);
      expect(
        await helper.sumOpenCreditDebtForCustomer(usdId),
        closeTo(140000, 0.01),
      );
    },
  );

  test('موردون بأرصدتهم ثم التراجع', () async {
    final p = await preview(PartyKind.supplier, [
      ['اسم المورد', 'الهاتف', 'المستحق'],
      ['شركة النور', '07801231234', '1,500,000'],
      ['مكتب الفرات', '', ''],
    ]);
    expect(p.count(PreviewAction.insert), 2);
    final res = await PartyImportCommitter().commit(
      p,
      tenantId: tenantId,
      fileName: 's.xlsx',
    );
    expect(res.inserted, 2);
    expect(res.balanceFils, 1500000 * 1000);
    final db = await h.database;
    final bills = await db.query(
      'supplier_bills',
      where: 'tenantId = ?',
      whereArgs: [tenantId],
    );
    expect(bills.single['amount'], 1500000);
    expect(bills.single['note'], contains('رصيد افتتاحي'));
    expect(bills.single['linkedStockVoucherId'], isNull);

    final u = await PartyImportCommitter().undo(
      res.batchId,
      tenantId: tenantId,
    );
    expect(u.removed, 2);
    expect(u.balancesRemoved, 1);
    final active = await db.query(
      'suppliers',
      where: 'tenantId = ? AND isActive = 1',
      whereArgs: [tenantId],
    );
    expect(active, isEmpty);
    final bills2 = await db.query(
      'supplier_bills',
      where: 'tenantId = ?',
      whereArgs: [tenantId],
    );
    expect(bills2.single['amount'], 0);
  });

  test('سيارات: تُستورد، وإعادة الحساب لا تحذفها، والتراجع يزيلها', () async {
    final helper = DatabaseHelper();
    final ownerId = await helper.insertCustomer(
      name: 'أبو مصطفى',
      phone: '07712345678',
      tenantId: tenantId,
    );
    final t = RawTable.fromGrid('ورقة', [
      ['رقم اللوحة', 'نوع السيارة', 'الموديل', 'العداد', 'هاتف', 'اخر زيارة'],
      ['12345 بصرة', 'كامري', '2018', '120,000', '07712345678', '2025-10-01'],
      ['55 أ 678 بغداد', 'النترا', '', '80000', '', ''],
      ['12345 بصرة', 'مكرر', '', '', '', ''],
      ['', 'بلا لوحة', '', '', '', ''],
    ]);
    final m = PartyMapper.suggest(PartyKind.vehicle, t);
    expect(m.columnOf(PartyField.plate), 0);
    expect(m.columnOf(PartyField.carName), 1);
    expect(m.columnOf(PartyField.odometer), 3);
    final db = await h.database;
    final p = await VehiclePreviewBuilder.build(
      db: db,
      table: t,
      mapping: m,
      tenantId: tenantId,
    );
    expect(p.count(PreviewAction.insert), 2);
    expect(p.count(PreviewAction.reject), 2);
    final res = await PartyImportCommitter().commit(
      p,
      tenantId: tenantId,
      fileName: 'cars.xlsx',
    );
    expect(res.inserted, 2);

    var cars = await db.query(
      'vehicles',
      where: 'tenantId = ? AND deletedAt IS NULL',
      whereArgs: [tenantId],
    );
    expect(cars, hasLength(2));
    final camry = cars.firstWhere((c) => c['name'] == 'كامري');
    expect(camry['last_odometer'], 120000);
    expect(camry['customer_id'], ownerId);
    expect(camry['source'], 'import');

    // إعادة حساب السيارات (بعد كل سحب من السحابة) لا تحذف المستوردة.
    await VehicleRegistry.rebuildAll(db);
    cars = await db.query(
      'vehicles',
      where: 'tenantId = ? AND deletedAt IS NULL',
      whereArgs: [tenantId],
    );
    expect(cars, hasLength(2));

    // ملف ثانٍ: السيارة موجودة، يُملأ الموديل الفارغ فقط.
    final t2 = RawTable.fromGrid('ورقة', [
      ['رقم اللوحة', 'نوع السيارة', 'الموديل'],
      ['55 أ 678 بغداد', 'غير هذا', '2020'],
    ]);
    final p2 = await VehiclePreviewBuilder.build(
      db: db,
      table: t2,
      mapping: PartyMapper.suggest(PartyKind.vehicle, t2),
      tenantId: tenantId,
    );
    expect(p2.rows.single.action, PreviewAction.update);
    expect(p2.rows.single.fill.keys, ['model']);
    final res2 = await PartyImportCommitter().commit(
      p2,
      tenantId: tenantId,
      fileName: 'cars2.xlsx',
    );
    expect(res2.updated, 1);

    final u2 = await PartyImportCommitter().undo(
      res2.batchId,
      tenantId: tenantId,
    );
    expect(u2.restored, 1);
    final u = await PartyImportCommitter().undo(
      res.batchId,
      tenantId: tenantId,
    );
    expect(u.removed, 2);
    cars = await db.query(
      'vehicles',
      where: 'tenantId = ? AND deletedAt IS NULL',
      whereArgs: [tenantId],
    );
    expect(cars, isEmpty);
  });

  test('قراءة التواريخ', () {
    expect(parseImportDate('2025-03-15'), DateTime(2025, 3, 15));
    expect(parseImportDate('15/3/2025'), DateTime(2025, 3, 15));
    expect(parseImportDate('١٥/٠٣/٢٠٢٥'), DateTime(2025, 3, 15));
    expect(parseImportDate('45000'), DateTime(2023, 3, 15));
    expect(parseImportDate('غداً'), isNull);
  });
}
