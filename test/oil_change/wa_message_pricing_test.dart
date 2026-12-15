import 'package:flutter_test/flutter_test.dart';

import 'package:naboo/verticals/oil_change/services/wa_message_pricing.dart';

void main() {
  group('WaMessagePricing', () {
    test('1000 monthly is 25000', () {
      expect(WaMessagePricing.monthlyIqd(1000), 25000);
    });

    test('أقل شيء 1000 ويزيد 50 خمسين', () {
      expect(WaMessagePricing.clampQty(300), 1000);
      expect(WaMessagePricing.clampQty(1020), 1000);
      expect(WaMessagePricing.clampQty(1030), 1050);
      expect(WaMessagePricing.clampQty(1250), 1250);
      expect(WaMessagePricing.clampQty(99999), 20000);
    });

    test('فحص العدد المكتوب', () {
      expect(waPackQtyProblemAr(1100), isNull);
      expect(waPackQtyProblemAr(950), contains('أقل شيء 1000'));
      expect(waPackQtyProblemAr(1025), contains('1000 أو 1050'));
      expect(waPackQtyProblemAr(null), isNotNull);
    });

    test('annual is two free months', () {
      expect(WaMessagePricing.yearlyFullIqd(1000), 300000);
      expect(WaMessagePricing.yearlyPayIqd(1000), 250000);
      expect(WaMessagePricing.yearlySavingsIqd(1000), 50000);
    });

    test('1050 شهرياً 26250 وسنوياً 262500', () {
      expect(WaMessagePricing.monthlyIqd(1050), 26250);
      expect(WaMessagePricing.yearlyPayIqd(1050), 262500);
    });
  });
}
