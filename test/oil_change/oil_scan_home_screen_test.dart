import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/providers/global_barcode_route_bridge.dart';
import 'package:naboo/screens/home_screen.dart';
import 'package:naboo/verticals/oil_change/home/oil_change_home_dashboard.dart';
import 'package:provider/provider.dart';

import 'helpers/oil_change_test_harness.dart';
import 'helpers/oil_employee_home_harness.dart';

/// مسح القارئ على رئيسية موظف الدهن الحقيقية (HomeScreen، فالغلاف الزيتي
/// مطفأ): خارج البطاقة → البيع المباشر، على البطاقة → البطاقة.

const _barcode = '6290000777001';
const _name = 'زيت فحص القارئ';

List<String?> _appBarTitles(WidgetTester tester) => tester
    .widgetList<AppBar>(find.byType(AppBar))
    .map((bar) => bar.title)
    .map((title) => title is Text ? title.data : null)
    .toList();

Future<void> _seedProduct() async {
  final h = OilChangeTestHarness.instance;
  final id = await seedLowStockOilProduct(h.dbHelper, name: _name, qty: 20);
  final db = await h.database;
  await db.update(
    'products',
    {'barcode': _barcode},
    where: 'id = ?',
    whereArgs: [id],
  );
}

Future<void> _scan(WidgetTester tester, String code) async {
  final ctx = tester.element(find.byType(HomeScreen));
  await ctx.read<GlobalBarcodeRouteBridge>().dispatch(code);
  for (var i = 0; i < 8; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 150));
    await tester.pump();
  }
}

Future<void> _tearDown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await Future<void>.delayed(const Duration(milliseconds: 500));
}

void main() {
  setUpEmployeeHomeEnvironment();

  testWidgets('خارج البطاقة: المنتج يفتح البيع المباشر ويُضاف لسلته', (
    tester,
  ) async {
    await _seedProduct();
    await pumpEmployeeHome(tester, const HomeScreen());

    await _scan(tester, _barcode);

    final titles = _appBarTitles(tester);
    expect(titles, contains('بيع مباشر'));
    expect(titles, isNot(contains('بطاقة غيار زيت جديدة')));
    expect(find.textContaining(_name), findsWidgets);
    await _tearDown(tester);
  });

  testWidgets('على البطاقة: المنتج يُضاف للبطاقة ولا يُفتح البيع المباشر', (
    tester,
  ) async {
    await _seedProduct();
    await pumpEmployeeHome(tester, const HomeScreen());
    final button = find.descendant(
      of: find.byType(OilChangeHomeDashboard),
      matching: find.textContaining('غيار زيت جديد'),
    );
    await tester.ensureVisible(button.first);
    await tester.pump();
    await tester.tap(button.first, warnIfMissed: false);
    for (var i = 0; i < 10; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await tester.pump();
    }
    expect(_appBarTitles(tester), contains('بطاقة غيار زيت جديدة'));

    await _scan(tester, _barcode);

    final titles = _appBarTitles(tester);
    expect(titles, contains('بطاقة غيار زيت جديدة'));
    expect(titles, isNot(contains('بيع مباشر')));
    expect(find.textContaining(_name), findsWidgets);
    await _tearDown(tester);
  });
}
