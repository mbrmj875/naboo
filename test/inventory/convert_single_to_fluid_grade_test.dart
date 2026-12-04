// تحويل منتج مفرد إلى لزوجة/درجة في عائلة في مكانه (قرار المالك 2026-12-02):
// يبقى المنتج نفسه بمخزونه وباركوده، ويظهر في بطاقة تبديل الزيت.
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/models/product_variant_kind.dart';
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
    TenantContext.instance.set('convert-grade-test');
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
        buyPrice: 1875,
        sellPrice: 2500,
        qty: 40,
        lowStockThreshold: 0,
        stockBaseKind: 0,
      );

  Future<Map<String, Object?>> row(int id) async =>
      (await (await h.database).query(
        'products',
        where: 'id = ?',
        whereArgs: [id],
      )).single;

  test('هيدروليك مفرد يصير درجة في عائلة جديدة بمخزونه وباركوده', () async {
    final repo = OilProductGradesRepository.instance;
    final id = await single('توتال أزولا هيدروليك ISO VG 22', '6260500000413');

    final parent = await repo.convertSingleToGrade(
      productId: id,
      variantKind: ProductVariantKind.hydraulicFamily,
      familyName: 'توتال أزولا هيدروليك',
      viscosity: 'ISO VG 22',
    );

    final p = await row(id);
    expect(p['name'], 'توتال أزولا هيدروليك — ISO VG 22');
    expect(p['parentProductId'], parent);
    expect(p['stockBaseKind'], 3);
    expect(p['barcode'], '6260500000413');
    expect((p['qty'] as num).toDouble(), 40);
    expect(
      (await row(parent))['variantKind'],
      ProductVariantKind.hydraulicFamily,
    );
    final base = await (await h.database).query(
      'product_unit_variants',
      where: 'productId = ? AND isDefault = 1',
      whereArgs: [id],
    );
    expect(base.single['unitName'], 'لتر');

    final lines = await repo.listHydraulicPickLines();
    expect(lines.single.linkedProductId, id);
    expect(lines.single.viscosity, 'ISO VG 22');
    expect(lines.single.parentName, 'توتال أزولا هيدروليك');
  });

  test(
    'ثانٍ بالاسم نفسه يدخل العائلة الموجودة، واللزوجة المكررة ترفض',
    () async {
      final repo = OilProductGradesRepository.instance;
      final a = await single('كاسترول 5W30', '111');
      final b = await single('كاسترول 10W40', '222');
      final c = await single('كاسترول 5w-30 قديم', '333');

      final p1 = await repo.convertSingleToGrade(
        productId: a,
        variantKind: ProductVariantKind.oilFamily,
        familyName: 'كاسترول',
        viscosity: '5W30',
      );
      final p2 = await repo.convertSingleToGrade(
        productId: b,
        variantKind: ProductVariantKind.oilFamily,
        familyName: 'كاسترول',
        viscosity: '10W40',
      );
      expect(p2, p1);
      expect({
        for (final l in await repo.listOilPickLines()) l.viscosity,
      }, containsAll(['5W30', '10W40']));

      await expectLater(
        repo.convertSingleToGrade(
          productId: c,
          variantKind: ProductVariantKind.oilFamily,
          familyName: 'كاسترول',
          viscosity: '5W-30',
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'viscosity_exists',
          ),
        ),
      );
      expect((await row(c))['parentProductId'], isNull, reason: 'لم يُمسّ');

      // الصنف الذي صار لزوجة لا يتحوّل مرة ثانية.
      await expectLater(
        repo.convertSingleToGrade(
          productId: a,
          variantKind: ProductVariantKind.oilFamily,
          familyName: 'غيرها',
          viscosity: '0W20',
        ),
        throwsA(isA<StateError>()),
      );
    },
  );

  test('صنف لتر مفرد ليس زيتاً لا يظهر في قائمة زيوت البطاقة', () async {
    Future<int> liter(String name) => ProductRepository().insertProductComplete(
      name: name,
      barcode: '',
      buyPrice: 1000,
      sellPrice: 2000,
      qty: 10,
      lowStockThreshold: 0,
      stockBaseKind: 3,
    );
    await liter('ملمع رادياتر');
    await liter('ماء رادياتر أخضر');
    final oil = await liter('زيت شل 10W40');

    final lines = await OilProductGradesRepository.instance.listOilPickLines();
    expect(lines.map((l) => l.linkedProductId), [oil]);
    expect(
      await OilProductGradesRepository.instance.listHydraulicPickLines(),
      isEmpty,
    );
  });
}
