// طباعة وتصدير المنتجات المحددة، وإلغاء التحديد
// (docs/specs/products_export_plan_ar.md).
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:naboo/assistant/assistant_access.dart';
import 'package:naboo/assistant/assistant_tool.dart';
import 'package:naboo/assistant/exec/assistant_actions.dart';
import 'package:naboo/assistant/tools/bulk_product_tools.dart';
import 'package:naboo/models/oil_grade_pack_input.dart';
import 'package:naboo/models/product_variant_kind.dart';
import 'package:naboo/printing/receipt_renderer.dart' show ReceiptPaper;
import 'package:naboo/screens/inventory/bulk/product_bulk_ui.dart';
import 'package:naboo/screens/inventory/export/products_export.dart';
import 'package:naboo/screens/inventory/export/products_export_rows.dart';
import 'package:naboo/services/database_helper.dart';
import 'package:naboo/services/oil_product_grades_repository.dart';
import 'package:naboo/services/product_repository.dart';
import 'package:naboo/services/tenant_context.dart';
import 'package:naboo/services/tenant_context_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../oil_change/helpers/oil_change_test_harness.dart';

ProductExportRow _row(
  int id,
  String place, {
  double qty = 2,
  String unit = '',
  bool tracked = true,
}) => ProductExportRow(
  productId: id,
  name: 'P$id',
  category: 'زيوت',
  brand: 'Mobil',
  place: place,
  buyPrice: 1000,
  sellPrice: 1500,
  qty: qty,
  unit: unit,
  tracked: tracked,
);

String _sheet(Uint8List xlsx) {
  final a = ZipDecoder().decodeBytes(xlsx);
  return utf8.decode(a.findFile('xl/worksheets/sheet1.xml')!.content);
}

class _FakeExport extends BulkProductsBackend {
  _FakeExport(this.ids);
  final List<int> ids;
  ({List<int> ids, ProductsExportFormat f, bool buy})? done;

