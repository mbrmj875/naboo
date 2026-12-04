import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/verticals/oil_change/services/wa_followup_period.dart';
import 'package:naboo/verticals/oil_change/widgets/wa_reminder_line.dart';

void main() {
  final info = WaFollowupCardInfo(
    enabled: true,
    rule: const WaFollowupPeriod(3, 'month'),
    ruleDue: DateTime(2027, 3, 4, 8),
  );

  Widget host(Widget child) => MaterialApp(
    home: Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(body: child),
    ),
  );

  testWidgets('السطر يعرض مدة المحل وتاريخها', (t) async {
    await t.pumpWidget(
      host(
        WaReminderLine(info: info, loading: false, pick: null, onTap: () {}),
      ),
    );
    expect(find.text('التذكير: بعد 3 أشهر (مدة المحل)'), findsOneWidget);
    expect(find.textContaining('يصله الخميس 4 آذار 2027'), findsOneWidget);
  });

  testWidgets('مدة محفوظة للسيارة تظهر من أول فتح', (t) async {
    final saved = WaFollowupCardInfo(
      enabled: true,
      rule: const WaFollowupPeriod(3, 'month'),
      saved: WaFollowupChoice.custom(const WaFollowupPeriod(10, 'day')),
      savedDue: DateTime(2026, 12, 14, 8),
    );
    await t.pumpWidget(
      host(
        WaReminderLine(info: saved, loading: false, pick: null, onTap: () {}),
      ),
    );
    expect(find.text('التذكير: بعد 10 أيام (لهذه السيارة)'), findsOneWidget);
  });

  testWidgets('طلب الزبون الإيقاف: لا يُفتح السطر', (t) async {
    var tapped = false;
    await t.pumpWidget(
      host(
        WaReminderLine(
          info: const WaFollowupCardInfo(enabled: true, optedOut: true),
          loading: false,
          pick: null,
          onTap: () => tapped = true,
        ),
      ),
    );
    expect(find.text('طلب الزبون إيقاف التذكير'), findsOneWidget);
    await t.tap(find.byKey(const Key('wa-reminder-line')));
    expect(tapped, isFalse);
  });

  testWidgets('التذكير غير مفعّل في المحل', (t) async {
    await t.pumpWidget(
      host(
        WaReminderLine(
          info: const WaFollowupCardInfo(enabled: false),
          loading: false,
          pick: null,
          onTap: () {},
        ),
      ),
    );
    expect(find.text('التذكير غير مفعّل في المحل'), findsOneWidget);
  });

  Future<WaReminderPick?> openSheet(
    WidgetTester t,
    List<WaFollowupPeriod> asked, {
    WaFollowupChoice current = WaFollowupChoice.shopDefault,
  }) async {
    WaReminderPick? result;
    var closed = false;
    await t.pumpWidget(
      host(
        Builder(
          builder: (ctx) => TextButton(
            onPressed: () async {
              result = await showModalBottomSheet<WaReminderPick>(
                context: ctx,
                isScrollControlled: true,
                builder: (_) => WaReminderPeriodSheet(
                  info: info,
                  current: current,
                  plateLabel: '12345 البصرة',
                  preview: (p) async {
                    asked.add(p);
                    return DateTime(2027, 2, 4, 8);
                  },
                ),
              );
              closed = true;
            },
            child: const Text('افتح'),
          ),
        ),
      ),
    );
    await t.tap(find.text('افتح'));
    await t.pumpAndSettle();
    addTearDown(() => expect(closed || result == null, isTrue));
    return null;
  }

  testWidgets('اختيار شهرين يعرض التاريخ من السيرفر ويعيده', (t) async {
    final asked = <WaFollowupPeriod>[];
    WaReminderPick? got;
    await t.pumpWidget(
      host(
        Builder(
          builder: (ctx) => TextButton(
            onPressed: () async {
              got = await showModalBottomSheet<WaReminderPick>(
                context: ctx,
                isScrollControlled: true,
                builder: (_) => WaReminderPeriodSheet(
                  info: info,
                  current: WaFollowupChoice.shopDefault,
                  preview: (p) async {
                    asked.add(p);
                    return DateTime(2027, 2, 4, 8);
                  },
                ),
              );
            },
            child: const Text('افتح'),
          ),
        ),
      ),
    );
    await t.tap(find.text('افتح'));
    await t.pumpAndSettle();
    expect(find.textContaining('يصله يوم الخميس 4 آذار 2027'), findsOneWidget);

    await t.tap(find.byKey(const Key('wa-period-2-month')));
    await t.pumpAndSettle();
    expect(asked, [const WaFollowupPeriod(2, 'month')]);
    expect(find.textContaining('يصله يوم الخميس 4 شباط 2027'), findsOneWidget);

    await t.tap(find.byKey(const Key('wa-period-save')));
    await t.pumpAndSettle();
    expect(
      got!.choice,
      WaFollowupChoice.custom(const WaFollowupPeriod(2, 'month')),
    );
    expect(got!.due, DateTime(2027, 2, 4, 8));
  });

  testWidgets('مدة أخرى خارج الحد تعطّل الاعتماد', (t) async {
    await openSheet(t, []);
    await t.tap(find.byKey(const Key('wa-period-other')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('wa-period-number')), '30');
    await t.tap(find.text('شهر').last);
    await t.pump(const Duration(milliseconds: 400));
    await t.pumpAndSettle();
    expect(find.text('الحد: 24 شهر'), findsOneWidget);
    final btn = t.widget<FilledButton>(find.byKey(const Key('wa-period-save')));
    expect(btn.onPressed, isNull);
  });

  testWidgets('مدة أخرى: 10 أيام تُحسب من السيرفر', (t) async {
    final asked = <WaFollowupPeriod>[];
    await openSheet(t, asked);
    await t.tap(find.byKey(const Key('wa-period-other')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('wa-period-number')), '10');
    await t.pump(const Duration(milliseconds: 400));
    await t.pumpAndSettle();
    expect(asked.last, const WaFollowupPeriod(10, 'day'));
    final btn = t.widget<FilledButton>(find.byKey(const Key('wa-period-save')));
    expect(btn.onPressed, isNotNull);
  });

  testWidgets('«بلا تذكير لهذا الزبون»', (t) async {
    await openSheet(t, []);
    await t.tap(find.byKey(const Key('wa-period-off')));
    await t.pumpAndSettle();
    expect(
      find.text('لن يصل هذا الزبون تذكير عن هذه السيارة.'),
      findsOneWidget,
    );
  });
}
