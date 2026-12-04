import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/verticals/oil_change/services/wa_followup_period.dart';
import 'package:naboo/verticals/oil_change/services/wa_messages_hub_service.dart';
import 'package:naboo/verticals/oil_change/widgets/wa_car_overrides_section.dart';

class _FakeHub implements WaMessagesHubService {
  _FakeHub(this.rows);
  List<WaCarOverride> rows;

  @override
  Future<List<WaCarOverride>> loadCarOverrides() async => rows;

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  test('أرقام الصفحة من رد السيرفر الحقيقي', () {
    // نفس شكل الرد من naboo-lic (4 كانون الأول 2026).
    final s = WaMessagesHubStats.fromJson({
      'days': 30,
      'logs': {
        'debt_reminder': {'ok': 1, 'total': 1, 'failed': 0},
        'oil_change_card': {'ok': 52, 'total': 56, 'failed': 4},
        'rating_auto_reply': {'ok': 13, 'total': 13, 'failed': 0},
        'oil_change_card_pdf': {'ok': 5, 'total': 5, 'failed': 0},
        'oil_change_followup': {'ok': 17, 'total': 17, 'failed': 0},
      },
      'followup': {
        'sent': 20,
        'failed': 0,
        'queued': 2,
        'next_due': '2026-12-05T05:00:00+00:00',
        'overrides': 1,
      },
    });
    expect(s.card.total, 56);
    expect(s.card.failed, 4);
    expect(s.replies.total, 18);
    expect(s.debt.ok, 1);
    expect(s.followupQueued, 2);
    expect(s.followupNextDue, DateTime.utc(2026, 12, 5, 5).toLocal());
    expect(s.carOverrides, 1);
    expect(s.kind('غير موجود').total, 0);
  });

  test('رد فارغ لا يرمي', () {
    final s = WaMessagesHubStats.fromJson(const {});
    expect(s.days, 30);
    expect(s.card.total, 0);
    expect(s.followupNextDue, isNull);
  });

  test('صف مدة السيارة من الجدول', () {
    final c = WaCarOverride.fromRow({
      'plate_key': '12345',
      'plate_display': '12345 البصرة',
      'mode': 'custom',
      'delay_value': 3,
      'delay_unit': 'day',
    });
    expect(c.plateDisplay, '12345 البصرة');
    expect(c.choice, WaFollowupChoice.custom(const WaFollowupPeriod(3, 'day')));
    final off = WaCarOverride.fromRow({'plate_key': 'x9', 'mode': 'off'});
    expect(off.choice, WaFollowupChoice.off);
    expect(off.plateDisplay, 'x9');
  });

  Widget host(Widget child) => MaterialApp(
    home: Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  );

  testWidgets('قائمة السيارات بمدة خاصة', (t) async {
    await t.pumpWidget(
      host(
        WaCarOverridesSection(
          service: _FakeHub([
            WaCarOverride(
              plateKey: '12345',
              plateDisplay: '12345 البصرة',
              choice: WaFollowupChoice.custom(const WaFollowupPeriod(3, 'day')),
            ),
            const WaCarOverride(
              plateKey: '777',
              plateDisplay: '777 بغداد',
              choice: WaFollowupChoice.off,
            ),
          ]),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('12345 البصرة'), findsOneWidget);
    expect(find.text('بعد 3 أيام'), findsOneWidget);
    expect(find.text('بلا تذكير'), findsOneWidget);
  });

  testWidgets('لا سيارات بمدة خاصة', (t) async {
    await t.pumpWidget(host(WaCarOverridesSection(service: _FakeHub([]))));
    await t.pumpAndSettle();
    expect(find.textContaining('كل السيارات على مدة المحل'), findsOneWidget);
  });

  testWidgets('أكثر من 5 سيارات: عرض الكل', (t) async {
    await t.pumpWidget(
      host(
        WaCarOverridesSection(
          service: _FakeHub([
            for (var i = 0; i < 7; i++)
              WaCarOverride(
                plateKey: 'p$i',
                plateDisplay: 'سيارة $i',
                choice: WaFollowupChoice.custom(
                  const WaFollowupPeriod(1, 'month'),
                ),
              ),
          ]),
        ),
      ),
    );
    await t.pumpAndSettle();
    expect(find.text('سيارة 6'), findsNothing);
    await t.tap(find.text('عرض الكل (7)'));
    await t.pumpAndSettle();
    expect(find.text('سيارة 6'), findsOneWidget);
  });

  test('العدّ العربي للتذكيرات والسيارات', () {
    expect(waCountReminders(1), 'تذكير واحد');
    expect(waCountReminders(2), 'تذكيران');
    expect(waCountReminders(3), '3 تذكيرات');
    expect(waCountReminders(10), '10 تذكيرات');
    expect(waCountReminders(11), '11 تذكيراً');
    expect(waCountReminders(568), '568 تذكيراً');
    expect(waCountReminders(105), '105 تذكيرات');
    expect(waCountCars(1), 'سيارة واحدة');
    expect(waCountCars(2), 'سيارتان');
    expect(waCountCars(7), '7 سيارات');
    expect(waCountCars(25), '25 سيارة');
  });
}
