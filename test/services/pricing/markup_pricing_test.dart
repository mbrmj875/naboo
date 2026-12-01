import 'package:naboo/services/pricing/markup_pricing.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('sellFromMarkup', () {
    test('10,000 و20٪ = 12,000 بلا قفز', () {
      expect(MarkupPricing.sellFromMarkup(10000, 20), 12000);
    });
    test('9,775 و20٪ = 11,730 تُقرَّب إلى 11,750', () {
      expect(MarkupPricing.sellFromMarkup(9775, 20), 11750);
    });
    test('نسبة صفر تعطي الشراء مقرّباً للأعلى', () {
      expect(MarkupPricing.sellFromMarkup(2050, 0), 2250);
      expect(MarkupPricing.sellFromMarkup(2000, 0), 2000);
    });
    test('شراء صفر أو نسبة سالبة = لا اقتراح', () {
      expect(MarkupPricing.sellFromMarkup(0, 20), isNull);
      expect(MarkupPricing.sellFromMarkup(1000, -5), isNull);
      expect(MarkupPricing.sellFromMarkup(1000, 5000), isNull);
    });
    test('سعر صغير لا ينزل تحت 250', () {
      expect(MarkupPricing.sellFromMarkup(100, 10), 250);
    });
  });

  group('markupFromPrices', () {
    test('كتابة البيع تعطي النسبة', () {
      expect(MarkupPricing.markupFromPrices(10000, 12000), closeTo(20, 1e-9));
      expect(MarkupPricing.markupFromPrices(98400, 110000), closeTo(11.79, 0.01));
    });
    test('شراء صفر = لا نسبة', () {
      expect(MarkupPricing.markupFromPrices(0, 5000), isNull);
    });
  });

  group('parsePercent و format', () {
    test('أرقام عربية وعلامة ٪', () {
      expect(MarkupPricing.parsePercent('٢٠٪'), 20);
      expect(MarkupPricing.parsePercent('12,5'), 12.5);
      expect(MarkupPricing.parsePercent(''), isNull);
      expect(MarkupPricing.parsePercent('abc'), isNull);
    });
    test('العرض', () {
      expect(MarkupPricing.format(20), '20');
      expect(MarkupPricing.format(11.79), '11.8');
    });
  });

  group('أقل سعر بيع يتبع النسبة', () {
    test('كان مساوياً للبيع فيبقى مساوياً', () {
      expect(
        MarkupPricing.minSellFollowing(oldSell: 13000, oldMin: 13000, newSell: 12500),
        12500,
      );
    });
    test('يحافظ على نسبته من البيع، لأقرب 250 للأسفل', () {
      // 11,000 من 13,000 = 84.6٪ ← 12,500 × 0.846 = 10,577 ← 10,500
      expect(
        MarkupPricing.minSellFollowing(oldSell: 13000, oldMin: 11000, newSell: 12500),
        10500,
      );
    });
    test('لا يزيد على البيع، والفارغ يبقى فارغاً', () {
      expect(
        MarkupPricing.minSellFollowing(oldSell: 10000, oldMin: 15000, newSell: 12000),
        12000,
      );
      expect(
        MarkupPricing.minSellFollowing(oldSell: 10000, oldMin: 0, newSell: 12000),
        isNull,
      );
    });
  });
}
