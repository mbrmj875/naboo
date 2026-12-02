// خطة الاستيراد، المرحلة 1: شاشة المعالج من اللصق حتى المعاينة، وملف المرفوض.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/import/column_mapper.dart';
import 'package:naboo/import/committer.dart';
import 'package:naboo/import/product_preview.dart';
import 'package:naboo/import/raw_table.dart';
import 'package:naboo/import/ui/product_import_wizard_screen.dart';
import 'package:naboo/import/ui/rejected_rows_csv.dart';
import 'package:naboo/services/database_helper.dart';
import 'package:naboo/services/tenant_context.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../oil_change/helpers/oil_change_test_harness.dart';

void main() {
  setUpAll(() async {
    initOilChangeTestEnvironment();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'http://127.0.0.1:9',
      anonKey: 'offline-test',
      authOptions: const FlutterAuthClientOptions(
        localStorage: EmptyLocalStorage(),
        autoRefreshToken: false,
      ),
    );
  });

  late OilChangeTestHarness h;
  late int tenantId;

  setUp(() async {
    TenantContext.instance.set('import-wizard-test');
    addTearDown(TenantContext.instance.clear);
    h = OilChangeTestHarness.instance;
    await h.reset();
    await h.configureHybrid();
    await DatabaseHelper().runStartupCriticalMigrations();
    tenantId = await h.tenantId();
  });

  test(
    'ملف المرفوض: BOM ورقم السطر والسبب والقيم الأصلية، مع فشل الحفظ',
    () async {
      final t = RawTable.fromGrid('ورقة', [
        ['اسم المادة', 'سعر البيع', 'ملاحظة'],
        ['زيت 5W30', '15000', 'جيد'],
        ['', '2000', 'بلا اسم'],
        ['فلتر, هواء', 'مجاني', 'فيه "فاصلة"'],
        ['شمعة', '3000', ''],
      ]);
      final p = await ProductPreviewBuilder.build(
        db: await h.database,
        table: t,
        mapping: ColumnMapper.suggest(t),
        tenantId: tenantId,
      );
      final failures = [const ImportCommitFailure(5, 'شمعة', 'سبب تجريبي')];
      final bytes = rejectedRowsCsv(p, failures: failures);
      expect(bytes.take(3), [0xEF, 0xBB, 0xBF]);
      final lines = const LineSplitter().convert(utf8.decode(bytes.sublist(3)));
      expect(lines.first, 'رقم السطر,السبب,اسم المادة,سعر البيع,ملاحظة');
      // السعر غير المقروء لا يُرفض بعد الآن: يدخل بسعر صفر مع سبب.
      expect(lines, hasLength(3));
      expect(lines[1], '3,بلا اسم,,2000,بلا اسم');
      expect(lines[2], '5,سبب تجريبي,شمعة,3000,');
      expect(rejectedRowsCount(p, failures: failures), 2);
      expect(p.rows[2].warnings, contains(PreviewWarning.noPriceZero));
    },
  );

  testWidgets('المعالج: لصق ← ربط الأعمدة ← معاينة بالأرقام الصحيحة', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(420, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      const MaterialApp(home: ProductImportWizardScreen()),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 300)),
    );
    await tester.pump();

    expect(find.text('من أين تأتي المواد؟'), findsOneWidget);
    expect(find.text('لا يوجد استيراد سابق على هذا الجهاز.'), findsOneWidget);
    // حساب زيوت: لا تظهر القاعدة المضمّنة للسوبرماركت.
    expect(find.text('Market POS والقاعدة المضمّنة'), findsNothing);

    await tester.tap(find.text('لصق جدول من Excel'));
    await tester.pump();
    await tester.enterText(
      find.byType(TextField),
      'اسم المادة\tالباركود\tسعر البيع\tالكمية\n'
      'زيت كاسترول 5W30\t6281001\t15,000\t12\n'
      'فلتر زيت\t6281002\t4000\t30\n'
      'بلا سعر\t6281003\t\t1\n'
      'المجموع\t\t19000\t43\n',
    );
    await tester.tap(find.text('متابعة'));
    for (
      var i = 0;
      i < 10 && find.text('ربط الأعمدة').evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();
    }
    expect(find.text('ربط الأعمدة'), findsOneWidget);
    expect(find.textContaining('4 سطر'), findsOneWidget);
    expect(find.text('مثال: زيت كاسترول 5W30'), findsOneWidget);

    await tester.tap(find.text('معاينة قبل الحفظ'));
    for (
      var i = 0;
      i < 10 && find.text('المواد الموجودة في المحل').evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();
    }
    expect(find.text('المواد الموجودة في المحل'), findsOneWidget);
    // «بلا سعر» تدخل بسعر صفر مع سبب؛ يُرفض سطر المجموع وحده.
    expect(find.text('جديدة 3'), findsOneWidget);
    expect(find.text('مرفوض 1'), findsOneWidget);
    expect(find.text('حفظ: 3 جديدة · 0 تحديث'), findsOneWidget);
    expect(find.textContaining('بيع 15,000'), findsOneWidget);

    await tester.tap(find.text('مرفوض 1'));
    await tester.pump();
    expect(find.textContaining('سطر مجموع'), findsOneWidget);
    expect(find.text('مشاركة المرفوض كملف لتصحيحه'), findsOneWidget);

    // استبعاد مادة يُنقص زر الحفظ.
    await tester.tap(find.text('جديدة 3'));
    await tester.pump();
    await tester.tap(find.byTooltip('استبعادها').first);
    await tester.pump();
    expect(find.text('حفظ: 2 جديدة · 0 تحديث'), findsOneWidget);

    // تغيير السياسة يعيد المعاينة، ويبقى الاستبعاد كما اختاره.
    await tester.tap(find.text('تُضاف'));
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pump();
    }
    expect(find.text('حفظ: 2 جديدة · 0 تحديث'), findsOneWidget);

    // لم يُكتب شيء في القاعدة قبل الحفظ.
    final n = await tester.runAsync(() async {
      final db = await h.database;
      final r = await db.rawQuery(
        "SELECT COUNT(*) c FROM products WHERE name LIKE 'زيت كاسترول%'",
      );
      return (r.first['c'] as num).toInt();
    });
    expect(n, 0);
  });
}
