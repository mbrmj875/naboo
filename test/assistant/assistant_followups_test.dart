import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/assistant/assistant_tool_guard.dart';
import 'package:naboo/assistant/assistant_tool_result.dart';
import 'package:naboo/assistant/exec/assistant_actions.dart';
import 'package:naboo/assistant/ui/assistant_controller.dart';
import 'package:naboo/assistant/tools/exec_tools.dart';
import 'package:naboo/assistant/exec/assistant_prefill.dart';
import 'package:naboo/verticals/oil_change/models/oil_change_oil_catalog_entry.dart';

void main() {
  setUp(AssistantActions.reset);

  test('اقتراح طباعة الوصل يُحذف والبيع غير محفوظ، ويبقى بعد الحفظ', () {
    const f = ['أطبع الوصل هسه', 'شكد صار حسابه', 'غيّر الكمية'];
    expect(visibleFollowups(f), f);
    AssistantActions.pendingUnsaved = 'prepare_direct_sale';
    expect(visibleFollowups(f), ['شكد صار حسابه', 'غيّر الكمية']);
    expect(visibleFollowups(const ['وين ألاقي الوصل؟']), ['وين ألاقي الوصل؟']);
  });

  test('لا اقتراحات تحت سؤال للمستخدم أو أزرار اختيار', () {
    const f = ['أي وحدة أختار', 'شكد صار المجموع', 'ألغي البطاقة'];
    expect(visibleFollowups(f, answer: 'بأي قائمة؟'), isEmpty);
    final pick = AssistantToolResult.success('propose_purchase_cost', const [
      {'ask_list': true, 'choices': ['أ', 'ب']},
    ]);
    expect(visibleFollowups(f, answer: 'اختر القائمة', results: [pick]), isEmpty);
    expect(visibleFollowups(f, answer: 'مبيعات اليوم 50,000'), f);
  });

  test('البطاقة المجهّزة تُفتح بنفسها، إلا إذا كان الجواب سؤالاً', () {
    final id = AssistantActions.register((_) async => null);
    final r = [
      AssistantToolResult.success('stock_search', const []),
      AssistantToolResult.success('prepare_oil_card', const [], extra: {'action_id': id}),
    ];
    expect(formToOpen(r, 'فتحتلك البطاقة معبّأة، كمّل العدّاد واضغط حفظ.'), id);
    expect(formToOpen(r, 'شنو رقم اللوحة؟'), isNull);
    // سؤال «أي واحد؟» بلا action_id وبطاقة تأكيد propose_* لا تُفتح.
    expect(formToOpen([AssistantToolResult.success('prepare_direct_sale', const [])], 'تم'), isNull);
    expect(formToOpen([AssistantToolResult.success('propose_price_change', const [], extra: {'action_id': id})], 'تم'), isNull);
  });

  test('تقارير المبيعات والمقارنة تأخذ مهلة أطول من 4 ثوانٍ', () {
    expect(AssistantToolGuard.slowTools, containsAll(['sales_summary', 'compare_periods', 'day_summary']));
    expect(AssistantToolGuard.slowTimeout.inSeconds, greaterThanOrEqualTo(15));
  });

  group('مخزون الزيت باللتر', () {
    test('حجم العبوة من الاسم', () {
      expect(PrepareOilCardTool.packLiters('زيت كاسترول 4 0W-20 لتر'), isNull);
      expect(PrepareOilCardTool.packLiters('زيت توتال 5W-30 4 لتر'), 4);
      expect(PrepareOilCardTool.packLiters('زيت كاسترول 0W-20 4 لتر'), 4);
      expect(PrepareOilCardTool.packLiters('زيت 2.5 لتر'), 2.5);
      expect(PrepareOilCardTool.packLiters('Mobil 5W-30 1L'), 1);
      expect(PrepareOilCardTool.packLiters('زيت شل 10W-40'), isNull);
    });
    test('5 عبوات 4 لتر = 20 لتر، لا 5', () {
      expect(PrepareOilCardTool.litersInStock({'name': 'زيت توتال 5W-30 4 لتر', 'qty': 5, 'unit': 'قطعة'}), 20);
      expect(PrepareOilCardTool.litersInStock({'name': 'زيت مفتوح', 'qty': 7.5, 'unit': 'لتر'}), 7.5);
      expect(PrepareOilCardTool.litersInStock({'name': 'زيت بلا حجم', 'qty': 5, 'unit': 'قطعة'}), isNull);
    });
  });

  test('الإضافات الفارغة لا تظهر «[]»', () {
    final p = AssistantPrefill(tool: 'prepare_oil_card', turnId: 't', values: {'plate': '12345', 'extras': <String>[]});
    expect(p.filled(only: {'extras'}), isEmpty);
    final q = AssistantPrefill(tool: 'prepare_oil_card', turnId: 't', values: {'extras': ['فلتر توتال']});
    expect(q.filled(only: {'extras'}).single.$2, 'فلتر توتال');
  });

  test('زيت ليس في قائمة زيوت البطاقة يُبلَّغ عنه', () {
    const cat = [
      OilChangeOilCatalogEntry(id: 1, brandName: 'ادنول الالماني', viscosity: '5W-30', sellPerLiterFils: 0),
      OilChangeOilCatalogEntry(id: 2, brandName: 'كاسترول', viscosity: '0W-20', sellPerLiterFils: 0),
    ];
    final miss = PrepareOilCardTool.cardOilNote('زيت موبيل 1 5W-30 4 لتر', cat)!;
    expect(miss['in_card_list'], false);
    expect(miss['card_brands'], contains('كاسترول'));
    final hit = PrepareOilCardTool.cardOilNote('زيت كاسترول 0W-20 4 لتر', cat)!;
    expect(hit['in_card_list'], true);
    expect(hit['viscosity'], '0W-20');
    expect(PrepareOilCardTool.cardOilNote('اي زيت', const []), isNull);
  });
}
