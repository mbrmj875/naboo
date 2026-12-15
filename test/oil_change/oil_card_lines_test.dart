// المرحلة 2 من docs/specs/oil_card_whatsapp_shape_plan_ar.md — أسطر بطاقة
// الغيار على واتساب: سطر لكل ما حدث فقط، بلا شرطة ولا عنوان فارغ.
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:naboo/verticals/oil_change/utils/oil_card_lines.dart';
import 'package:naboo/verticals/oil_change/utils/oil_change_auto_whatsapp_message.dart';
import 'package:naboo/verticals/oil_change/utils/oil_change_filter_format.dart';

final _twoFilters = encodeOilFiltersJson(const [
  OilFilterLineData(
    code: 'engine',
    name: 'فلتر تويوتا',
    priceFils: 5000000,
    label: 'فلتر المحرك',
  ),
  OilFilterLineData(
    code: 'air',
    name: 'فلتر هواء',
    priceFils: 4000000,
    label: 'فلتر الهواء',
  ),
]);

Map<String, dynamic> _full() => {
  'customerNameSnapshot': 'باقر',
  'deviceName': 'تويوتا كامري',
  'carModel': '2018',
  'engineSize': '2.5',
  'deviceSerial': '12345',
  'odometerCurrent': '120500',
  'odometerNext': '125500',
  'oilType': 'توتال',
  'oilViscosity': '10W40',
  'oilSize': '4 لتر',
  'hydraulicType': 'موبيل',
  'hydraulicSize': '1 لتر',
  'powerHydraulicCustomerProvided': 1,
  'oilFiltersJson': _twoFilters,
  'requestedServices': 'غسل محرك, تشحيم',
  'estimatedPriceFils': 50000000,
  'agreedPriceFils': 45000000,
  'advancePaymentFils': 30000000,
  'technicianName': 'علي',
  'issueDescription': 'صوت خفيف\nبالقير',
};

List<String> _keys(List<OilCardLine> lines) => lines.map((l) => l.key).toList();

