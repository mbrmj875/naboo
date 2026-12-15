// تحديد المنتجات وحذفها دفعة واحدة (docs/specs/products_bulk_select_study_ar.md)،
// ومنع تكرار اللزوجة في عائلة زيت (خطأ uq_oil_grades_viscosity_alive على
// لابتوب المحل 2026-12-15).
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/assistant/assistant_access.dart';
import 'package:naboo/assistant/assistant_tool.dart';
import 'package:naboo/assistant/exec/assistant_actions.dart';
import 'package:naboo/assistant/tools/bulk_product_tools.dart';
import 'package:naboo/models/oil_grade_pack_input.dart';
import 'package:naboo/models/product_variant_kind.dart';
import 'package:naboo/screens/inventory/bulk/product_selection.dart';
import 'package:naboo/services/database_helper.dart';
import 'package:naboo/services/oil_product_grades_repository.dart';
import 'package:naboo/services/product_repository.dart';
import 'package:naboo/services/tenant_context.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../oil_change/helpers/oil_change_test_harness.dart';

OilGradeInput _g(String v) => OilGradeInput(
  viscosity: v,
  openingQtyLiters: 0,
  buyPrice: 1000,
  sellPrice: 1500,
);

class _FakeBulk extends BulkProductsBackend {
  _FakeBulk(this.ids, {this.stocked = const {}});
  final List<int> ids;
  final Set<int> stocked;
  BulkProductFilter? last;
  List<int>? hidden;

  @override
  Future<List<int>> matching(BulkProductFilter f) async {
    last = f;
    return ids;
  }

  @override
  Future<BulkDeleteImpact> impact(List<int> ids) async => BulkDeleteImpact(
    count: ids.length,
    withStockIds: stocked,
    stockValue: stocked.length * 1000.0,
    familiesEmptied: const [],
  );

  @override
  Future<int> setActive(List<int> ids, {required bool active}) async {
    if (!active) hidden = ids;
    return ids.length;
  }
}

void main() {
  group('ProductSelection', () {
    test('تحديد الكل يحسب المطابق كله ناقص المستثنى', () async {
      final s = ProductSelection()..start(5);
      expect(s.count(100), 1);
      s.selectAll();
      expect(s.allChecked(100), isTrue);
      s.toggle(7);
      expect(s.isSelected(7), isFalse);
      expect(s.count(100), 99);
      final ids = await s.resolve(() async => [5, 6, 7, 8]);
      expect(ids, [5, 6, 8]);
    });

    test('Shift+نقر يحدد المدى بين آخر نقرة والحالية', () {
      final s = ProductSelection()..start(2);
      s.selectRange(5, [1, 2, 3, 4, 5, 6]);
      expect(
        [
          for (final i in [1, 2, 3, 4, 5, 6]) s.isSelected(i),
        ],
        [false, true, true, true, true, false],
      );
    });

    test('الخروج يمسح التحديد', () {
      final s = ProductSelection()..start(1);
      s.exit();
      expect(s.active, isFalse);
      expect(s.isEmpty, isTrue);
    });
  });

  group('تكرار اللزوجة', () {
    test('10W40 و10W-40 مكررة', () {
      expect(
        () => OilProductGradesRepository.assertUniqueViscosities([
          '5W30',
          '10W40',
          ' 10w-40 ',
        ]),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'viscosity_duplicate:10w-40',
          ),
        ),
      );
      OilProductGradesRepository.assertUniqueViscosities(['5W30', '10W40']);
    });
  });

  group('أداة المساعد', () {
    bool none(String _) => false;
    final ctx = AssistantToolContext(
      isOwner: true,
      can: none,
      level: AssistantLevel.full,
    ).forTurn('t');

    test('بلا تصفية لا تقترح حذف كل المحل', () async {
      final r = await ProposeBulkHideProductsTool(_FakeBulk([1])).run({}, ctx);
      expect(r.ok, isFalse);
    });

    test('«اترك ما فيه مخزون» يحذف الباقي بعد التأكيد', () async {
      final b = _FakeBulk([1, 2, 3], stocked: {2});
      final r = await ProposeBulkHideProductsTool(
        b,
      ).run({'category': 'زيوت', 'keep_stocked': true}, ctx);
      expect(r.ok, isTrue);
      expect(b.last!.category, 'زيوت');
      expect(r.extra['count'], 2);
      expect(r.extra['kept_stocked'], 1);
      expect(b.hidden, isNull);
      await AssistantActions.run(r.extra['action_id'] as String);
      expect(b.hidden, [1, 3]);
    });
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
      TenantContext.instance.set('bulk-delete-test');
      addTearDown(TenantContext.instance.clear);
      h = OilChangeTestHarness.instance;
      await h.reset();
      await h.configureHybrid();
      await DatabaseHelper().runStartupCriticalMigrations();
    });

    Future<int> count(String where) async =>
        ((await (await h.database).rawQuery(
                  'SELECT COUNT(*) AS n FROM products WHERE $where',
                )).first['n']
                as num)
            .toInt();

    test('عائلة بلزوجة مكررة لا تحفظ شيئاً', () async {
      final before = await count('1=1');
      await expectLater(
        OilProductGradesRepository.instance.createFluidFamily(
          variantKind: ProductVariantKind.oilFamily,
          familyName: 'ZBULK OIL',
          grades: [_g('5W30'), _g('10W40'), _g('10W40')],
        ),
        throwsA(isA<StateError>()),
      );
      expect(await count('1=1'), before);
    });

    test('حذف جماعي ثم تراجع، والعائلة تختفي مع آخر لزوجاتها', () async {
      final repo = ProductRepository();
      final parent = await OilProductGradesRepository.instance
          .createFluidFamily(
            variantKind: ProductVariantKind.oilFamily,
            familyName: 'ZBULK FAM',
            grades: [_g('5W30'), _g('10W40')],
          );
      final kids = [
        for (final r in await (await h.database).query(
          'products',
          columns: ['id'],
          where: 'parentProductId = ?',
          whereArgs: [parent],
        ))
          (r['id'] as num).toInt(),
      ];
      final single = await repo.insertProductComplete(
        name: 'ZBULK SINGLE',
        stockBaseKind: 0,
        buyPrice: 2000,
        sellPrice: 3000,
        qty: 4,
        lowStockThreshold: 0,
      );
      final ids = [...kids, single];

      final im = await repo.bulkDeleteImpact(ids);
      expect(im.withStockIds, {single});
      expect(im.stockValue, 8000);
      expect(im.familiesEmptied, ['ZBULK FAM']);

      expect(await repo.setProductsActiveBulk(ids, active: false), 3);
      expect(await count('id IN (${ids.join(',')}) AND isActive = 0'), 3);
      expect(await count('id = $parent AND isActive = 0'), 1);

      expect(await repo.setProductsActiveBulk(ids, active: true), 3);
      expect(await count('id IN (${ids.join(',')}) AND isActive = 1'), 3);
      expect(await count('id = $parent AND isActive = 1'), 1);
    });
  });
}
