// بطاقة تعديل المادة في معاينة الاستيراد (قرار المالك 2026-12-02).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/import/fluid_import.dart';
import 'package:naboo/import/product_preview.dart';
import 'package:naboo/import/ui/import_row_edit_sheet.dart';

PreviewRow _row(ProductDraft d) => PreviewRow(
  sourceRow: 2,
  raw: const {},
  action: PreviewAction.insert,
  draft: d,
);

Future<void> _open(WidgetTester tester, PreviewRow row) async {
  await tester.binding.setSurfaceSize(const Size(500, 1600));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showImportRowEditSheet(context, row),
              child: const Text('افتح'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('افتح'));
  await tester.pumpAndSettle();
}

Finder _fieldLabeled(String label) => find.byWidgetPredicate(
  (w) => w is TextField && w.decoration?.labelText == label,
);

void main() {
  testWidgets('زيت: اللزوجة من القوالب، والكمية بعدد الجوالين تصير لترات', (
    tester,
  ) async {
    final d = ProductDraft(
      name: 'زيت كاسترول 5W-30 4 لتر',
      barcode: '8001',
      category: 'زيوت',
      sellPrice: 35000,
      qty: 10,
      unit: 'قطعة',
    );
    d.fluid = planFluid(
      name: d.name,
      category: d.category,
      unit: d.unit,
      sellPrice: 35000,
      buyPrice: 30000,
      qty: 10,
      barcode: '8001',
      sourceRow: 2,
    ).plan;
    final row = _row(d);
    await _open(tester, row);

    expect(find.text('زيت — عائلة ولزوجة'), findsOneWidget);
    await tester.tap(find.widgetWithText(ActionChip, '10W40'));
    await tester.pump();
    await tester.enterText(_fieldLabeled('الكمية'), '3');
    await tester.tap(find.byType(DropdownButtonFormField<int>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('4 لترات').last);
    await tester.pumpAndSettle();
    await tester.enterText(_fieldLabeled('الماركة'), 'كاسترول');
    await tester.tap(find.text('حفظ التعديل'));
    await tester.pumpAndSettle();

    final f = d.fluid!;
    expect(f.viscosity, '10W40');
    expect(f.liters, 12, reason: '3 جوالين × 4 لترات');
    expect(f.units.single.name, '4 لترات');
    expect(d.brand, 'كاسترول');
    expect(row.warnings, contains(PreviewWarning.editedByOwner));
  });

  testWidgets('فلتر: يُختار نوعه فيتغير تصنيفه', (tester) async {
    final d = ProductDraft(
      name: 'فلتر تويوتا',
      barcode: '',
      category: 'فلتر',
      sellPrice: 0,
    )..isFilter = true;
    final row = _row(d)..warnings.add(PreviewWarning.noPriceZero);
    await _open(tester, row);

    await tester.tap(find.widgetWithText(ChoiceChip, 'فلتر الهواء'));
    await tester.pump();
    await tester.enterText(_fieldLabeled('سعر البيع'), '7,000');
    await tester.enterText(_fieldLabeled('الكمية'), '5');
    await tester.tap(find.text('حفظ التعديل'));
    await tester.pumpAndSettle();

    expect(d.filterKind, 'air');
    expect(d.category, 'فلتر الهواء');
    expect(d.sellPrice, 7000);
    expect(d.qty, 5);
    expect(row.warnings, isNot(contains(PreviewWarning.noPriceZero)));
  });
}
