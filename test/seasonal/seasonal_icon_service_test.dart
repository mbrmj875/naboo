import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/services/app_remote_config_service.dart';
import 'package:naboo/services/seasonal/seasonal_icon_rules.dart';
import 'package:naboo/services/seasonal/seasonal_icon_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

DateTime bg(String s) => DateTime.parse('$s+03:00');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('server config is applied and saved for offline restarts', () async {
    final now = bg('2027-02-20T10:00:00');
    final s = SeasonalIconService.forTest(clock: () => now);
    await s.applyRemote({
      'ramadan': {'on': true},
    });
    expect(s.active.value, SeasonalOccasion.ramadan);
    final prefs = await SharedPreferences.getInstance();
    final saved = jsonDecode(prefs.getString(SeasonalIconService.prefKey)!)
        as Map<String, dynamic>;
    expect((saved['ramadan'] as Map)['on'], isTrue);
    await s.dispose();
  });

  test('failed fetch (null) keeps the last decision', () async {
    final s = SeasonalIconService.forTest(clock: () => bg('2027-02-20T10:00:00'));
    await s.applyRemote({
      'ramadan': {'on': true},
    });
    await s.applyRemote(null);
    expect(s.active.value, SeasonalOccasion.ramadan);
    await s.dispose();
  });

  test('the fallback config (fetch failed) carries no seasonal data', () {
    expect(AppRemoteConfigData.fallback.seasonalRaw, isNull);
    expect(AppRemoteConfigData.fromJson({}).seasonalRaw, isEmpty);
    expect(
      AppRemoteConfigData.fromJson({
        'seasonal': {'kill': true},
      }).seasonalRaw?['kill'],
      isTrue,
    );
  });

  testWidgets('timer flips eid → original at the exact end', (tester) async {
    var now = bg('2027-03-13T23:59:00');
    final s = SeasonalIconService.forTest(clock: () => now);
    // داخل منطقة الوقت المزيّف حتى يُختبر المؤقت الحقيقي للخدمة.
    s.applyRemote({
      'eid_fitr': {'until': '2027-03-14T00:00:00+03:00'},
    }).ignore();
    await tester.pump();
    expect(s.active.value, SeasonalOccasion.eidFitr);
    now = bg('2027-03-14T00:00:01');
    await tester.pump(const Duration(minutes: 1, seconds: 1));
    expect(s.active.value, SeasonalOccasion.original);
    await s.dispose();
  });

  testWidgets('timer starts new year at 25/12 midnight Baghdad', (tester) async {
    var now = bg('2027-12-24T23:30:00');
    final s = SeasonalIconService.forTest(clock: () => now);
    s.applyRemote({}).ignore();
    await tester.pump();
    expect(s.active.value, SeasonalOccasion.original);
    now = bg('2027-12-25T00:00:01');
    await tester.pump(const Duration(minutes: 30, seconds: 1));
    expect(s.active.value, SeasonalOccasion.newYear);
    await s.dispose();
  });

  testWidgets('broadcast triggers one server read after a short random wait',
      (tester) async {
    var reads = 0;
    final s = SeasonalIconService.forTest(
      clock: () => bg('2027-02-20T10:00:00'),
      refreshRemote: () async => reads++,
    );
    s.onBroadcast();
    s.onBroadcast(); // ضغطتان سريعتان = قراءة واحدة
    expect(reads, 0);
    await tester.pump(const Duration(
        milliseconds: SeasonalIconService.broadcastJitterMaxMs + 10));
    expect(reads, 1);
    await s.dispose();
  });
}
