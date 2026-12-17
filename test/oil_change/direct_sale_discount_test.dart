import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/services/returns/return_discount_share.dart';
import 'package:naboo/verticals/oil_change/services/direct_sale_discount.dart';

void main() {
  const lines = [
    DirectSaleLineCost(name: 'زيت', saleFils: 30000, costFils: 24000),
    DirectSaleLineCost(name: 'فلتر', saleFils: 10000, costFils: 6000),
  ];

  DirectSaleDiscountQuote quote(DirectSaleDiscountMode mode, double v) =>
      DirectSaleDiscountQuote.compute(
        lines: lines,
        input: DirectSaleDiscountInput(mode: mode, value: v),
      );

  group('خصم البيع المباشر', () {
    test('المبلغ يُطرح من الإجمالي وتُحسب نسبته المكافئة', () {
      final q = quote(DirectSaleDiscountMode.amount, 2);
      expect(q.subtotalFils, 40000);
      expect(q.discountFils, 2000);
      expect(q.totalFils, 38000);
      expect(q.percent, closeTo(5, 1e-9));
      expect(q.belowCost, isFalse);
      expect(q.profitAfterFils, 8000);
    });

    test('النسبة تُقرَّب لأقرب دينار', () {
      final q = DirectSaleDiscountQuote.compute(
        lines: const [
          DirectSaleLineCost(name: 'زيت', saleFils: 12500, costFils: 9000),
        ],
        input: const DirectSaleDiscountInput(
          mode: DirectSaleDiscountMode.percent,
          value: 10,
        ),
      );
      expect(q.discountFils, 1000, reason: '1,250 فلس تُقرَّب إلى دينار');
    });

    test('أقصى خصم بلا خسارة = الربح كله، وما فوقه تحت سعر الشراء', () {
      expect(quote(DirectSaleDiscountMode.amount, 10).maxNoLossFils, 10000);
      expect(quote(DirectSaleDiscountMode.amount, 10).belowCost, isFalse);
      final over = quote(DirectSaleDiscountMode.amount, 11);
      expect(over.belowCost, isTrue);
      expect(over.lossFils, 1000);
    });

    test('الخصم لا يتجاوز مجموع الأسطر، والقيم الفاسدة صفر', () {
      expect(quote(DirectSaleDiscountMode.amount, 999).discountFils, 40000);
      expect(quote(DirectSaleDiscountMode.percent, 150).discountFils, 40000);
      expect(quote(DirectSaleDiscountMode.amount, -5).discountFils, 0);
      expect(quote(DirectSaleDiscountMode.amount, double.nan).discountFils, 0);
    });

    test('الصنف بلا سعر شراء: تنبيه ولا يُحسب تحت التكلفة', () {
      final q = DirectSaleDiscountQuote.compute(
        lines: const [
          DirectSaleLineCost(name: 'زيت', saleFils: 10000, costFils: 8000),
          DirectSaleLineCost(name: 'بخاخ', saleFils: 5000, costFils: null),
        ],
        input: const DirectSaleDiscountInput(value: 6),
      );
      expect(q.hasUnknownCost, isTrue);
      expect(q.unknownCostNames, ['بخاخ']);
      expect(q.maxNoLossFils, 7000);
      expect(q.belowCost, isFalse);
    });

    test(
      'الموافقة: المالك حر، كامل الصلاحية ضمن الربح، المحدود يطلب، تحت التكلفة للمالك',
      () {
        final ok = quote(DirectSaleDiscountMode.amount, 2);
        final below = quote(DirectSaleDiscountMode.amount, 12);
        final none = quote(DirectSaleDiscountMode.amount, 0);
        DirectSaleDiscountApproval need(
          DirectSaleDiscountQuote q, {
          bool owner = false,
          bool elevated = false,
        }) => directSaleDiscountApproval(
          quote: q,
          isOwner: owner,
          elevated: elevated,
        );
        expect(need(none), DirectSaleDiscountApproval.none);
        expect(need(below, owner: true), DirectSaleDiscountApproval.none);
        expect(need(ok, elevated: true), DirectSaleDiscountApproval.none);
        expect(need(ok), DirectSaleDiscountApproval.staff);
        expect(need(below, elevated: true), DirectSaleDiscountApproval.owner);
        expect(need(below), DirectSaleDiscountApproval.owner);
      },
    );
  });

  group('حصة الخصم في الإرجاع', () {
    test('النسبة المحفوظة تُستعمل كما هي', () {
      expect(
        returnDiscountRatio(
          discountPercent: 10,
          discount: 4,
          originalLinesSubtotal: 40,
        ),
        closeTo(0.1, 1e-9),
      );
    });

    test('خصم بمبلغ بلا نسبة (بطاقة الزيت) يُحسب من المجموع', () {
      expect(
        returnDiscountRatio(
          discountPercent: 0,
          discount: 5,
          originalLinesSubtotal: 50,
        ),
        closeTo(0.1, 1e-9),
      );
    });

    test('بلا خصم = صفر', () {
      expect(
        returnDiscountRatio(
          discountPercent: 0,
          discount: 0,
          originalLinesSubtotal: 50,
        ),
        0,
      );
    });
  });
}
