// الزيوت من المربع إلى نابو باللتر (تقرير ويندوز 2026-12-02، القسم 5-ب).
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/import/fluid_import.dart';
import 'package:naboo/import/normalizers/packs.dart';

void main() {
  test('النوع واللزوجة واللترات من أسماء محل الزيوت', () {
    final cases = <String, (FluidKind, String?, double?, String)>{
      'زيت كاسترول 5W-30 4 لتر': (
        FluidKind.engineOil,
        '5W30',
        4,
        'زيت كاسترول',
      ),
      'زيت موبيل 1 0W-20 (1 لتر)': (
        FluidKind.engineOil,
        '0W20',
        1,
        'زيت موبيل 1',
      ),
      'زيت توتال 20W50 جالون': (FluidKind.engineOil, '20W50', 4, 'زيت توتال'),
      'زيت شل هيليكس 10W-40 4L': (
        FluidKind.engineOil,
        '10W40',
        4,
        'زيت شل هيليكس',
      ),
      'زيت محرك فرط - برميل 208 لتر': (
        FluidKind.engineOil,
        null,
        208,
        'زيت محرك',
      ),
      'زيت هيدروليك 68 - 20 لتر': (
        FluidKind.hydraulic,
        'ISO VG 68',
        20,
        'زيت هيدروليك',
      ),
      'هيدروليك ISO VG 46 (4 لتر)': (
        FluidKind.hydraulic,
        'ISO VG 46',
        4,
        'هيدروليك',
      ),
      'ماء راديتر أخضر 4 لتر': (FluidKind.coolant, null, 4, 'ماء راديتر أخضر'),
      'فلتر زيت تويوتا': (FluidKind.filter, null, null, ''),
      'فلتر هواء كيا': (FluidKind.filter, null, null, ''),
      'حليب المراعي': (FluidKind.none, null, null, ''),
      'كستول 20w30 4 لتر': (FluidKind.engineOil, '20W30', 4, 'كستول'),
      'كستول 10w 30 4 لتر': (FluidKind.engineOil, '10W30', 4, 'كستول'),
    };
    for (final e in cases.entries) {
      final r = readFluid(e.key);
      expect(r.kind, e.value.$1, reason: e.key);
      expect(r.viscosity, e.value.$2, reason: e.key);
      expect(r.liters, e.value.$3, reason: e.key);
      if (e.value.$4.isNotEmpty) expect(r.family, e.value.$4, reason: e.key);
    }
  });

  test('10 جوالين × 4 لتر = 40 لتراً بسعر 8,750 للتر، والجالون وحدة بيع', () {
    final p = planFluid(
      name: 'زيت كاسترول 5W-30 4 لتر',
      category: 'زيوت',
      unit: 'قطعة',
      sellPrice: 35000,
      buyPrice: 30000,
      qty: 10,
      barcode: '111',
      pack: const ParsedPack('كارتون', 4),
      packPrice: 136000,
      sourceRow: 2,
    );
    final f = p.plan!;
    expect(f.productName, 'زيت كاسترول — 5W30');
    expect(f.liters, 40);
    expect(f.sellPerLiter, 8750);
    expect(f.buyPerLiter, 7500);
    expect([for (final u in f.units) u.factor], [4, 16]);
    expect(f.units.first.name, '4 لترات');
    expect(f.units.first.barcode, '111');
    expect(f.units.first.price, 35000);
    expect(f.units.last.price, 136000);
  });

  test('بلا لزوجة: يبقى مادة عادية مع سبب للمراجعة', () {
    final p = planFluid(
      name: 'زيت محرك فرط - برميل 208 لتر',
      category: '',
      unit: null,
      sellPrice: 1500000,
      buyPrice: null,
      qty: 1,
      barcode: '',
      sourceRow: 3,
    );
    expect(p.plan, isNull);
    expect(p.needsReviewAr, contains('اللزوجة'));
  });

  test('المادة المعبّأة باللتر أصلاً لا تُضرب مرة ثانية', () {
    final p = planFluid(
      name: 'زيت توتال 10W-40',
      category: 'زيوت',
      unit: 'لتر',
      sellPrice: 5500,
      buyPrice: 4000,
      qty: 60,
      barcode: '7001',
      pack: const ParsedPack('كارتون', 20),
      packPrice: 100000,
      pack2: const ParsedPack('دبة 5 لتر', 5),
      pack2Price: 26000,
      sourceRow: 2,
    );
    final f = p.plan!;
    expect(f.liters, 60);
    expect(f.sellPerLiter, 5500);
    expect([for (final u in f.units) u.factor], [20, 5]);
    expect(f.units.last.name, 'دبة 5 لتر');
  });

  test('علبة 1 لتر وجالون 4 لتر للزيت نفسه تُدمجان', () {
    FluidPlan plan(String n, double sell, double qty, String bc) => planFluid(
      name: n,
      category: '',
      unit: 'قطعة',
      sellPrice: sell,
      buyPrice: null,
      qty: qty,
      barcode: bc,
      sourceRow: 1,
    ).plan!;
    final gallon = plan('زيت كاسترول 5W-30 4 لتر', 35000, 10, 'G');
    final can = plan('زيت كاسترول 5W-30 1 لتر', 9500, 6, 'C');
    mergeFluid(gallon, can);
    expect(gallon.liters, 46);
    expect(gallon.sellPerLiter, 9500, reason: 'سعر اللتر من العبوة الأصغر');
    expect([for (final u in gallon.units) u.barcode], ['G']);
    expect(can.units, isEmpty, reason: 'العلبة لتر واحد = الوحدة الأساسية');
    expect(gallon.baseBarcode, 'C', reason: 'باركود العلبة باركود اللتر');
  });

  test('الفلتر بنوعه في بطاقة تبديل الزيت', () {
    expect(filterKindCode('فلتر زيت تويوتا'), 'engine');
    expect(filterKindCode('فلتر هواء كيا'), 'air');
    expect(filterKindCode('فلتر زيت كير اوتوماتيك'), 'gear');
    expect(filterKindCode('فلتر مكيف'), isNull);
    expect(filterKindCode('فلتر بنزين'), isNull);
    expect(filterCategoryFor('engine'), 'فلتر المحرك');
    expect(filterCategoryFor(null), 'فلتر');
  });

  test('أسماء العبوات كما في «إضافة منتج»', () {
    expect(litersLabel(1), 'لتر');
    expect(litersLabel(2), 'لتران');
    expect(litersLabel(4), '4 لترات');
    expect(litersLabel(20), '20 لتر');
    expect(pieceUnitName('قطعة', 208), 'برميل 208 لتر');
  });

  test('بلا حجم في الاسم: السعر سعر لتر والكمية لترات، مع تنبيه', () {
    final p = planFluid(
      name: 'توتال أزولا هيدروليك ISO VG 22',
      category: '',
      unit: null,
      sellPrice: 2500,
      buyPrice: 1875,
      qty: 40,
      barcode: '6260500000413',
      sourceRow: 2,
    );
    final f = p.plan!;
    expect(f.kind, FluidKind.hydraulic);
    expect(f.viscosity, 'ISO VG 22');
    expect(f.family, 'توتال أزولا هيدروليك');
    expect(f.liters, 40);
    expect(f.sellPerLiter, 2500);
    expect(f.units, isEmpty);
    expect(f.baseBarcode, '6260500000413');
    expect(f.assumedLiter, isTrue);
  });
}
