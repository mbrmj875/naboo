// إصلاحان بقرار المالك 2026-12-02 بعد تجربة التحويل على المحاكي:
// 1) حذف آخر لزوجة في عائلة يعطّل أب العائلة (وإرجاع لزوجة يعيده).
// 2) الرجوع من تعديل المنتج بتغيير يحدّث قائمة المنتجات بلا إعادة بحث.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/models/product_variant_kind.dart';
import 'package:naboo/screens/inventory/inventory_products_screen.dart';
import 'package:naboo/services/database_helper.dart';
import 'package:naboo/services/oil_product_grades_repository.dart';
import 'package:naboo/services/product_repository.dart';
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

  setUp(() async {
    TenantContext.instance.set('family-parent-active-test');
    addTearDown(TenantContext.instance.clear);
    h = OilChangeTestHarness.instance;
    await h.reset();
    await h.configureHybrid();
    await DatabaseHelper().runStartupCriticalMigrations();
  });

  Future<int> single(String name, String barcode) =>
      ProductRepository().insertProductComplete(
        name: name,
        barcode: barcode,
        buyPrice: 5000,
        sellPrice: 7000,
        qty: 10,
        lowStockThreshold: 0,
        stockBaseKind: 3,
      );

  Future<int> active(int id) async =>
      ((await (await h.database).query(
                'products',
                columns: ['isActive'],
                where: 'id = ?',
                whereArgs: [id],
              )).single['isActive']
              as num)
          .toInt();

  Future<int> queued() async =>
      (await (await h.database).rawQuery(
        'SELECT COUNT(*) AS n FROM sync_queue',
      )).first['n']! as int;

  test('حذف آخر لزوجة يعطّل العائلة، وإرجاعها يعيدها', () async {
    final grades = OilProductGradesRepository.instance;
    final repo = ProductRepository();
    final a = await single('ZTEST OIL 5W-30', 'ZT530');
    final b = await single('ZTEST OIL 10W-40', 'ZT1040');
    final parent = await grades.convertSingleToGrade(
      productId: a,
      variantKind: ProductVariantKind.oilFamily,
      familyName: 'ZTEST OIL',
      viscosity: '5W30',
    );
    await grades.convertSingleToGrade(
      productId: b,
      variantKind: ProductVariantKind.oilFamily,
      familyName: 'ZTEST OIL',
      viscosity: '10W40',
    );
    var before = await queued();
    await repo.deactivateProduct(b);
    expect(await active(parent), 1, reason: 'بقيت لزوجة نشطة');
    expect(await queued() - before, 1, reason: 'اللزوجة وحدها');

    before = await queued();
    await repo.deactivateProduct(a);
    expect(await active(parent), 0, reason: 'آخر لزوجة حُذفت');
    expect(await queued() - before, 2, reason: 'اللزوجة والأب يُرسلان للخادم');

    await repo.activateProduct(a);
    expect(await active(parent), 1, reason: 'لزوجة رجعت');
  });

  test('منتج مفرد بلا عائلة: الحذف كما كان', () async {
    final id = await single('ZTEST SINGLE', 'ZTS1');
    await ProductRepository().deactivateProduct(id);
    expect(await active(id), 0);
  });

  for (final result in [true, false, null]) {
    testWidgets('الرجوع من التعديل بـ $result: تحديث القائمة ${result == true ? 'نعم' : 'لا'}', (
      tester,
    ) async {
      var refreshed = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => openThenRefreshOnChange(
                context,
                MaterialPageRoute<bool>(
                  builder: (ctx) => TextButton(
                    onPressed: () => Navigator.pop(ctx, result),
                    child: const Text('رجوع'),
                  ),
                ),
                () async => refreshed++,
              ),
              child: const Text('فتح'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('فتح'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('رجوع'));
      await tester.pumpAndSettle();
      expect(refreshed, result == true ? 1 : 0);
    });
  }
}
