import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/verticals/oil_change/models/oil_change_oil_catalog_entry.dart';
import 'package:naboo/verticals/oil_change/utils/assistant_oil_match.dart';

OilChangeOilCatalogEntry e(int id, String b, String v) =>
    OilChangeOilCatalogEntry(id: id, brandName: b, viscosity: v, sellPerLiterFils: 0);

void main() {
  final cat = [e(1, 'كاسترول', '5W-30'), e(2, 'كاسترول', '0W-20'), e(3, 'توتال', '5W-30'), e(4, 'موبيل 1', '0W-40')];

  test('اسم المساعد الكامل يطابق الاسم واللزوجة', () {
    expect(matchAssistantOil('زيت كاسترول 0W-20 4 لتر', cat)?.id, 2);
    expect(matchAssistantOil('زيت توتال 5w30', cat)?.id, 3);
  });
  test('اسم واحد بلزوجة واحدة يكفي، وغير المعروف لا يطابق', () {
    expect(matchAssistantOil('موبيل 1', cat)?.id, 4);
    expect(matchAssistantOil('كاسترول', cat), isNull, reason: 'لزوجتان، لا نخمّن');
    expect(matchAssistantOil('زيت شل 10W-40', cat), isNull);
  });
}
