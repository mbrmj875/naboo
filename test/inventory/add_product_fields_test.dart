// حقول «إضافة منتج»: الحفظ لكل محل، الإخفاء في الشاشة، الأساسية لا تُخفى،
// والقيم لا تضيع.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/assistant/exec/assistant_settings_catalog.dart';
import 'package:naboo/navigation/app_route_observer.dart';
import 'package:naboo/providers/product_provider.dart';
import 'package:naboo/screens/inventory/add_product_fields_settings_screen.dart';
import 'package:naboo/screens/inventory/add_product_screen.dart';
import 'package:naboo/screens/inventory/product_edit_screen.dart';
import 'package:naboo/services/add_product_fields.dart';
import 'package:naboo/services/app_settings_repository.dart';
import 'package:naboo/services/business_setup_settings.dart';
import 'package:naboo/services/database_helper.dart';
import 'package:naboo/services/inventory_product_settings.dart';
import 'package:naboo/services/tenant_context.dart';
import 'package:naboo/services/tenant_context_service.dart';
import 'package:naboo/verticals/_contract/vertical_registry.dart';
import 'package:naboo/verticals/oil_change/manifest.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

typedef _V = AddProductFieldVisibility;
typedef _F = AddProductFields;
typedef _K = InventoryProductSettingsKeys;

