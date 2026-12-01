// و2: كل إعداد ظاهر في «إعدادات المنتجات» يعمل وله اختبار.
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/services/app_settings_repository.dart';
import 'package:naboo/services/database_helper.dart';
import 'package:naboo/services/inventory_product_settings.dart';
import 'package:naboo/services/stock/negative_stock_policy.dart';
import 'package:naboo/services/tenant_context.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../oil_change/helpers/oil_change_test_harness.dart';

typedef _S = InventoryProductSettingsData;
typedef _K = InventoryProductSettingsKeys;

void main() {
  group('القيم الافتراضية', () {
    final d = _S.fromRaw(const {});
    test('التسعير المتقدم معطّل، هامش 25%، أقل سعر 100%', () {
      expect(d.advancedPricing, isFalse);
      expect(d.suggestedMarginPercent, 25);
      expect(d.minSellPercentOfSell, 100);
    });
    test('لا حقل إلزامي افتراضياً', () {
      expect(
        d.requiredFieldError(
          barcode: '',
          supplier: '',
          hasWarehouse: false,
          hasImage: false,
        ),
        isNull,
      );
    });
  });

  group('التسعير المتقدم', () {
    test('معطّل: لا اقتراح', () {
      expect(_S.fromRaw(const {}).suggestedPricesFor(1000), isNull);
    });
    test('مفعّل: 1000 بهامش 25% → 1250، وأقل سعر 90% → 1125', () {
      final d = _S.fromRaw({
        _K.prodAdvancedPricing: '1',
        _K.prodSuggestedMarginPercent: '25',
        _K.prodMinSellPercentOfSell: '90',
      });
      final p = d.suggestedPricesFor(1000)!;
      expect(p.sell, 1250);
      expect(p.minSell, 1125);
    });
    test('شراء صفر: لا اقتراح', () {
      final d = _S.fromRaw({_K.prodAdvancedPricing: '1'});
      expect(d.suggestedPricesFor(0), isNull);
    });
    test('القيم تُحصر: هامش 900 → 500، أقل سعر 0 → 1، والفاصلة تقبل', () {
      final d = _S.fromRaw({
        _K.prodSuggestedMarginPercent: '900',
        _K.prodMinSellPercentOfSell: '0',
      });
      expect(d.suggestedMarginPercent, 500);
      expect(d.minSellPercentOfSell, 1);
      expect(
        _S.fromRaw({_K.prodSuggestedMarginPercent: '12,5'})
            .suggestedMarginPercent,
        12.5,
      );
    });
  });

  group('الحقول الإلزامية في إضافة منتج', () {
    String? err(
      Map<String, String?> raw, {
      String barcode = '',
      String supplier = '',
      bool wh = false,
      bool img = false,
    }) =>
        _S.fromRaw(raw).requiredFieldError(
              barcode: barcode,
              supplier: supplier,
              hasWarehouse: wh,
              hasImage: img,
            );

    test('الباركود إلزامي فقط إن كان حقله ظاهراً', () {
      final on = {_K.addShowBarcodeField: '1', _K.addRequireBarcode: '1'};
      expect(err(on), contains('الباركود'));
      expect(err(on, barcode: ' 123 '), isNull);
      expect(
        err({_K.addShowBarcodeField: '0', _K.addRequireBarcode: '1'}),
        isNull,
      );
    });
    test('المورد', () {
      final on = {_K.addRequireSupplier: '1'};
      expect(err(on), contains('المورد'));
      expect(err(on, supplier: 'أبو علي'), isNull);
    });
    test('المخزن', () {
      final on = {_K.addRequireWarehouse: '1'};
      expect(err(on), contains('المخزن'));
      expect(err(on, wh: true), isNull);
    });
    test('الصورة إلزامية فقط إن كان حقلها ظاهراً', () {
      final on = {_K.addShowImageField: '1', _K.addRequireImage: '1'};
      expect(err(on), contains('صورة'));
      expect(err(on, img: true), isNull);
      expect(err({_K.addShowImageField: '0', _K.addRequireImage: '1'}),
          isNull);
    });
  });

  test('الوزن والتواريخ مخفية افتراضياً في محل الزيت فقط', () {
    expect(_S.datesWeightDefaultFor('oil_change'), isFalse);
    expect(_S.datesWeightDefaultFor('retail'), isTrue);
  });

  group('حفظ ثم تحميل', () {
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

    setUp(() async {
      TenantContext.instance.set('settings-audit-test');
      addTearDown(TenantContext.instance.clear);
      final h = OilChangeTestHarness.instance;
      await h.reset();
      await h.configureHybrid();
      await DatabaseHelper().runStartupCriticalMigrations();
    });

    test('كل إعداد ظاهر يرجع كما حُفظ', () async {
      final repo = AppSettingsRepository.instance;
      final before = await _S.load(repo);
      final changed = before.copyWith(
        advancedPricing: true,
        suggestedMarginPercent: 30,
        minSellPercentOfSell: 80,
        addShowAdvancedPricing: !before.addShowAdvancedPricing,
        addShowDiscountFields: !before.addShowDiscountFields,
        addShowImageField: !before.addShowImageField,
        addShowBarcodeField: !before.addShowBarcodeField,
        addShowExtraFields: !before.addShowExtraFields,
        addRequireBarcode: !before.addRequireBarcode,
        addRequireSupplier: !before.addRequireSupplier,
        addRequireWarehouse: !before.addRequireWarehouse,
        addRequireImage: !before.addRequireImage,
        addDefaultTrackInventory: !before.addDefaultTrackInventory,
        addShowDatesWeight: !before.addShowDatesWeight,
      );
      await changed.save(repo);
      final after = await _S.load(repo);
      expect(after.advancedPricing, isTrue);
      expect(after.suggestedMarginPercent, 30);
      expect(after.minSellPercentOfSell, 80);
      expect(after.addShowAdvancedPricing, changed.addShowAdvancedPricing);
      expect(after.addShowDiscountFields, changed.addShowDiscountFields);
      expect(after.addShowImageField, changed.addShowImageField);
      expect(after.addShowBarcodeField, changed.addShowBarcodeField);
      expect(after.addShowExtraFields, changed.addShowExtraFields);
      expect(after.addRequireBarcode, changed.addRequireBarcode);
      expect(after.addRequireSupplier, changed.addRequireSupplier);
      expect(after.addRequireWarehouse, changed.addRequireWarehouse);
      expect(after.addRequireImage, changed.addRequireImage);
      expect(after.addDefaultTrackInventory, changed.addDefaultTrackInventory);
      expect(after.addShowDatesWeight, changed.addShowDatesWeight);
    });

    test('البيع بلا رصيد: ممنوع افتراضياً، ويُحفظ ويُقرأ', () async {
      final db = await DatabaseHelper().database;
      await db.delete('app_settings',
          where: 'key = ?', whereArgs: [NegativeStockPolicy.key]);
      await NegativeStockPolicy.load();
      expect(NegativeStockPolicy.blocked.value, isTrue);
      await NegativeStockPolicy.set(blockSales: false);
      await NegativeStockPolicy.load();
      expect(NegativeStockPolicy.blocked.value, isFalse);
      await NegativeStockPolicy.set(blockSales: true);
      await NegativeStockPolicy.load();
      expect(NegativeStockPolicy.blocked.value, isTrue);
    });
  });
}
