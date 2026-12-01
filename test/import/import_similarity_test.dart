// خطة الاستيراد، المرحلة 2: المكرر بالتشابه، التصنيف المقترح، العبوة من الاسم،
// ومطابقة كتالوج الزيوت (اللزوجة والحجم).
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/import/column_mapper.dart';
import 'package:naboo/import/committer.dart';
import 'package:naboo/import/product_preview.dart';
import 'package:naboo/import/product_similarity.dart';
import 'package:naboo/import/raw_table.dart';
import 'package:naboo/services/database_helper.dart';
import 'package:naboo/services/tenant_context.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../oil_change/helpers/oil_change_test_harness.dart';

void main() {
  group('بلا قاعدة', () {
    final idx = ProductSimilarityIndex<String>([
      SimilarCandidate('a', 'زيت توتال كوارتز 5W-30 4 لتر', 1),
      SimilarCandidate('b', 'زيت توتال كوارتز 5W-30 1 لتر', 1),
      SimilarCandidate('c', 'زيت موبيل سوبر 10W-40 4 لتر', 1),
      SimilarCandidate('d', 'فلتر زيت تويوتا كامري', 2),
      SimilarCandidate('e', 'فلتر زيت تويوتا كورولا', 2),
      SimilarCandidate('f', 'بيبسي علب', 3),
    ]);

    test('الاسم نفسه بكتابة أخرى يُقترح للدمج', () {
      expect(idx.mergeCandidate('توتال كوارتز 4 لتر 5w30'), 'a');
      expect(
        idx.mergeCandidate('كوارتز ٤ لتر'),
        isNull,
        reason: 'نصف الاسم لا يكفي',
      );
    });

    test('لزوجة أو حجم مختلف ليس الصنف نفسه', () {
      expect(idx.mergeCandidate('زيت توتال كوارتز 10W-40 4 لتر'), isNull);
      expect(idx.mergeCandidate('زيت توتال كوارتز 5W-30 5 لتر'), isNull);
      expect(idx.mergeCandidate('زيت توتال كوارتز 5W-30 1 لتر'), 'b');
    });

    test('كلمة زائدة نادرة صنف آخر، والشائعة لا تفرّق', () {
      final i = ProductSimilarityIndex<String>([
        SimilarCandidate('k', 'فلتر زيت تويوتا كامري', 2),
        SimilarCandidate('c', 'فلتر زيت تويوتا كورولا', 2),
      ]);
      // اختبار المحاكي 2026-12-01: «هايبرد» ليست في المحل، فهي صنف آخر.
      expect(i.mergeCandidate('فلتر تويوتا كامري هايبرد'), isNull);
      expect(i.mergeCandidate('فلتر تويوتا كامري'), 'k');
      final w = ProductSimilarityIndex<String>([
        SimilarCandidate('k', 'فلتر تويوتا كامري 2015', 2),
        SimilarCandidate('c', 'فلتر تويوتا كورولا', 2),
      ]);
      // كلمة زائدة غير موجودة في المحل («اصلي») تمنع الدمج أيضاً.
      expect(w.mergeCandidate('فلتر اصلي تويوتا كامري 2015'), isNull);
      // المادة في المحل هي الأطول بكلمة لا تتكرر: ليست هي.
      final j = ProductSimilarityIndex<String>([
        SimilarCandidate('h', 'فلتر تويوتا كامري هايبرد', 2),
        SimilarCandidate('c', 'فلتر تويوتا كورولا', 2),
      ]);
      expect(j.mergeCandidate('فلتر تويوتا كامري'), isNull);
    });

    test('المستثنى لا يُقترح', () {
      expect(
        idx.mergeCandidate('توتال كوارتز 4 لتر 5w30', exclude: (x) => x == 'a'),
        isNull,
      );
    });

    test('التصنيف من المواد المشابهة فقط، وعند الاتفاق', () {
      expect(idx.suggestCategory('فلتر زيت تويوتا هايلكس'), 2);
      expect(idx.suggestCategory('زيت كاسترول 5W-30 4 لتر'), 1);
      expect(idx.suggestCategory('شاحن موبايل'), isNull);
    });

    test('العبوة من الاسم بكلمة عبوة صريحة فقط', () {
      final a = packFromName('بيبسي علب كارتون 24');
      expect(a?.pack.unitName, 'كارتون');
      expect(a?.pack.factor, 24);
      expect(a?.name, 'بيبسي علب');
      expect(packFromName('مناديل فاين (١٢ حبة)')?.pack.factor, 12);
      expect(packFromName('ماء نستله × 12')?.pack.factor, 12);
      expect(packFromName('زيت توتال 4 لتر'), isNull);
      expect(packFromName('فلتر 90915'), isNull);
      expect(
        packFromName('كارتون 24'),
        isNull,
        reason: 'لا اسم بعد حذف العبوة',
      );
    });
  });

  group('في المعاينة', () {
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
      TenantContext.instance.set('import-similarity-test');
      addTearDown(TenantContext.instance.clear);
      h = OilChangeTestHarness.instance;
      await h.reset();
      await h.configureHybrid();
      await DatabaseHelper().runStartupCriticalMigrations();
      tenantId = await h.tenantId();
    });

    RawTable sheet(List<List<String?>> rows) => RawTable.fromGrid('ورقة', [
      ['اسم المادة', 'الباركود', 'سعر البيع', 'الكمية', 'القسم'],
      ...rows,
    ]);

    Future<ImportPreview> preview(RawTable t) async =>
        ProductPreviewBuilder.build(
          db: await h.database,
          table: t,
          mapping: ColumnMapper.suggest(t),
          tenantId: tenantId,
        );

    test('مشابهة تُعرض للدمج، والتصنيف يُقترح، والعبوة من الاسم', () async {
      await ProductImportCommitter().commit(
        await preview(
          sheet([
            ['زيت توتال كوارتز 5W-30 4 لتر', null, '32000', '5', 'زيوت محرك'],
            ['زيت شل هيلكس 5W-40 4 لتر', null, '30000', '5', 'زيوت محرك'],
          ]),
        ),
        tenantId: tenantId,
        fileName: 'seed.xlsx',
      );

      final p = await preview(
        sheet([
          ['توتال كوارتز 4 لتر 5w30', null, '33000', '2', null],
          ['زيت شل هيلكس 10W-40 4 لتر', null, '28000', '2', null],
          ['بيبسي كارتون 24', null, '9000', '1', null],
        ]),
      );
      final total = p.rows[0];
      expect(
        total.action,
        PreviewAction.insert,
        reason: 'الافتراضي مادة جديدة',
      );
      expect(total.altExisting?.name, 'زيت توتال كوارتز 5W-30 4 لتر');
      expect(total.warnings, contains(PreviewWarning.similarName));
      expect(total.draft!.category, 'زيوت محرك');
      expect(total.draft!.categorySuggested, isTrue);

      // الدمج: يصير تحديثاً، والتصنيف المقترح لا يغيّر المادة الموجودة.
      ProductPreviewBuilder.chooseMerge(p, total, merge: true);
      expect(total.action, PreviewAction.update);
      expect(total.changes.containsKey('category'), isFalse);
      expect(total.draft!.categorySuggested, isFalse);

      final shell = p.rows[1];
      expect(shell.altExisting, isNull, reason: 'لزوجة أخرى');
      expect(shell.draft!.category, 'زيوت محرك', reason: 'عائلة واحدة');

      final pepsi = p.rows[2];
      expect(pepsi.draft!.pack?.factor, 24);
      expect(pepsi.warnings, contains(PreviewWarning.packFromName));
      expect(pepsi.draft!.category, isEmpty, reason: 'لا مواد مشابهة');
    });

    test('اختيار الدمج يُتذكَّر في الاستيراد التالي، و«جديدة» تمحوه', () async {
      await ProductImportCommitter().commit(
        await preview(
          sheet([
            ['زيت توتال كوارتز 5W-30 4 لتر', null, '32000', '5', 'زيوت محرك'],
          ]),
        ),
        tenantId: tenantId,
        fileName: 'seed.xlsx',
      );
      final row = ['توتال كوارتز 4 لتر 5w30', null, '33000', '2', null];

      // الأول: يختار صاحب المحل الدمج.
      final p1 = await preview(sheet([row]));
      expect(p1.rows.single.action, PreviewAction.insert);
      ProductPreviewBuilder.chooseMerge(p1, p1.rows.single, merge: true);
      await ProductImportCommitter().commit(
        p1,
        tenantId: tenantId,
        fileName: 'a.xlsx',
      );

      // الثاني: الدمج جاهز، والخيار باقٍ.
      final p2 = await preview(sheet([row]));
      final r2 = p2.rows.single;
      expect(r2.action, isNot(PreviewAction.insert));
      expect(r2.existing?.name, 'زيت توتال كوارتز 5W-30 4 لتر');
      expect(r2.warnings, contains(PreviewWarning.mergedBefore));
      expect(r2.altExisting, isNotNull);

      // يختار «مادة جديدة» هذه المرة: يُمحى التذكّر.
      ProductPreviewBuilder.chooseMerge(p2, r2, merge: false);
      expect(r2.action, PreviewAction.insert);
      await ProductImportCommitter().commit(
        p2,
        tenantId: tenantId,
        fileName: 'b.xlsx',
      );
      final p3 = await preview(sheet([row]));
      expect(
        p3.rows.single.warnings,
        isNot(contains(PreviewWarning.mergedBefore)),
      );
      expect(
        p3.rows.single.existing?.name,
        'توتال كوارتز 4 لتر 5w30',
        reason: 'صارت مادة باسمها',
      );
    });
  });
}
