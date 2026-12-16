// عائلة الزيت/الهيدروليك (قرار المالك 2026-12-16): العائلة (الأم) بلا باركود
// ولا تُحسب مادة، باركود القارئ يذهب لخانة اللزوجة، ولا عائلة ثانية بالاسم نفسه.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/models/oil_grade_pack_input.dart';
import 'package:naboo/models/product_variant_kind.dart';
import 'package:naboo/services/database_helper.dart';
import 'package:naboo/services/oil_product_grades_repository.dart';
import 'package:naboo/services/product_repository.dart';
import 'package:naboo/services/tenant_context.dart';
import 'package:naboo/widgets/oil_variants/oil_grade_draft.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../oil_change/helpers/oil_change_test_harness.dart';

OilGradeInput _g(String v, {String? barcode}) => OilGradeInput(
  viscosity: v,
  openingQtyLiters: 0,
  buyPrice: 1000,
  sellPrice: 1500,
  barcode: barcode,
);

OilGradeDraft _d(String v, [String bc = '']) =>
    OilGradeDraft(viscosity: v)..barcodeCtrl.text = bc;

void main() {
  group('توجيه باركود القارئ إلى اللزوجات', () {
    test('بلا مؤشر: أول لزوجة بلا باركود', () {
      final gs = [_d('5W30', '111'), _d('10W40'), _d('20W50')];
      final r = routeScannedBarcodeToGrades(gs, '222');
      expect(r.outcome, GradeScanOutcome.filled);
      expect(gs[1].barcodeCtrl.text, '222');
      expect(gs[2].barcodeCtrl.text, '');
    });

    test('المؤشر في خانة لزوجة فارغة الباركود: تُعبّأ هي', () {
      final gs = [_d('5W30'), _d('10W40')];
      final r = routeScannedBarcodeToGrades(
        gs,
        '333',
        focused: gs[1].viscosityCtrl,
      );
      expect(r.grade, same(gs[1]));
      expect(gs[0].barcodeCtrl.text, '');
      expect(gs[1].barcodeCtrl.text, '333');
    });

    test('المؤشر في خانة الباركود نفسها: تُستبدل قيمتها', () {
      final gs = [_d('5W30', '111'), _d('10W40')];
      routeScannedBarcodeToGrades(gs, '444', focused: gs[0].barcodeCtrl);
      expect(gs[0].barcodeCtrl.text, '444');
      expect(gs[1].barcodeCtrl.text, '');
    });

    test('كل اللزوجات لها باركود: لزوجة جديدة في الأسفل', () {
      final gs = [_d('5W30', '111')];
      final r = routeScannedBarcodeToGrades(gs, '555');
      expect(r.outcome, GradeScanOutcome.added);
      expect(gs, hasLength(2));
      expect(gs.last.barcodeCtrl.text, '555');
    });

    test('باركود مكتوب في لزوجة أخرى: لا يُكتب مرتين', () {
      final gs = [_d('5W30', 'ab12'), _d('10W40')];
      final r = routeScannedBarcodeToGrades(gs, 'AB12');
      expect(r.outcome, GradeScanOutcome.duplicate);
      expect(r.grade, same(gs[0]));
      expect(gs[1].barcodeCtrl.text, '');
    });
  });

  testWidgets('أول حرف من المسح لا يبقى في الخانة التي فيها المؤشر', (
    tester,
  ) async {
    final ctrl = TextEditingController();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: TextField(controller: ctrl, autofocus: true)),
      ),
    );
    await tester.pump();
    ctrl.value = const TextEditingValue(
      text: '15006',
      selection: TextSelection.collapsed(offset: 5),
    );
    expect(focusedFieldAfterScan('6260500000453'), same(ctrl));
    expect(ctrl.text, '1500');
  });

  group('على قاعدة البيانات', () {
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
      TenantContext.instance.set('oil-family-barcode-test');
      addTearDown(TenantContext.instance.clear);
      h = OilChangeTestHarness.instance;
      await h.reset();
      await h.configureHybrid();
      await DatabaseHelper().runStartupCriticalMigrations();
    });

    Future<Map<String, Object?>> row(int id) async => (await (await h.database)
        .query('products', where: 'id = ?', whereArgs: [id])).first;

    test('العائلة بلا باركود، وكل لزوجة بباركودها أو بباركود داخلي', () async {
      final parent = await OilProductGradesRepository.instance
          .createFluidFamily(
            variantKind: ProductVariantKind.oilFamily,
            familyName: 'ZBC OIL',
            grades: [_g('5W30', barcode: '6260500000999'), _g('10W40')],
          );
      expect((await row(parent))['barcode'], isNull);
      final kids = await (await h.database).query(
        'products',
        where: 'parentProductId = ?',
        whereArgs: [parent],
        orderBy: 'id',
      );
      expect(kids, hasLength(2));
      expect(kids[0]['barcode'], '6260500000999');
      expect('${kids[1]['barcode'] ?? ''}', isNotEmpty);

      // لا تُعطى العائلة باركوداً من «باركود لكل منتج».
      final repo = ProductRepository();
      final tid = (await row(parent))['tenantId'] as int;
      await repo.assignInternalBarcodesToMissing(tenantId: tid);
      expect((await row(parent))['barcode'], isNull);
      final missing = await repo.listProductsMissingBarcode(tenantId: tid);
      expect(missing.where((m) => m['id'] == parent), isEmpty);
    });

    test('باركود العائلة القديم يُمسح عند فتح القاعدة', () async {
      final parent = await OilProductGradesRepository.instance
          .createFluidFamily(
            variantKind: ProductVariantKind.hydraulicFamily,
            familyName: 'ZBC HYD',
            grades: [_g('ISO VG 46')],
          );
      final db = await h.database;
      await db.update(
        'products',
        {'barcode': 'P0100000243'},
        where: 'id = ?',
        whereArgs: [parent],
      );
      await DatabaseHelper().ensureOilProductGradesSchema(db);
      expect((await row(parent))['barcode'], isNull);
    });

    test('عائلة بالاسم نفسه تُوجد، ولا تُطابق نوعاً آخر', () async {
      final repo = OilProductGradesRepository.instance;
      final parent = await repo.createFluidFamily(
        variantKind: ProductVariantKind.oilFamily,
        familyName: 'Total Quartz',
        grades: [_g('5W30')],
      );
      expect(
        await repo.findFamilyIdByName(
          variantKind: ProductVariantKind.oilFamily,
          familyName: '  total quartz ',
        ),
        parent,
      );
      expect(
        await repo.findFamilyIdByName(
          variantKind: ProductVariantKind.hydraulicFamily,
          familyName: 'Total Quartz',
        ),
        isNull,
      );
      final added = await repo.addGradesToFamily(
        parentProductId: parent,
        grades: [_g('10W40')],
      );
      expect(added, hasLength(1));
      expect(await repo.listGradesForParent(parent), hasLength(2));
    });
  });
}
