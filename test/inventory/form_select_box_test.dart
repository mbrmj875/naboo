import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/screens/inventory/stock/form_select_box.dart';

void main() {
  testWidgets('الصندوق يفتح قائمته ويختار منها', (tester) async {
    String picked = 'نقل';
    await tester.pumpWidget(MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => Padding(
              padding: const EdgeInsets.all(16),
              child: FormSelectBox(
                label: 'نوع المصروف',
                icon: Icons.sell_outlined,
                value: picked,
                options: [
                  for (final t in ['نقل', 'جمرك', 'أخرى'])
                    FormSelectOption(
                      label: t,
                      icon: Icons.sell_outlined,
                      selected: t == picked,
                      onTap: () => setState(() => picked = t),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('نقل'));
    await tester.pumpAndSettle();
    expect(find.text('جمرك'), findsOneWidget);
    await tester.tap(find.text('جمرك'));
    await tester.pumpAndSettle();
    expect(picked, 'جمرك');
  });

  testWidgets('داخل نافذة سفلية مع حقل مُركَّز', (tester) async {
    String picked = 'نقل';
    await tester.pumpWidget(MaterialApp(
      home: Directionality(
        textDirection: TextDirection.rtl,
        child: Scaffold(
          body: Builder(
            builder: (ctx) => TextButton(
              onPressed: () => showModalBottomSheet<void>(
                context: ctx,
                isScrollControlled: true,
                showDragHandle: true,
                useSafeArea: true,
                builder: (_) => StatefulBuilder(
                  builder: (context, setState) => Padding(
                    padding: EdgeInsets.only(
                        bottom: MediaQuery.viewInsetsOf(context).bottom),
                    child: SafeArea(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(
                            child: SingleChildScrollView(
                              padding: const EdgeInsets.all(16),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  const TextField(autofocus: true),
                                  FormSelectBox(
                                    label: 'نوع المصروف',
                                    icon: Icons.sell_outlined,
                                    value: picked,
                                    options: [
                                      for (final t in ['نقل', 'جمرك'])
                                        FormSelectOption(
                                          label: t,
                                          icon: Icons.sell_outlined,
                                          selected: t == picked,
                                          onTap: () =>
                                              setState(() => picked = t),
                                        ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              child: const Text('افتح'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('افتح'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('نقل'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('جمرك'), findsOneWidget);
    await tester.tap(find.text('جمرك'));
    await tester.pump(const Duration(milliseconds: 500));
    expect(picked, 'جمرك');
  });
}
