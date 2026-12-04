import 'dart:async';
import 'dart:io';

import 'package:naboo/verticals/oil_change/services/wa_oil_followup_scheduler.dart';
import 'package:naboo/verticals/oil_change/services/wa_followup_period.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  late List<(String, Map<String, dynamic>)> calls;
  late FutureOr<dynamic> Function(String) respond;

  WaOilFollowupScheduler build([String uid = 'u1']) =>
      WaOilFollowupScheduler.forTest((fn, params) async {
        calls.add((fn, params));
        return respond(fn);
      }, uid);

  Future<void> enqueue(WaOilFollowupScheduler s, {bool? consent, int id = 7}) =>
      s.enqueueAfterSave(
        orderId: id,
        customerPhone: '07701234567',
        order: const {},
        storeTitle: 'المحل',
        consent: consent,
      );

  List<String> names() => calls.map((c) => c.$1).toList();

  setUpAll(() => initializeDateFormatting('ar_SA'));

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    calls = [];
    respond = (fn) => fn == 'wa_recipient_consent_set' ? 'consented' : null;
  });

  test('الخيار المفعّل يسجل الموافقة ثم يجدول التذكير', () async {
    await enqueue(build(), consent: true);
    expect(names(), ['wa_recipient_consent_set', 'wa_followup_schedule_job']);
    expect(calls.first.$2['p_consented'], true);
  });

  test('رفض الزبون لا يجدول تذكيرًا', () async {
    respond = (fn) => 'opted_out';
    await enqueue(build(), consent: false);
    expect(names(), ['wa_recipient_consent_set']);
  });

  test('تصحيح البطاقة لا يغيّر الموافقة', () async {
    await enqueue(build());
    expect(names(), ['wa_followup_schedule_job']);
  });

  test('غياب دالة الموافقة قبل النشر لا يوقف التذكير', () async {
    respond = (fn) {
      if (fn == 'wa_recipient_consent_set') {
        throw const PostgrestException(message: 'x', code: '42883');
      }
    };
    await enqueue(build(), consent: true);
    expect(names().last, 'wa_followup_schedule_job');
  });

  // الخطأ الحقيقي من السيرفر (17 نوفمبر – 4 ديسمبر 2026): رد 404 من PostgREST.
  test(
    'دالة الموافقة غير موجودة (PGRST202) → التذكير يُجدول رغم ذلك',
    () async {
      respond = (fn) {
        if (fn == 'wa_recipient_consent_set') {
          throw const PostgrestException(
            message:
                'Could not find the function public.wa_recipient_consent_set'
                '(p_consented, p_phone) in the schema cache',
            code: 'PGRST202',
          );
        }
      };
      await enqueue(build(), consent: true);
      expect(names(), ['wa_recipient_consent_set', 'wa_followup_schedule_job']);
    },
  );

  test('انقطاع الشبكة لا يضيّع التذكير ويحفظ وقت الحفظ الأصلي', () async {
    final s = build();
    respond = (fn) => throw const SocketException('offline');
    await enqueue(s);
    final savedAt = calls.single.$2['p_saved_at'];

    calls.clear();
    respond = (fn) => null;
    await s.flushPending();
    expect(names(), ['wa_followup_schedule_job']);
    expect(calls.single.$2['p_saved_at'], savedAt);

    calls.clear();
    await s.flushPending();
    expect(calls, isEmpty);
  });

  test('الانقطاع يحفظ قرار الرفض أيضًا', () async {
    final s = build();
    respond = (fn) => throw const SocketException('offline');
    await enqueue(s, consent: false);

    calls.clear();
    respond = (fn) => 'opted_out';
    await s.flushPending();
    expect(names(), ['wa_recipient_consent_set']);
    expect(calls.single.$2['p_consented'], false);
  });

  test('المعلّق لحساب آخر لا يُرسل بهذا الحساب', () async {
    respond = (fn) => throw const SocketException('offline');
    await enqueue(build('u1'));

    calls.clear();
    respond = (fn) => null;
    await build('u2').flushPending();
    expect(calls, isEmpty);
    await build('u1').flushPending();
    expect(calls, hasLength(1));
  });

  test('رفض الخادم للطلب لا يبقى يتكرر', () async {
    final s = build();
    respond = (fn) =>
        throw const PostgrestException(message: 'bad', code: '22000');
    await enqueue(s);

    calls.clear();
    await s.flushPending();
    expect(calls, isEmpty);
  });

  Future<void> enqueueCar(
    WaOilFollowupScheduler s, {
    WaFollowupChoice? override,
    int id = 9,
  }) => s.enqueueAfterSave(
    orderId: id,
    customerPhone: '07701234567',
    order: const {'createdAt': '2026-12-04T10:00:00.000Z'},
    storeTitle: 'المحل',
    consent: true,
    plateKey: '12345بصرة',
    plateDisplay: '12345 البصرة',
    override: override,
  );

  test('اللوحة ومدة السيارة ووقت الزيارة تصل دالة الحجز', () async {
    await enqueueCar(
      build(),
      override: WaFollowupChoice.custom(const WaFollowupPeriod(10, 'day')),
    );
    final p = calls.last.$2;
    expect(calls.last.$1, 'wa_followup_schedule_job');
    expect(p['p_plate_key'], '12345بصرة');
    expect(p['p_plate_display'], '12345 البصرة');
    expect(p['p_visit_at'], '2026-12-04T10:00:00.000Z');
    expect(p['p_override'], {'mode': 'custom', 'value': 10, 'unit': 'day'});
  });

  test(
    'بلا تغيير من الموظف → p_override فارغ فتبقى مدة السيارة المحفوظة',
    () async {
      await enqueueCar(build());
      expect(calls.last.$2.containsKey('p_override'), isTrue);
      expect(calls.last.$2['p_override'], isNull);
    },
  );

  test('«بلا تذكير» و«الافتراضي» بشكلهما على السيرفر', () {
    expect(WaFollowupChoice.off.toJson(), {'mode': 'off'});
    expect(WaFollowupChoice.shopDefault.toJson(), {'mode': 'default'});
  });

  test('سيرفر قبل الترحيل (PGRST202) → حجز بقاعدة المحل لا ضياع', () async {
    respond = (fn) => null;
    final s = WaOilFollowupScheduler.forTest((fn, params) async {
      calls.add((fn, params));
      if (fn == 'wa_followup_schedule_job' &&
          params.containsKey('p_plate_key')) {
        throw const PostgrestException(
          message:
              'Could not find the function public.wa_followup_schedule_job',
          code: 'PGRST202',
        );
      }
      return fn == 'wa_recipient_consent_set' ? 'consented' : null;
    }, 'u1');
    await enqueueCar(s);
    final jobs = calls
        .where((c) => c.$1 == 'wa_followup_schedule_job')
        .toList();
    expect(jobs, hasLength(2));
    expect(jobs.last.$2.containsKey('p_plate_key'), isFalse);
  });

  test('انقطاع الشبكة يحفظ اختيار السيارة ويعيده كما هو', () async {
    final s = build();
    respond = (fn) => throw const SocketException('offline');
    await enqueueCar(s, override: WaFollowupChoice.off);

    calls.clear();
    respond = (fn) => fn == 'wa_recipient_consent_set' ? 'consented' : null;
    await s.flushPending();
    expect(calls.last.$2['p_override'], {'mode': 'off'});
    expect(calls.last.$2['p_plate_key'], '12345بصرة');
  });

  test('معلومات البطاقة من السيرفر', () async {
    respond = (fn) => {
      'enabled': true,
      'rule': {'value': 3, 'unit': 'month'},
      'rule_due': '2027-03-04T05:00:00+00:00',
      'override': {'mode': 'custom', 'value': 10, 'unit': 'day'},
      'override_due': '2026-12-14T05:00:00+00:00',
      'opted_out': false,
    };
    final info = await build().cardInfo(plateKey: 'x123', phone: '07701234567');
    expect(info!.enabled, isTrue);
    expect(info.rule, const WaFollowupPeriod(3, 'month'));
    expect(
      info.saved,
      WaFollowupChoice.custom(const WaFollowupPeriod(10, 'day')),
    );
    expect(info.savedDue, DateTime.utc(2026, 12, 14, 5).toLocal());
    expect(calls.single.$2, {'p_plate_key': 'x123', 'p_phone': '07701234567'});
  });

  test('«بلا تذكير» المحفوظ للسيارة يُقرأ كما هو', () {
    final info = WaFollowupCardInfo.fromJson({
      'enabled': true,
      'override': {'mode': 'off', 'value': null, 'unit': null},
    });
    expect(info.saved, WaFollowupChoice.off);
  });

  test('فشل القراءة لا يرمي', () async {
    respond = (fn) => throw const SocketException('offline');
    expect(await build().cardInfo(plateKey: 'x123'), isNull);
    expect(await build().duePreview(const WaFollowupPeriod(2, 'week')), isNull);
  });

  test('أسماء المدد بالعربي', () {
    expect(waFollowupPeriodLabel(1, 'month'), 'شهر');
    expect(waFollowupPeriodLabel(2, 'week'), 'أسبوعان');
    expect(waFollowupPeriodLabel(3, 'month'), '3 أشهر');
    expect(waFollowupPeriodLabel(10, 'day'), '10 أيام');
    expect(waFollowupPeriodLabel(40, 'day'), '40 يوماً');
    expect(waFollowupPeriodLabel(1, 'day'), 'يوم واحد');
  });

  test('حدود المدة مثل السيرفر', () {
    expect(const WaFollowupPeriod(730, 'day').isValidForCar, isTrue);
    expect(const WaFollowupPeriod(731, 'day').isValidForCar, isFalse);
    expect(const WaFollowupPeriod(24, 'month').isValidForCar, isTrue);
    expect(const WaFollowupPeriod(25, 'month').isValidForCar, isFalse);
    expect(const WaFollowupPeriod(0, 'week').isValidForCar, isFalse);
    expect(const WaFollowupPeriod(1, 'year').isValidForCar, isFalse);
  });

  test('تاريخ التذكير بالأشهر العراقية', () {
    expect(
      waFollowupDueLabel(DateTime(2027, 1, 17, 8), withTime: true),
      'الأحد 17 كانون الثاني 2027، 8:00 صباحاً',
    );
    expect(
      waFollowupDueLabel(DateTime(2026, 12, 5, 15, 30)),
      'السبت 5 كانون الأول 2026، 3:30 مساءً',
    );
  });
}
