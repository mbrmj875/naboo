import 'package:naboo/models/expense.dart';
import 'package:naboo/screens/expenses/expense_form.dart';
import 'package:naboo/verticals/oil_change/widgets/oil_change_form_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';

void main() {
  setUpAll(() => initializeDateFormatting('en'));
  for (final dark in [false, true]) {
    testWidgets('صناديق النموذج تفتح وتختار (${dark ? 'داكن' : 'فاتح'})',
        (t) async {
      t.view.physicalSize = const Size(390 * 3, 844 * 3);
      t.view.devicePixelRatio = 3;
      addTearDown(t.view.reset);
      const cats = [
        ExpenseCategory(id: 1, name: 'مصاريف يومية', sortOrder: 1, kind: 'daily'),
        ExpenseCategory(id: 2, name: 'كهرباء', sortOrder: 2, kind: 'utility'),
        ExpenseCategory(id: 3, name: 'رواتب', sortOrder: 3, kind: 'salary'),
      ];
      await t.pumpWidget(MaterialApp(
        theme: dark ? ThemeData.dark() : ThemeData.light(),
        home: Builder(
          builder: (ctx) => Scaffold(
            body: Theme(
              data: OilChangeFormTheme.wrap(ctx, Theme.of(ctx)),
              child: const ExpenseForm(categories: cats),
            ),
          ),
        ),
      ));
      await t.pump(const Duration(milliseconds: 300));
      await t.tap(find.text('اختر التصنيف'));
      await t.pumpAndSettle();
      expect(find.text('كهرباء'), findsWidgets);
      await t.tap(find.text('رواتب').last);
      await t.pumpAndSettle();
      expect(find.text('نوع الدفعة'), findsOneWidget);
      await t.tap(find.text('الصندوق'));
      await t.pumpAndSettle();
      await t.tap(find.text('على مورد').last);
      await t.pumpAndSettle();
      expect(find.text('اختر المورد'), findsOneWidget);
      await t.tap(find.text('مدفوع'));
      await t.pumpAndSettle();
      await t.tap(find.text('مستحق (لم يُدفع)').last);
      await t.pumpAndSettle();
      expect(find.text('من أين دُفع؟'), findsNothing);
      expect(t.takeException(), isNull);
    });
  }
}
