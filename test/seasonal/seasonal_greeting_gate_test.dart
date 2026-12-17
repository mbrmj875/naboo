import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/providers/open_ops_registry.dart';
import 'package:naboo/services/seasonal/seasonal_icon_rules.dart';
import 'package:naboo/services/seasonal/seasonal_icon_service.dart';
import 'package:naboo/widgets/seasonal/seasonal_greeting_dialog.dart';
import 'package:naboo/widgets/seasonal/seasonal_greeting_gate.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

DateTime bg(String s) => DateTime.parse('$s+03:00');

const _check = Duration(seconds: 3);

Widget _app(SeasonalIconService s, OpenOpsRegistry ops,
    {GlobalKey<NavigatorState>? navKey}) {
  return ChangeNotifierProvider.value(
    value: ops,
    child: MaterialApp(
      navigatorKey: navKey,
      home: SeasonalGreetingGate(
        service: s,
        checkEvery: _check,
        child: const Scaffold(body: Text('الرئيسية')),
      ),
    ),
  );
}

Future<SeasonalIconService> _ramadan(WidgetTester tester,
    {String changedAt = '2027-02-08T16:00:00Z'}) async {
  final s = SeasonalIconService.forTest(clock: () => bg('2027-02-20T10:00:00'));
  await tester.runAsync(() => s.applyRemote({
        'ramadan': {'on': true, 'changed_at': changedAt},
        'greetings': {
          'ramadan': {'title': 'رمضان مبارك من نابو', 'body': 'نص المالك'},
        },
      }));
  return s;
}

/// المؤقتات والتفضيلات معاً: خطوات صغيرة مع تفريغ المهام.
Future<void> _wait(WidgetTester tester, Duration d) async {
  for (var i = 0; i < d.inSeconds + 1; i++) {
    await tester.pump(const Duration(seconds: 1));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
  await tester.pump();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('pendingGreeting (service)', () {
    test('once per season; a new season greets again', () async {
      final s = SeasonalIconService.forTest(clock: () => bg('2027-02-20T10:00:00'));
      await s.applyRemote({
        'ramadan': {'on': true, 'changed_at': '2027-02-08T16:00:00Z'},
      });
      expect(await s.pendingGreeting(), SeasonalOccasion.ramadan);
      await s.markGreeted(SeasonalOccasion.ramadan);
      expect(await s.pendingGreeting(), isNull);
      // رمضان السنة القادمة
      await s.applyRemote({
        'ramadan': {'on': true, 'changed_at': '2028-01-28T16:00:00Z'},
      });
      expect(await s.pendingGreeting(), SeasonalOccasion.ramadan);
      await s.dispose();
    });

    test('original icon or ended occasion → no greeting', () async {
      final s = SeasonalIconService.forTest(clock: () => bg('2027-06-01T10:00:00'));
      await s.applyRemote({
        'eid_fitr': {'until': '2027-03-14T00:00:00+03:00'},
      });
      expect(await s.pendingGreeting(), isNull);
      await s.dispose();
    });

    test('kill → no greeting', () async {
      final s = SeasonalIconService.forTest(clock: () => bg('2027-02-20T10:00:00'));
      await s.applyRemote({
        'kill': true,
        'ramadan': {'on': true},
      });
      expect(await s.pendingGreeting(), isNull);
      await s.dispose();
    });

    test('new year season spans the year end', () {
      final c = SeasonalConfig.fallback;
      expect(seasonIdFor(SeasonalOccasion.newYear, c, bg('2027-12-28T10:00:00')),
          'new_year:2027');
      expect(seasonIdFor(SeasonalOccasion.newYear, c, bg('2028-01-03T10:00:00')),
          'new_year:2027');
    });
  });

  group('gate on the home screen', () {
    testWidgets('shows once with the owner text, then never again',
        (tester) async {
      final s = await _ramadan(tester);
      await tester.pumpWidget(_app(s, OpenOpsRegistry()));
      await _wait(tester, _check);
      expect(find.byType(SeasonalGreetingDialog), findsOneWidget);
      expect(find.text('رمضان مبارك من نابو'), findsOneWidget);
      await tester.tap(find.text('شكراً'));
      await tester.pumpAndSettle();
      expect(find.byType(SeasonalGreetingDialog), findsNothing);
      // إعادة فتح التطبيق: لا تظهر مرة ثانية
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(_app(s, OpenOpsRegistry()));
      await _wait(tester, _check * 2);
      expect(find.byType(SeasonalGreetingDialog), findsNothing);
      await s.dispose();
    });

    testWidgets('waits while another screen is open, shows after going back',
        (tester) async {
      final s = await _ramadan(tester);
      final nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(_app(s, OpenOpsRegistry(), navKey: nav));
      unawaited(nav.currentState!.push(MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('شاشة البيع')),
      )));
      await tester.pumpAndSettle();
      await _wait(tester, _check * 2);
      expect(find.byType(SeasonalGreetingDialog), findsNothing);
      nav.currentState!.pop();
      await tester.pumpAndSettle();
      await _wait(tester, _check);
      expect(find.byType(SeasonalGreetingDialog), findsOneWidget);
      await s.dispose();
    });

    testWidgets('waits during an unsaved sale', (tester) async {
      final s = await _ramadan(tester);
      final ops = OpenOpsRegistry()..setHasUnsavedSale(true);
      await tester.pumpWidget(_app(s, ops));
      await _wait(tester, _check * 2);
      expect(find.byType(SeasonalGreetingDialog), findsNothing);
      ops.setHasUnsavedSale(false);
      await _wait(tester, _check);
      expect(find.byType(SeasonalGreetingDialog), findsOneWidget);
      await s.dispose();
    });

    testWidgets('ordinary day: nothing', (tester) async {
      final s = SeasonalIconService.forTest(clock: () => bg('2027-06-01T10:00:00'));
      await tester.runAsync(() => s.applyRemote({}));
      await tester.pumpWidget(_app(s, OpenOpsRegistry()));
      await _wait(tester, _check * 2);
      expect(find.byType(SeasonalGreetingDialog), findsNothing);
      await s.dispose();
    });
  });
}