/// يترك قراءات القاعدة الحقيقية تكتمل بين الإطارات حتى يظهر [f].
Future<void> _until(WidgetTester tester, Finder f) async {
  for (var i = 0; i < 300; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump(const Duration(milliseconds: 50));
    if (f.evaluate().isNotEmpty) return;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final repo = AppSettingsRepository.instance;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    SharedPreferences.setMockInitialValues({});
    VerticalRegistry.instance.register(const OilChangeVerticalManifest());
  });

  late DatabaseHelper dbHelper;
  setUp(() async {
    dbHelper = DatabaseHelper();
    await dbHelper.closeAndDeleteDatabaseFile();
    await TenantContextService.instance.load();
    TenantContext.instance.set('add-product-fields-test');
    VerticalRegistry.instance.syncActiveVertical(
      BusinessSetupSettingsData.createForVertical(
        BusinessVertical.generalRetail,
      ),
    );
  });
  tearDown(() async {
    TenantContext.instance.clear();
    await dbHelper.closeAndDeleteDatabaseFile();
  });

  group('القيم والحقول الأساسية', () {
    test('بلا إعداد محفوظ: كل الحقول ظاهرة', () {
      final v = _V.fromRaw(const {});
      for (final f in _F.optional) {
        expect(v.isOn(f.id), isTrue, reason: f.id);
      }
      expect(v.hiddenCount, 0);
    });

    test('الوزن والتواريخ مخفية افتراضياً في محل الزيت', () {
      final v = _V.fromRaw(const {}, datesWeightDefault: false);
      expect(v.isOn(_F.datesWeight), isFalse);
    });

    test('الأساسية خارج قائمة الإخفاء ولا تُخفى', () async {
      const must = [
        'name',
        'buy_price',
        'sell_price',
        'qty',
        'track_inventory',
      ];
      final optionalIds = _F.optional.map((f) => f.id).toSet();
      for (final id in must) {
        expect(_F.byId(id)?.locked, isTrue, reason: id);
        expect(optionalIds.contains(id), isFalse, reason: id);
        expect(_V.fromRaw(const {}).isOn(id), isTrue);
        await expectLater(
          _V.setShown(repo, id, false),
          throwsArgumentError,
          reason: id,
        );
      }
    });

    test('المساعد لا يرى مفتاحاً لحقل أساسي', () {
      expect(
        AssistantSettingsCatalog.addProductFieldId('add_product_name'),
        isNull,
      );
      expect(AssistantSettingsCatalog.byKey('add_product_qty'), isNull);
      final spec = AssistantSettingsCatalog.byKey('add_product_description');
      expect(spec, isNotNull);
      expect(spec!.ownerOnly, isTrue);
      expect(spec.parse('مخفي'), isFalse);
      expect(spec.parse('اظهر'), isTrue);
    });
  });

  group('الحفظ', () {
    test('الإخفاء يُحفظ بمفتاح المحل ويُقرأ من جديد', () async {
      await _V.setShown(repo, _F.description, false);
      await _V.setShown(repo, _F.tags, false);
      final v = await _V.load(repo);
      expect(v.isOn(_F.description), isFalse);
      expect(v.isOn(_F.tags), isFalse);
      expect(v.isOn(_F.image), isTrue);
      expect(v.hiddenCount, 2);
      final tid = TenantContextService.instance.activeTenantId;
      expect(
        await repo.getForTenant(
          'inv.add_product.show_description',
          tenantId: tid,
        ),
        '0',
      );
      // في جدول app_settings الذي تنقله المزامنة.
      final db = await DatabaseHelper().database;
      final rows = await db.query(
        'app_settings',
        where: 'key = ?',
        whereArgs: ['t:$tid:inv.add_product.show_description'],
      );
      expect(rows.single['value'], '0');
    });

    test('إظهار الحقل من جديد', () async {
      await _V.setShown(repo, _F.description, false);
      final v = await _V.setShown(repo, _F.description, true);
      expect(v.isOn(_F.description), isTrue);
    });

    test(
      'الصورة: مفتاح «إعدادات المنتجات» نفسه، وإخفاؤها يلغي إلزاميتها',
      () async {
        final d = await InventoryProductSettingsData.load(repo);
        await d.copyWith(addRequireImage: true).save(repo);
        await _V.setShown(repo, _F.image, false);
        final after = await InventoryProductSettingsData.load(repo);
        expect(after.addShowImageField, isFalse);
        expect(after.addRequireImage, isFalse);
      },
    );

    test(
      'الملاحظات تحت «الحقول الإضافية» القديم: إظهارها لا يُظهر غيرها',
      () async {
        final d = await InventoryProductSettingsData.load(repo);
        await d.copyWith(addShowExtraFields: false).save(repo);
        var v = await _V.load(repo);
        expect(v.isOn(_F.internalNotes), isFalse);
        expect(v.isOn(_F.tags), isFalse);
        v = await _V.setShown(repo, _F.internalNotes, true);
        expect(v.isOn(_F.internalNotes), isTrue);
        expect(v.isOn(_F.tags), isFalse);
        expect(v.isOn(_F.datesWeight), isFalse);
      },
    );
  });

  group('القيم لا تضيع', () {
    test('المخفي يظهر إن كان فيه قيمة', () {
      final v = _V.fromRaw({'inv.add_product.show_description': '0'});
      expect(v.show(_F.description), isFalse);
      expect(v.show(_F.description, hasValue: true), isTrue);
    });

    test('المخفي يظهر إن كان إلزامياً', () {
      final v = _V.fromRaw({
        'inv.add_product.show_supplier': '0',
        _K.addRequireSupplier: '1',
      });
      expect(v.isOn(_F.supplier), isFalse);
      expect(v.show(_F.supplier), isTrue);
    });

    Future<int> insertProduct(String name, String? barcode) async {
      final db = await DatabaseHelper().database;
      final now = DateTime.now().toIso8601String();
      return db.insert('products', {
        'tenantId': TenantContextService.instance.activeTenantId,
        'name': name,
        'barcode': barcode,
        'productCode': 'N1-$name',
        'buyPrice': 1000,
        'sellPrice': 1500,
        'qty': 3,
        'status': 'instock',
        'createdAt': now,
        'updatedAt': now,
      });
    }

    Future<void> pumpEdit(WidgetTester tester, int id) async {
      await tester.pumpWidget(
        MultiProvider(
          providers: [ChangeNotifierProvider(create: (_) => ProductProvider())],
          child: MaterialApp(
            home: ProductEditScreen(key: ValueKey(id), productId: id),
          ),
        ),
      );
      await _until(tester, find.text('اسم المنتج'));
    }

    testWidgets('التعديل: الباركود المخفي يبقى ظاهراً لصنف له باركود', (
      tester,
    ) async {
      late int withCode;
      late int noCode;
      await tester.runAsync(() async {
        await _V.setShown(repo, _F.barcode, false);
        withCode = await insertProduct('QA-A', '6260000000017');
        noCode = await insertProduct('QA-B', null);
      });
      await pumpEdit(tester, withCode);
      expect(find.text('الباركود (اختياري)'), findsOneWidget);
      expect(find.text('6260000000017'), findsOneWidget);

      await pumpEdit(tester, noCode);
      expect(find.text('الباركود (اختياري)'), findsNothing);
    });
  });

  group('الشاشات', () {
    final routeObserver = RouteObserver<PageRoute<dynamic>>();

    Future<void> pumpAdd(WidgetTester tester) async {
      await tester.pumpWidget(
        HomeInnerRouteObserverScope(
          routeObserver: routeObserver,
          child: MultiProvider(
            providers: [
              ChangeNotifierProvider(create: (_) => ProductProvider()),
            ],
            child: const MaterialApp(home: AddProductScreen()),
          ),
        ),
      );
      await _until(tester, find.text('اسم المنتج'));
    }

    testWidgets('إضافة منتج: الحقول المخفية تختفي والأساسية تبقى', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1400, 4000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      // خط الاختبار أعرض من خط التطبيق: تجاوز عناوين الحقول ليس موضوع هذا الاختبار.
      final prevOnError = FlutterError.onError;
      FlutterError.onError = (d) {
        if (d.exceptionAsString().contains('RenderFlex overflowed')) return;
        prevOnError?.call(d);
      };
      addTearDown(() => FlutterError.onError = prevOnError);

      await pumpAdd(tester);
      expect(find.text('الوصف'), findsOneWidget);
      expect(find.text('ملاحظات داخلية'), findsOneWidget);
      expect(find.text('وسوم'), findsOneWidget);
      // رمز المنتج يُولَّد عند الحفظ ولا يُعرض (قرار المالك).
      expect(find.text('SKU'), findsNothing);
      expect(find.textContaining('رمز المنتج:'), findsNothing);

      await tester.runAsync(() async {
        for (final id in [
          _F.description,
          _F.image,
          _F.internalNotes,
          _F.tags,
          _F.supplier,
        ]) {
          await _V.setShown(repo, id, false);
        }
      });
      await tester.pumpWidget(const SizedBox());
      await pumpAdd(tester);

      expect(find.text('الوصف'), findsNothing);
      expect(find.text('صورة المنتج'), findsNothing);
      expect(find.text('ملاحظات داخلية'), findsNothing);
      expect(find.text('وسوم'), findsNothing);
      expect(find.text('معلومات المورد'), findsNothing);
      expect(find.text('اسم المنتج'), findsOneWidget);
      expect(find.text('سعر الشراء'), findsWidgets);
      expect(find.text('سعر البيع'), findsWidgets);
      expect(find.text('تتبع المخزون'), findsOneWidget);
    });

    testWidgets('شاشة الإعداد: الأساسية مقفلة، والمفتاح يحفظ', (tester) async {
      tester.view.physicalSize = const Size(900, 3000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(
        const MaterialApp(home: AddProductFieldsSettingsScreen()),
      );
      await _until(tester, find.byKey(const Key('apf_switch_description')));
      for (final id in ['name', 'buy_price', 'sell_price', 'qty']) {
        expect(find.byKey(Key('apf_locked_$id')), findsOneWidget);
        expect(find.byKey(Key('apf_switch_$id')), findsNothing);
      }
      expect(
        find.byKey(const Key('apf_locked_track_inventory')),
        findsOneWidget,
      );
      for (final f in _F.optional) {
        expect(find.byKey(Key('apf_switch_${f.id}')), findsOneWidget);
      }

      await tester.tap(find.byKey(const Key('apf_switch_description')));
      await _until(tester, find.text('مخفي الآن: 1 من ${_F.optional.length}'));
      final v = await tester.runAsync(() => _V.load(repo));
      expect(v!.isOn(_F.description), isFalse);
      expect(
        find.text('مخفي الآن: 1 من ${_F.optional.length}'),
        findsOneWidget,
      );
    });
  });
}
