// المرحلة 4 من docs/specs/oil_card_whatsapp_shape_plan_ar.md — «شكل بطاقة واتساب».
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/verticals/oil_change/models/tenant_whatsapp_gateway_record.dart';
import 'package:naboo/verticals/oil_change/services/oil_card_whatsapp_settings.dart';
import 'package:naboo/verticals/oil_change/utils/oil_card_lines.dart';
import 'package:naboo/verticals/oil_change/utils/oil_change_auto_whatsapp_message.dart';

void main() {
  final svc = OilCardWhatsappSettingsService.instance;
  setUp(svc.resetForTest);
  tearDown(svc.resetForTest);

  group('الصف', () {
    test('لا صف = صورة بلا أسطر مخفية', () {
      final s = OilCardWhatsappSettings.fromRow(null);
      expect(s.mode, OilCardWhatsappMode.image);
      expect(s.hiddenFields, isEmpty);
    });

    test('يقرأ النص والمخفي ويتجاهل مفتاحاً غير مسموح', () {
      final s = OilCardWhatsappSettings.fromRow({
        'mode': 'text',
        'hidden_fields': ['employee', 'car', 'notes'],
      });
      expect(s.mode, OilCardWhatsappMode.text);
      expect(s.hiddenFields, {'employee', 'notes'});
    });

    test('الترتيب والأسماء: تُقرأ وتُكتب ويُرمى المفتاح الغريب', () {
      final s = OilCardWhatsappSettings.fromRow({
        'mode': 'text',
        'hidden_fields': <String>[],
        'field_order': ['oil', 'xx', 'car'],
        'field_labels': {'oil': 'زيت المحرك:', 'xx': 'y', 'notes': '  '},
        'rating_ask': false,
      });
      expect(s.fieldOrder, ['oil', 'car']);
      expect(s.fieldLabels, {'oil': 'زيت المحرك'});
      expect(s.ratingAsk, isFalse);
      final row = s.toRow('u1');
      expect(row['field_labels'], {'oil': 'زيت المحرك'});
      expect(OilCardWhatsappSettings.fromRow(row), s);
    });

    test('الكتابة: مفاتيح بترتيب ثابت وكلها ضمن قيد الجدول', () {
      final row = const OilCardWhatsappSettings(
        mode: OilCardWhatsappMode.text,
        hiddenFields: {'payment', 'employee'},
      ).toRow('u1');
      expect(row['tenant_user_id'], 'u1');
      expect(row['mode'], 'text');
      expect(row['hidden_fields'], ['payment', 'employee']);
      expect(row['field_order'], isEmpty);
      expect(row['rating_ask'], isTrue);
      for (final k in oilCardHideableFields.keys) {
        expect(oilCardLineKeys, contains(k));
      }
    });
  });

  group('التحميل والحفظ', () {
    test('يُقرأ مرة واحدة ثم من الذاكرة، و fresh يعيد القراءة', () async {
      var reads = 0;
      svc.readRow = (_) async {
        reads++;
        return {'mode': 'text', 'hidden_fields': <String>[]};
      };
      expect((await svc.load('u1')).mode, OilCardWhatsappMode.text);
      await svc.load('u1');
      expect(reads, 1);
      await svc.load('u1', fresh: true);
      expect(reads, 2);
    });

    test('فشل القراءة أثناء الإرسال → الافتراضي ولا يرمي', () async {
      svc.readRow = (_) async => throw StateError('offline');
      final s = await svc.load('u1');
      expect(s, OilCardWhatsappSettings.defaults);
    });

    test('فشل القراءة في الشاشة (fresh) → يظهر الخطأ', () async {
      svc.readRow = (_) async => throw StateError('offline');
      expect(svc.load('u1', fresh: true), throwsStateError);
    });

    test('الحفظ يكتب الصف ويحدّث الذاكرة بلا قراءة جديدة', () async {
      Map<String, dynamic>? written;
      var reads = 0;
      svc.readRow = (_) async {
        reads++;
        return null;
      };
      svc.writeRow = (row) async => written = row;
      const next = OilCardWhatsappSettings(
        mode: OilCardWhatsappMode.text,
        hiddenFields: {'notes'},
      );
      await svc.save('u1', next);
      expect(written?['hidden_fields'], ['notes']);
      expect(await svc.load('u1'), next);
      expect(reads, 0);
    });

    test('فشل الحفظ لا يغيّر الذاكرة', () async {
      svc.readRow = (_) async => null;
      svc.writeRow = (_) async => throw StateError('offline');
      await svc.load('u1');
      await expectLater(
        svc.save(
          'u1',
          const OilCardWhatsappSettings(mode: OilCardWhatsappMode.text),
        ),
        throwsStateError,
      );
      expect((await svc.load('u1')).mode, OilCardWhatsappMode.image);
    });

    test('حساب آخر لا يأخذ ذاكرة الأول', () async {
      svc.readRow = (uid) async =>
          uid == 'u1' ? {'mode': 'text'} : {'mode': 'image'};
      expect((await svc.load('u1')).mode, OilCardWhatsappMode.text);
      expect((await svc.load('u2')).mode, OilCardWhatsappMode.image);
    });
  });

  test('حالة القوالب: معتمد / بانتظار لكل وضع', () {
    final t = OilCardTemplateStatus.fromRows([
      {'template_name': 'oil_card_image_ar', 'status': 'pending'},
      {'template_name': 'oil_card_l1_ar', 'status': 'approved'},
      {'template_name': 'oil_card_l2_ar', 'status': 'approved'},
      {'template_name': 'oil_card_lines_ar', 'status': 'approved'},
    ]);
    expect(t.readyFor(OilCardWhatsappMode.image), isFalse);
    expect(t.pendingFor(OilCardWhatsappMode.image), isTrue);
    expect(t.readyFor(OilCardWhatsappMode.text), isTrue);
    expect(t.approvedLineTemplates, 2);
  });

  test('قيمة المزود في القاعدة', () {
    expect(
      tenantWhatsappProviderDbValue(TenantWhatsappProvider.cloudApi),
      'cloud_api',
    );
    expect(
      tenantWhatsappProviderDbValue(TenantWhatsappProvider.dualhook),
      'dualhook',
    );
  });

  test('رسالة QR تحذف الأسطر المخفية', () {
    final order = {
      'customerNameSnapshot': 'باقر',
      'deviceName': 'كامري',
      'oilType': 'توتال',
      'technicianName': 'علي',
      'issueDescription': 'صوت بالمحرك',
    };
    final all = buildOilChangeAutoWhatsAppMessage(
      order: order,
      storeTitle: 'بابل',
    );
    expect(all, contains('علي'));
    final hidden = buildOilChangeAutoWhatsAppMessage(
      order: order,
      storeTitle: 'بابل',
      hiddenFields: {'employee', 'notes'},
    );
    expect(hidden, isNot(contains('علي')));
    expect(hidden, isNot(contains('صوت بالمحرك')));
    expect(hidden, contains('توتال'));
  });
}