  @override
  Future<List<int>> matching(BulkProductFilter f) async => ids;
  @override
  Future<BulkDeleteImpact> impact(List<int> ids) async =>
      throw UnimplementedError();
  @override
  Future<int> setActive(List<int> ids, {required bool active}) async => 0;
  @override
  Future<String?> export(
    List<int> ids,
    ProductsExportFormat format, {
    required bool showBuy,
  }) async {
    done = (ids: ids, f: format, buy: showBuy);
    return null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('الملخص', () {
    test('المنتج في مكانين يُعد مرة، والقيمة من الكميات الموجبة', () {
      final s = ProductExportSummary.of([
        _row(1, 'المحل', qty: 4),
        _row(1, 'المخزن', qty: 3),
        _row(2, 'المحل', qty: -1),
        _row(3, 'المحل', tracked: false),
      ]);
      expect(s.products, 3);
      expect(s.buyValue, 7000);
      expect(s.sellValue, 10500);
    });

    test('الكمية بوحدتها، والخدمة «—»', () {
      expect(_row(1, 'المحل', qty: 4.5, unit: 'لتر').qtyText, '4.5 لتر');
      expect(_row(1, 'المحل', tracked: false).qtyText, '—');
    });
  });

  group('Excel', () {
    ProductsExportDoc doc({required bool buy, Uint8List? logo}) =>
        ProductsExportDoc(
          rows: [_row(1, 'المحل', qty: 4), _row(1, 'المخزن', qty: 3)],
          showBuy: buy,
          storeName: 'محل الاختبار',
          logo: logo,
          at: DateTime(2026, 12, 17),
        );

    test('الأعمدة بترتيب المالك، وسعر الشراء للمخول فقط', () {
      expect(doc(buy: true).headers, [
        'اسم المنتج',
        'التصنيف',
        'الماركة',
        'المخزن',
        'سعر الشراء',
        'سعر البيع',
        'الكمية',
      ]);
      final hidden = _sheet(ProductsExport.buildXlsx(doc(buy: false)));
      expect(hidden.contains('سعر الشراء'), isFalse);
      expect(hidden.contains('قيمة المخزون بسعر الشراء'), isFalse);
      expect(hidden.contains('قيمة المخزون بسعر البيع'), isTrue);
      final shown = _sheet(ProductsExport.buildXlsx(doc(buy: true)));
      expect(shown.contains('سعر الشراء'), isTrue);
      expect(shown.contains('محل الاختبار'), isTrue);
      // العناوين في الصف 4 بعد اسم المحل والتاريخ وسطر فارغ، وتُثبَّت.
      expect(shown.contains('ySplit="4"'), isTrue);
      expect(shown.contains('<row r="4">'), isTrue);
    });

    test('الشعار يُضمَّن صورة في الورقة', () {
      final png = Uint8List.fromList(
        img.encodePng(img.Image(width: 40, height: 20)),
      );
      final bytes = ProductsExport.buildXlsx(doc(buy: true, logo: png));
      final a = ZipDecoder().decodeBytes(bytes);
      expect(a.findFile('xl/media/image1.png'), isNotNull);
      expect(a.findFile('xl/drawings/drawing1.xml'), isNotNull);
      expect(_sheet(bytes).contains('<drawing r:id="rId1"/>'), isTrue);
    });

    test('شعار لا يُقرأ = ملف بلا شعار لا خطأ', () {
      final bytes = ProductsExport.buildXlsx(
        doc(buy: true, logo: Uint8List.fromList([1, 2, 3])),
      );
      expect(
        ZipDecoder().decodeBytes(bytes).findFile('xl/media/image1.png'),
        isNull,
      );
    });
  });

  group('PDF', () {
    final d = ProductsExportDoc(
      rows: [
        for (var i = 1; i <= 60; i++) _row(i, i.isEven ? 'المخزن' : 'المحل'),
      ],
      showBuy: true,
      storeName: 'Naboo Test',
    );
    for (final p in [
      ReceiptPaper.a4,
      ReceiptPaper.a5,
      ReceiptPaper.mm80,
      ReceiptPaper.mm58,
    ]) {
      test('يُبنى على ${p.label}', () async {
        final bytes = await ProductsExport.buildPdf(d, paper: p);
        expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
      });
    }
  });

  group('أداة المساعد', () {
    bool none(String _) => false;
    AssistantToolContext ctx({bool owner = true}) => AssistantToolContext(
      isOwner: owner,
      can: none,
      level: AssistantLevel.full,
    ).forTurn('t');

    test('بطاقة ثم تصدير بعد الضغط، وسعر الشراء بحسب الصلاحية', () async {
      final b = _FakeExport([1, 2]);
      final r = await ProposeProductsExportTool(
        b,
      ).run({'format': 'xlsx', 'category': 'زيوت'}, ctx(owner: false));
      expect(r.ok, isTrue);
      expect(r.extra['count'], 2);
      expect(r.extra['format'], 'ملف Excel');
      expect(r.extra['buy_price_shown'], isFalse);
      expect(b.done, isNull);
      await AssistantActions.run(r.extra['action_id'] as String);
      expect(b.done!.f, ProductsExportFormat.xlsx);
      expect(b.done!.buy, isFalse);
    });

    test('لا مطابق = matched 0 بلا بطاقة', () async {
      final r = await ProposeProductsExportTool(
        _FakeExport([]),
      ).run({'format': 'print'}, ctx());
      expect(r.extra['action_id'], isNull);
    });
  });

  group('شريط التحديد', () {
    Future<void> pump(
      WidgetTester t, {
      required double width,
      required VoidCallback onClose,
      VoidCallback? onExport,
    }) async {
      t.view.physicalSize = Size(width, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        MaterialApp(
          home: Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              appBar: ProductSelectionBar(
                selected: 2,
                matchedTotal: 104,
                allChecked: false,
                showingHidden: false,
                busy: false,
                onClose: onClose,
                onToggleAll: () {},
                onAction: () {},
                onExport: onExport ?? () {},
              ),
            ),
          ),
        ),
      );
    }

    testWidgets('على الهاتف: زر «إلغاء» مكتوب، و«طباعة وتصدير»', (t) async {
      var closed = 0;
      await pump(t, width: 360, onClose: () => closed++);
      expect(find.text('إلغاء'), findsOneWidget);
      expect(find.text('طباعة وتصدير'), findsOneWidget);
      expect(find.text('حذف'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('selection-cancel')));
      expect(closed, 1);
      expect(t.takeException(), isNull);
    });

    testWidgets('على الحاسوب: «إلغاء التحديد» كاملة', (t) async {
      var exported = 0;
      await pump(t, width: 1200, onClose: () {}, onExport: () => exported++);
      expect(find.text('إلغاء التحديد'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('selection-export')));
      expect(exported, 1);
    });
  });

  group('على قاعدة البيانات', () {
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

    setUp(() async {
      TenantContext.instance.set('products-export-test');
      addTearDown(TenantContext.instance.clear);
      h = OilChangeTestHarness.instance;
      await h.reset();
      await h.configureHybrid();
      await DatabaseHelper().runStartupCriticalMigrations();
    });

    test('سطر لكل مكان باسم المستودع، والعائلة بلا أمّها', () async {
      final db = await h.database;
      final tid = TenantContextService.instance.activeTenantId;
      final now = DateTime.now().toIso8601String();
      await db.delete('warehouses');
      await db.insert('warehouses', {
        'name': 'محل الجبيلة',
        'isDefault': 1,
        'isActive': 1,
        'tenantId': tid,
        'createdAt': now,
      });
      await db.insert('warehouses', {
        'name': 'مخزن الخلفي',
        'isDefault': 0,
        'isActive': 1,
        'tenantId': tid,
        'createdAt': now,
      });
      final repo = ProductRepository();
      final both = await repo.insertProductComplete(
        name: 'ZEXP BOTH',
        stockBaseKind: 0,
        buyPrice: 2000,
        sellPrice: 3000,
        qty: 4,
        lowStockThreshold: 0,
      );
      await db.rawUpdate('UPDATE products SET store_qty = 3 WHERE id = ?', [
        both,
      ]);
      final empty = await repo.insertProductComplete(
        name: 'ZEXP EMPTY',
        stockBaseKind: 0,
        buyPrice: 100,
        sellPrice: 200,
        qty: 0,
        lowStockThreshold: 0,
      );
      final parent = await OilProductGradesRepository.instance
          .createFluidFamily(
            variantKind: ProductVariantKind.oilFamily,
            familyName: 'ZEXP FAM',
            grades: [
              OilGradeInput(
                viscosity: '5W30',
                openingQtyLiters: 0,
                buyPrice: 1000,
                sellPrice: 1500,
              ),
            ],
          );
      final kid =
          ((await db.query(
                    'products',
                    columns: ['id'],
                    where: 'parentProductId = ?',
                    whereArgs: [parent],
                  )).first['id']
                  as num)
              .toInt();

      final rows = await ProductsExportRows.load([empty, both, parent, kid]);
      expect(
        [for (final r in rows) '${r.productId}:${r.place}:${r.qty}'],
        [
          '$empty:محل الجبيلة:0.0',
          '$both:محل الجبيلة:4.0',
          '$both:مخزن الخلفي:3.0',
          '$kid:محل الجبيلة:0.0',
        ],
      );
      expect(rows.last.unit, 'لتر');
      expect(rows[1].buyPrice, 2000);
    });
  });
}
