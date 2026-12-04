import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/verticals/oil_change/services/wa_messages_hub_service.dart';
import 'package:naboo/verticals/oil_change/widgets/wa_kind_messages_section.dart';

WaKindMessageRow _row(String status, {String customer = '', String error = '', int min = 0}) =>
    WaKindMessageRow.fromMap({
      'created_at': DateTime.utc(2026, 12, 3, 9, min).toIso8601String(),
      'status': status,
      'to_phone': '9647701234567',
      'template_key': 'debt_reminder',
      'error': error,
      'card_payload': {if (customer.isNotEmpty) 'customer': customer, 'amount': '25,000'},
    });

void main() {
  test('حالة كل رسالة كما في صفحة رسائل واتساب', () {
    expect(_row('delivered').ok, isTrue);
    expect(_row('read').statusLabelAr, 'قرأها');
    expect(_row('sent').ok, isTrue);
    expect(_row('rejected').failed, isTrue);
    expect(_row('failed').statusLabelAr, 'لم تصل');
    expect(_row('queued').statusLabelAr, 'قيد الإرسال');
    expect(_row('delivered').who, '+9647701234567');
    expect(
      WaKindMessageRow.fromMap({'status': 'sent', 'to_phone': '07884289711'}).who,
      '07884289711',
    );
    expect(_row('delivered', customer: 'علي').who, 'علي');
    expect(_row('delivered', customer: 'علي').detail, 'الدين 25,000 · +9647701234567');
  });

  test('التذكير بعد الغيار يأخذ أرقامه من الجدولة كالصفحة', () {
    const s = WaMessagesHubStats(followupSent: 20, followupFailed: 2);
    final st = WaMessageKind.followup.statsFrom(s);
    expect([st.total, st.ok, st.failed], [22, 20, 2]);
  });

  testWidgets('الجزء يعرض الأرقام وأول 5 رسائل وزر عرض الكل', (tester) async {
    final rows = [
      _row('failed', customer: 'حسن', error: 'invalid_phone'),
      for (var i = 0; i < 6; i++) _row('delivered', customer: 'زبون $i', min: i),
    ];
    await tester.pumpWidget(MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          body: SingleChildScrollView(
            child: WaKindMessagesSection(
              kind: WaMessageKind.debt,
              loader: () async => (
                stats: const WaMessageKindStats(total: 7, ok: 6, failed: 1),
                rows: rows,
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('رسائل هذا القسم'), findsOneWidget);
    expect(find.text('آخر 30 يوماً: وصلت 6 من 7 · لم تصل 1'), findsOneWidget);
    expect(find.text('حسن'), findsOneWidget);
    expect(find.text('زبون 5'), findsNothing);
    await tester.tap(find.text('عرض الكل (7) · منها 1 لم تصل'));
    await tester.pumpAndSettle();
    expect(find.text('زبون 5'), findsOneWidget);
  });
}
