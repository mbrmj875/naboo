import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/services/units/product_units.dart';

void main() {
  const carton = UnitDef(name: 'كرتون', factor: 48, sellPrice: 110000);
  const half = UnitDef(name: 'نصف كرتون', factor: 24, sellPrice: 57000);
  const can = UnitDef(name: 'دبّة', factor: 5, sellPrice: 50000);

  test('20 كرتون × 48 = 960 قطعة، و96,000 للكرتون = 2,000 للقطعة', () {
    expect(20 * carton.factor, 960);
    expect(96000 / carton.factor, 2000);
  });

  test('بيع 127 قطعة من 960 يعرض «17 كرتون و17 قطعة»', () {
    final left = 960 - (2 * 48 + 24 + 7);
    expect(left, 833);
    expect(
      ProductUnits.breakdown(833, units: [carton, half], base: 'قطعة'),
      '17 كرتون و17 قطعة',
    );
    expect(ProductUnits.breakdown(96, units: [carton], base: 'قطعة'),
        '2 كرتون');
    expect(ProductUnits.breakdown(5, units: [carton], base: 'قطعة'),
        '5 قطعة');
    expect(ProductUnits.breakdown(30, units: const [], base: 'قطعة'),
        '30 قطعة');
  });

  test('20 دبّة × 5 = 100 لتر، وبيع 9.5 لتر يعرض «18 دبّة و0.5 لتر»', () {
    expect(ProductUnits.breakdown(90.5, units: [can], base: 'لتر'),
        '18 دبّة و0.5 لتر');
  });

  test('0.3 كرتون مرفوض، و1.5 كرتون = 72 قطعة، واللتر يقبل الكسر', () {
    expect(
      ProductUnits.checkEntered(
          entered: 0.3, factor: 48, stockBaseKind: 0, unitName: 'كرتون'),
      contains('14.4'),
    );
    expect(
      ProductUnits.checkEntered(
          entered: 1.5, factor: 48, stockBaseKind: 0, unitName: 'كرتون'),
      isNull,
    );
    expect(
      ProductUnits.checkEntered(
          entered: 0.3, factor: 5, stockBaseKind: 3, unitName: 'دبّة'),
      isNull,
    );
  });

  test('إرجاع 10 قطع من كرتون بـ 110,000 = 22,917 تقريباً', () {
    final p = ProductUnits.partialReturnPrice(
      unitSoldPrice: 110000,
      factor: 48,
      baseQtyReturned: 10,
    );
    expect(p.round(), 22917);
  });

  test('الربح لكل وحدة، وتنبيه الكرتون الأغلى من قطعه', () {
    expect(ProductUnits.unitMarkup(carton, 2500, 2050)!,
        closeTo(11.8, 0.05));
    expect(ProductUnits.unitMarkup(half, 2500, 2050)!, closeTo(15.9, 0.05));
    expect(ProductUnits.bulkPriceWarning(carton, 2500, 'قطعة'), isNull);
    const dear = UnitDef(name: 'كرتون', factor: 48, sellPrice: 130000);
    expect(ProductUnits.bulkPriceWarning(dear, 2500, 'قطعة'),
        contains('أغلى'));
    const empty = UnitDef(name: 'كرتون', factor: 48);
    expect(ProductUnits.unitPrice(empty, 2500), 120000);
  });

  test('القطع المفردة بلغت كرتوناً: اقتراح الكرتون', () {
    expect(ProductUnits.rollUpSuggestion(48, [carton, half])?.name, 'كرتون');
    expect(ProductUnits.rollUpSuggestion(30, [carton, half])?.name,
        'نصف كرتون');
    expect(ProductUnits.rollUpSuggestion(10, [carton, half]), isNull);
  });
}
