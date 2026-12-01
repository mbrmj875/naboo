// نسبة الربح لكل صنف (1-أ): تُحفظ مع الصنف وتُعدَّل وتُمسح، وتصل في صف المزامنة.
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/models/oil_grade_pack_input.dart';
import 'package:naboo/models/product_variant_kind.dart';
import 'package:naboo/services/database_helper.dart';
import 'package:naboo/services/oil_product_grades_repository.dart';
import 'package:naboo/widgets/oil_variants/oil_grade_draft.dart';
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
    TenantContext.instance.set('markup-test');
    addTearDown(TenantContext.instance.clear);
    h = OilChangeTestHarness.instance;
    await h.reset();
    await h.configureHybrid();
    await DatabaseHelper().runStartupCriticalMigrations();
  });

  Future<int> create({double? markup}) => ProductRepository().insertProductComplete(
        name: 'مناديل ${DateTime.now().microsecondsSinceEpoch}',
        buyPrice: 10000,
        sellPrice: 12000,
        qty: 0,
        lowStockThreshold: 0,
        stockBaseKind: 0,
        markupPercent: markup,
      );

  test('تُحفظ عند الإنشاء، وفارغة إن لم تُكتب', () async {
    final repo = ProductRepository();
    expect(await repo.getMarkupPercent(await create(markup: 20)), 20);
    expect(await repo.getMarkupPercent(await create()), isNull);
  });

  test('التعديل يكتبها أو يمسحها، وبلا طلب لا يمسّها', () async {
    final repo = ProductRepository();
    final id = await create(markup: 20);
    Future<void> update({bool write = false, double? m}) => repo.updateProductBasic(
          productId: id,
          name: 'مناديل',
          buyPrice: 10000,
          sellPrice: 12500,
          minSellPrice: 10000,
          lowStockThreshold: 0,
          trackInventory: true,
          writeMarkupPercent: write,
          markupPercent: m,
        );
    await update();
    expect(await repo.getMarkupPercent(id), 20);
    await update(write: true, m: 25);
    expect(await repo.getMarkupPercent(id), 25);
    await update(write: true);
    expect(await repo.getMarkupPercent(id), isNull);
  });

  test('من سطر القائمة: تُحفظ وحدها ولا تغيّر الأسعار، وتدخل صف المزامنة', () async {
    final repo = ProductRepository();
    final id = await create();
    await repo.setMarkupPercent(id, 15);
    expect(await repo.getMarkupPercent(id), 15);
    final db = await h.database;
    final p = (await db.query('products', where: 'id = ?', whereArgs: [id])).first;
    expect(p['sellPrice'], 12000);
    final q = await db.query('sync_queue',
        where: "entity_type = 'product'", orderBy: 'created_at DESC, rowid DESC', limit: 1);
    expect(q.single['payload'].toString(), contains('"markupPercent":15'));
  });

  group('بطاقة اللزوجات', () {
    test('ربط النسبة بسعر بيع اللتر بالاتجاهين', () {
      final g = OilGradeDraft(viscosity: '5W30', buy: '8,000', sell: '0');
      addTearDown(g.dispose);
      g.markupCtrl.text = '25';
      g.onMarkupEdited();
      expect(g.sellCtrl.text, '10,000');
      g.sellCtrl.text = '11,000';
      g.onSellEdited();
      expect(g.markupCtrl.text, '37.5');
      g.buyCtrl.text = '9,775';
      g.onBuyEdited();
      // 9,775 × 1.375 = 13,440.6 → 13,500
      expect(g.sellCtrl.text, '13,500');
    });

    test('تُحفظ لكل لزوجة، والاستلام بلا نسبة لا يمسحها', () async {
      final repo = OilProductGradesRepository.instance;
      final parent = await repo.createFluidFamily(
        variantKind: ProductVariantKind.oilFamily,
        familyName: 'زيت اختبار',
        grades: const [
          OilGradeInput(
            viscosity: '5W30',
            openingQtyLiters: 0,
            buyPrice: 8000,
            sellPrice: 10000,
            markupPercent: 25,
            hasMarkup: true,
          ),
        ],
      );
      var snaps = await repo.loadGradeSnapshotsForParent(parent);
      expect(snaps.single.input.markupPercent, 25);
      final linked = snaps.single.linkedProductId;

      await repo.updateFluidFamily(
        parentProductId: parent,
        familyName: 'زيت اختبار',
        grades: const [
          OilGradeInput(
            viscosity: '5W30',
            openingQtyLiters: 0,
            buyPrice: 9000,
            sellPrice: 11250,
          ),
        ],
      );
      expect(await ProductRepository().getMarkupPercent(linked), 25);

      await repo.updateFluidFamily(
        parentProductId: parent,
        familyName: 'زيت اختبار',
        grades: const [
          OilGradeInput(
            viscosity: '5W30',
            openingQtyLiters: 0,
            buyPrice: 9000,
            sellPrice: 11250,
            markupPercent: 30,
            hasMarkup: true,
          ),
        ],
      );
      snaps = await repo.loadGradeSnapshotsForParent(parent);
      expect(snaps.single.input.markupPercent, 30);
    });
  });
}