void main() {
  setUpAll(() async => initializeDateFormatting('ar'));

  test('بطاقة كاملة: كل الأسطر بالترتيب الثابت', () {
    final lines = buildOilCardLines(
      order: _full(),
      productsSummary: 'منظف بخاخ ×1',
    );
    expect(_keys(lines), oilCardLineKeys);
    final byKey = {for (final l in lines) l.key: l.text};
    expect(
      byKey['car'],
      '🚗 *السيارة:* تويوتا كامري · 2018 · 2.5 · لوحة 12345',
    );
    expect(byKey['odometer'], contains('120500 كم'));
    expect(byKey['odometer'], contains('*الغيار القادم:* 125500 كم'));
    expect(byKey['oil'], '🛢️ *الزيت:* توتال · 10W40 · 4 لتر');
    expect(byKey['hyd_gear'], '🧴 *هيدروليك القير:* موبيل · 1 لتر');
    expect(byKey['hyd_power'], '🧴 *هيدروليك الباور:* من العميل');
    expect(byKey['filters'], startsWith('🔧 *الفلاتر:* '));
    expect(byKey['services'], '📋 *الخدمات:* غسل محرك، تشحيم');
    expect(byKey['discount'], contains('*الخصم:*'));
    expect(byKey['payment'], contains('*المتبقي:*'));
    expect(byKey['employee'], '👨‍🔧 *الفني:* علي');
    // لا أسطر جديدة داخل السطر — ميتا ترفضها في المعامل.
    for (final l in lines) {
      expect(l.text, isNot(contains('\n')));
      expect(l.text, isNot(contains(RegExp(r' {5,}'))));
      expect(l.text.length, lessThanOrEqualTo(oilCardLineMaxLength));
    }
  });

  test('بيع منتج فقط: سطر المنتجات والدفع فقط، بلا زيت ولا فلتر ولا شرطة', () {
    final lines = buildOilCardLines(
      order: {
        'customerNameSnapshot': 'أحمد',
        'agreedPriceFils': 12000000,
        'advancePaymentFils': 12000000,
      },
      productsSummary: 'منظف بخاخ ×2',
    );
    expect(_keys(lines), ['products', 'payment']);
    expect(lines.last.text, contains('مدفوع بالكامل ✅'));
    expect(lines.map((l) => l.text).join(), isNot(contains(' -')));
  });

  test('زيت بلا هيدروليك ولا فلتر: لا سطر لهما', () {
    final order = _full()
      ..remove('hydraulicType')
      ..remove('hydraulicSize')
      ..remove('powerHydraulicCustomerProvided')
      ..remove('oilFiltersJson');
    final keys = _keys(buildOilCardLines(order: order));
    expect(keys, isNot(contains('hyd_gear')));
    expect(keys, isNot(contains('hyd_power')));
    expect(keys, isNot(contains('filters')));
    expect(keys, contains('oil'));
  });

  test('بلا خصم: لا سطر «قبل التخفيض»', () {
    final order = _full()..remove('estimatedPriceFils');
    expect(_keys(buildOilCardLines(order: order)), isNot(contains('discount')));
  });

  test('الحقول المخفية من إعدادات المحل لا تظهر', () {
    final lines = buildOilCardLines(
      order: _full(),
      hiddenFields: {'employee', 'notes', 'odometer'},
    );
    final keys = _keys(lines);
    expect(keys, isNot(contains('employee')));
    expect(keys, isNot(contains('notes')));
    expect(keys, isNot(contains('odometer')));
    expect(keys, contains('car'));
  });

  test('الدين السابق يدخل سطر الدفع', () {
    final lines = buildOilCardLines(
      order: {'agreedPriceFils': 20000000, 'advancePaymentFils': 10000000},
      priorOpenDebtFils: 5000000,
    );
    expect(lines.single.text, contains('دين سابق'));
    expect(lines.single.text, contains('='));
  });

  test('دين سابق فقط بلا مبلغ للزيارة يبقى ظاهراً', () {
    final lines = buildOilCardLines(
      order: const {},
      priorOpenDebtFils: 7000000,
    );
    expect(lines.single.key, 'payment');
    expect(lines.single.text, contains('*دين سابق:*'));
  });

  test('الملاحظات بسطر جديد تصبح سطراً واحداً', () {
    final notes = buildOilCardLines(
      order: _full(),
    ).firstWhere((l) => l.key == 'notes');
    expect(notes.text, '📝 *ملاحظات:* صوت خفيف، بالقير');
  });

  test('سطر طويل جداً يُقصّ', () {
    final lines = buildOilCardLines(order: {'issueDescription': 'ا' * 500});
    expect(lines.single.text.length, oilCardLineMaxLength);
    expect(lines.single.text, endsWith('…'));
  });

  test('معاملات القالب: مفاتيح line_ تُضاف مع المفاتيح القديمة', () {
    final params = buildOilChangeCardTemplateParams(
      order: {'oilType': 'توتال', 'agreedPriceFils': 20000000},
      storeTitle: 'بابل',
    );
    expect(params['oil_brand'], 'توتال');
    expect(params['line_oil'], '🛢️ *الزيت:* توتال');
    expect(params.containsKey('line_payment'), isTrue);
    expect(params.containsKey('line_filters'), isFalse);
    expect(params.containsKey('line_hyd_gear'), isFalse);
  });

  test('الرسالة الحرة (QR) تستعمل نفس الأسطر ولا تكتب ما لم يحدث', () {
    final msg = buildOilChangeAutoWhatsAppMessage(
      order: {'customerNameSnapshot': 'أحمد', 'agreedPriceFils': 12000000},
      storeTitle: 'بابل',
      productsSummary: 'منظف ×1',
    );
    expect(msg, contains('🛒 *المنتجات:* منظف ×1'));
    expect(msg, isNot(contains('الزيت:')));
    expect(msg, isNot(contains('الفلاتر')));
    expect(msg, isNot(contains('هيدروليك')));
  });

  group('ترتيب المحل وأسماؤه (المرحلة أ)', () {
    test('الترتيب كما رتّبه المحل، والباقي بعده بالترتيب الثابت', () {
      final lines = buildOilCardLines(
        order: _full(),
        fieldOrder: const ['oil', 'payment', 'car'],
      );
      expect(_keys(lines).take(4), ['oil', 'payment', 'car', 'odometer']);
      expect(lines.length, oilCardLineKeys.length - 1); // بلا منتجات
    });

    test('اسم المحل يحل محل الرمز والعنوان', () {
      final byKey = {
        for (final l in buildOilCardLines(
          order: _full(),
          fieldLabels: const {'oil': 'زيت المحرك 🛢️', 'payment': 'الحساب'},
        ))
          l.key: l.text,
      };
      expect(byKey['oil'], '*زيت المحرك 🛢️:* توتال · 10W40 · 4 لتر');
      expect(byKey['payment'], startsWith('*الحساب:* *الإجمالي:*'));
      expect(byKey['car'], startsWith('🚗 *السيارة:*'));
    });

    test('تنظيف الاسم: سطر واحد بلا نجوم ولا نقطتين', () {
      expect(cleanOilCardLabel(' *زيت*\nالمحرك: '), 'زيت المحرك');
      expect(cleanOilCardLabel('x' * 40).length, oilCardLabelMaxLength);
    });

    test('الخانات: السطر i في الخانة غير المخفية i فيصل بالترتيب', () {
      final lines = buildOilCardLines(
        order: _full(),
        hiddenFields: const {'employee', 'notes'},
        fieldOrder: const ['payment', 'oil'],
      );
      final params = oilCardLinesAsTemplateParams(
        lines,
        hiddenFields: const {'employee', 'notes'},
      );
      expect(params.keys, isNot(contains('line_employee')));
      expect(params['line_car'], startsWith('💰'));
      expect(params['line_odometer'], startsWith('🛢️'));
      expect(params.length, lines.length);
    });

    test('بلا تخصيص: المعاملات بمفاتيحها كما كانت', () {
      final params = buildOilChangeCardTemplateParams(
        order: _full(),
        storeTitle: 'المحل',
      );
      expect(params['line_oil'], startsWith('🛢️ *الزيت:*'));
      expect(params['line_employee'], startsWith('👨‍🔧'));
    });
  });
}
