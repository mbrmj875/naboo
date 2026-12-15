// نص المحل الخاص لرسائل واتساب — §8 البند 2 في docs/specs/oil_card_text_custom_plan_ar.md.
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:naboo/verticals/oil_change/services/oil_card_whatsapp_settings.dart';
import 'package:naboo/verticals/oil_change/services/wa_custom_text_service.dart';
import 'package:naboo/verticals/oil_change/utils/oil_change_auto_whatsapp_message.dart';

void main() {
  setUpAll(() async => initializeDateFormatting('ar'));

  test('النص المقترح صالح للنوعين', () {
    for (final k in WaCustomTextKind.values) {
      expect(waCustomTextProblemAr(k, waCustomTextStarter[k]!), isNull, reason: k.id);
    }
  });

  test('فحص النص مطابق لقيود واتساب', () {
    const k = WaCustomTextKind.oilCard;
    expect(waCustomTextProblemAr(k, ''), contains('اكتب'));
    expect(waCustomTextProblemAr(k, '{الاسم} أهلاً بك عندنا'), contains('يبدأ بمتغير'));
    expect(waCustomTextProblemAr(k, 'أهلاً بك يا {الاسم}'), contains('ينتهي بمتغير'));
    expect(waCustomTextProblemAr(k, 'أهلاً {الزبون} شكراً لكم'), contains('غير معروف'));
    expect(
      waCustomTextProblemAr(WaCustomTextKind.debt, 'أهلاً {السيارة} شكراً لكم'),
      contains('غير معروف'),
    );
    expect(waCustomTextProblemAr(k, 'أهلاً {الاسم} {المحل} شكراً'), contains('بين كل متغيرين'));
    expect(waCustomTextProblemAr(k, 'أهلاً {الاسم}، عندنا خصم اليوم.'), contains('الترويج'));
    expect(waCustomTextHasPromo('العروض الجديدة'), isTrue);
    expect(waCustomTextHasPromo('نعرض عليك تفاصيل الزيارة'), isFalse);
  });

  test('التعبئة: القيمة أو المثال في المعاينة أو شرطة', () {
    const body = 'أهلاً {الاسم}، سيارتك {السيارة} شكراً.';
    expect(
      renderWaCustomText(WaCustomTextKind.oilCard, body, {'customer': 'باقر'}),
      'أهلاً باقر، سيارتك - شكراً.',
    );
    expect(
      renderWaCustomText(
        WaCustomTextKind.oilCard,
        body,
        {'customer': 'باقر'},
        useExamples: true,
      ),
      'أهلاً باقر، سيارتك تويوتا كامري شكراً.',
    );
  });

  test('قيم بطاقة حقيقية: التفاصيل بترتيب المحل، والزيت مجمّع', () {
    final v = oilCardCustomTextValues(
      order: {
        'customerNameSnapshot': 'باقر',
        'deviceName': 'كامري',
        'oilType': 'توتال',
        'oilViscosity': '10W40',
        'technicianName': 'علي',
      },
      storeTitle: 'مركز النور',
      settings: const OilCardWhatsappSettings(
        fieldOrder: ['employee', 'oil'],
        hiddenFields: {'car'},
      ),
      detailsSeparator: '\n',
    );
    expect(v['customer'], 'باقر');
    expect(v['oil'], 'توتال 10W40');
    expect(v['details']!.split('\n').first, startsWith('👨‍🔧'));
    expect(v['details'], isNot(contains('🚗')));
  });

  test('القائمة: المختار من الخادم فقط، والحد 5، وتذكير الغيار بلا جاهز', () {
    final st = WaCustomTextState.fromJson({
      'official': true,
      'texts': [
        for (var i = 0; i < 5; i++)
          {
            'id': 'd$i',
            'kind': 'debt',
            'body_ar': 'نص $i',
            'status': i == 0 ? 'approved' : 'pending',
          },
        {'id': 'f1', 'kind': 'followup', 'body_ar': 'x', 'status': 'approved', 'title': 'قالبي الحالي'},
        {'id': 'bad', 'kind': 'other', 'body_ar': 'x'},
      ],
      'choices': [
        {'kind': 'followup', 'custom_text_id': 'f1'},
      ],
    });
    expect(st.of(WaCustomTextKind.debt), hasLength(5));
    expect(st.full(WaCustomTextKind.debt), isTrue);
    expect(st.chosen(WaCustomTextKind.debt), isNull, reason: 'موافقة ميتا لا تختار وحدها');
    expect(st.chosen(WaCustomTextKind.followup)!.title, 'قالبي الحالي');
    expect(st.of(WaCustomTextKind.oilCard), isEmpty);
    expect(st.texts.first.statusAr, contains('وافقت'));
    expect(st.texts[1].statusAr, contains('بانتظار'));
    expect(WaCustomTextState.fromJson(null).texts, isEmpty);
  });
}
