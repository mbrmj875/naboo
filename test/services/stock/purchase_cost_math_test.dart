import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/services/stock/purchase_cost_math.dart';

void main() {
  CostLine line(String g, double q, int dinar) =>
      CostLine(gid: g, qty: q, unitCostFils: dinar * 1000);

  test('مثال صاحب المحل: صنفان بـ 10,000 ومصاريف 5,000', () {
    final s = PurchaseCostMath.allocate(
      [const CostItem(gid: 'c', amountFils: 5000000)],
      [line('a', 1, 10000), line('b', 1, 10000)],
    );
    expect(s, {'a': 2500000, 'b': 2500000});
    expect(PurchaseCostMath.landedUnitFils(line('a', 1, 10000), s['a']!),
        12500000);
  });

  test('التوزيع حسب القيمة: كلاهما يزيد 10%', () {
    final a = line('a', 10, 1000);
    final b = line('b', 1, 30000);
    final s = PurchaseCostMath.allocate(
      [const CostItem(gid: 'c', amountFils: 4000000)],
      [a, b],
    );
    expect(s['a'], 1000000);
    expect(s['b'], 3000000);
    expect(PurchaseCostMath.landedUnitFils(a, s['a']!), 1100000);
    expect(PurchaseCostMath.landedUnitFils(b, s['b']!), 33000000);
  });

  test('الاستثناء: المصروف على الأصناف المشمولة فقط', () {
    final s = PurchaseCostMath.allocate(
      [const CostItem(gid: 'c', amountFils: 3000000, excluded: {'b'})],
      [line('a', 2, 1000), line('b', 1, 5000), line('c', 1, 1000)],
    );
    expect(s['b'], 0);
    expect(s['a']! + s['c']!, 3000000);
    expect(s['a'], 2000000);
  });

  test('التقريب: المجموع يساوي المبلغ بالفلس', () {
    final lines = [line('a', 3, 1000), line('b', 7, 1000), line('c', 1, 1000)];
    final s = PurchaseCostMath.allocate(
      [const CostItem(gid: 'c1', amountFils: 1000001)],
      lines,
    );
    expect(s.values.fold<int>(0, (a, b) => a + b), 1000001);
  });

  test('الزيت باللتر: الكلفة الواصلة لكل لتر', () {
    final oil = CostLine(gid: 'o', qty: 208, unitCostFils: 4000000);
    final s = PurchaseCostMath.allocate(
      [const CostItem(gid: 'n', amountFils: 20800000)],
      [oil],
    );
    expect(PurchaseCostMath.landedUnitFils(oil, s['o']!), 4100000);
  });

  test('المتأخر: 6 من 10 باقية، 600 للكلفة و400 مصروف', () {
    final r = PurchaseCostMath.late(
      shareFils: 1000000,
      lineQty: 10,
      onHand: 6,
      avgCost: 1000,
    );
    expect(r.capitalizedFils, 600000);
    expect(r.expensedFils, 400000);
    expect(r.avgAfter, 1100);
  });

  test('المتأخر: رصيد صفر = كله مصروف', () {
    final r = PurchaseCostMath.late(
      shareFils: 1000000,
      lineQty: 10,
      onHand: 0,
      avgCost: 1000,
    );
    expect(r.capitalizedFils, 0);
    expect(r.expensedFils, 1000000);
    expect(r.avgAfter, 1000);
  });

  test('المتأخر: رصيد أكبر من القائمة يحمل حصتها كلها', () {
    final r = PurchaseCostMath.late(
      shareFils: 1000000,
      lineQty: 10,
      onHand: 20,
      avgCost: 1000,
    );
    expect(r.capitalizedFils, 1000000);
    expect(r.avgAfter, 1050);
  });

  test('العكس بلا بيع بينهما يعيد المتوسط كما كان', () {
    final r = PurchaseCostMath.late(
      shareFils: 1000000,
      lineQty: 10,
      onHand: 6,
      avgCost: 1000,
    );
    final back = PurchaseCostMath.reverse(
      capitalizedFils: r.capitalizedFils,
      remaining: r.remaining,
      onHand: 6,
      avgCost: r.avgAfter,
    );
    expect(back.heldFils, 600000);
    expect(back.soldFils, 0);
    expect(back.avgAfter, closeTo(1000, 1e-9));
  });

  test('العكس بعد بيع نصف الباقي: النصف يعود للربح', () {
    final back = PurchaseCostMath.reverse(
      capitalizedFils: 600000,
      remaining: 6,
      onHand: 3,
      avgCost: 1100,
    );
    expect(back.heldFils, 300000);
    expect(back.soldFils, 300000);
    expect(back.avgAfter, closeTo(1000, 1e-9));
  });
}
