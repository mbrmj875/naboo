// خطة «افتح أي ملف»: الشاشة تقرأ الملف الواصل وتعرض ما فيه ووجهته.
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/import/incoming/incoming_import_file.dart';
import 'package:naboo/import/ui/any_file_import_screen.dart';

void main() {
  testWidgets('ملف فيه مواد وملاحظات: الأولى لها زر، والثانية «لا تفيد»', (
    tester,
  ) async {
    const html =
        '<table><tr><th>اسم المادة</th><th>الباركود</th><th>سعر البيع</th></tr>'
        '<tr><td>زيت موبيل</td><td>6281001</td><td>32000</td></tr></table>'
        '<table><tr><th>التاريخ</th><th>الملاحظة</th></tr>'
        '<tr><td>2026-11-01</td><td>تنظيف المحل</td></tr></table>';
    await tester.binding.setSurfaceSize(const Size(900, 1600));
    await tester.pumpWidget(
      MaterialApp(
        home: AnyFileImportScreen(
          initialFile: ImportIncomingFile(
            Uint8List.fromList(utf8.encode(html)),
            'تصدير.xls',
          ),
        ),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pumpAndSettle();
    expect(find.text('ماذا في الملف'), findsOneWidget);
    expect(find.text('أوراق لا تفيد نابو'), findsOneWidget);
    expect(
      find.textContaining('راجعها وأدخلها في المواد والمخزون'),
      findsOneWidget,
    );
    expect(find.textContaining('عرفنا: '), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
