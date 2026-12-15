import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/navigation/content_navigation.dart';
import 'package:naboo/navigation/home_barcode_route_coordinator.dart';
import 'package:naboo/providers/business_features_provider.dart';
import 'package:naboo/providers/global_barcode_route_bridge.dart';
import 'package:naboo/providers/product_provider.dart';
import 'package:naboo/providers/sale_draft_provider.dart';
import 'package:naboo/services/business_setup_settings.dart';
import 'package:naboo/verticals/oil_change/services/oil_scan_routing.dart';
import 'package:provider/provider.dart';

/// توجيه قارئ الباركود في الدهن:
/// خارج البطاقة → البيع المباشر، على البطاقة → البطاقة،
/// حقل الباركود الخاص → يبقى، ملصق السيارة → بطاقة جديدة،
/// التخصصات الأخرى → كما كانت.

const _carLink = 'https://naboo.fun/c/AbCdEfGhIjKlMnOpQrStUv';

class _FakeProducts extends ProductProvider {
  _FakeProducts(this.known);

  final Set<String> known;

  @override
  Future<Map<String, dynamic>?> findProductByBarcode(String barcode) async =>
      known.contains(barcode) ? {'id': 1, 'barcode': barcode} : null;
}

/// شاشة تسجّل معالج أولوية مثل بطاقة الغيار أو «إضافة منتج».
class _ScanScreen extends StatefulWidget {
  const _ScanScreen({required this.bridge, required this.onScan});

  final GlobalBarcodeRouteBridge bridge;
  final Future<bool> Function(String code) onScan;

  @override
  State<_ScanScreen> createState() => _ScanScreenState();
}

class _ScanScreenState extends State<_ScanScreen> {
  @override
  void initState() {
    super.initState();
    widget.bridge.setBarcodePriorityHandler(this, widget.onScan);
  }

  @override
  void dispose() {
    widget.bridge.clearBarcodePriorityHandler(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}

/// معالج البطاقة الحقيقي مختصراً: [OilScanRouting.cardTakes].
Future<bool> Function(String) _card(List<String> added, {bool busy = false}) {
  return (code) async {
    final take = OilScanRouting.cardTakes(code, busy: busy);
    if (take == null) return false;
    if (take) added.add(code);
    return true;
  };
}

void main() {
  group('تصنيف المسح', () {
    test('باركود المنتج منتج', () {
      expect(OilScanRouting.classify('6281234567890'), OilScanKind.product);
      expect(OilScanRouting.classify('ABC-123'), OilScanKind.product);
    });

    test('الإيصال والدين والروابط ليست منتجاً', () {
      expect(OilScanRouting.classify('INV-12'), OilScanKind.link);
      expect(OilScanRouting.classify(_carLink), OilScanKind.link);
      expect(
        OilScanRouting.classify('basrainvoice://invoice/12?g=x'),
        OilScanKind.link,
      );
    });

    test('رابط ملصق السيارة يُقرأ رمزه', () {
      expect(
        OilScanRouting.carStickerToken(_carLink),
        'AbCdEfGhIjKlMnOpQrStUv',
      );
      expect(
        OilScanRouting.carStickerToken(
          'https://www.naboo.fun/c/AbCdEfGhIjKlMnOpQrStUv/',
        ),
        'AbCdEfGhIjKlMnOpQrStUv',
      );
    });

    test('روابط أخرى ليست ملصق سيارة', () {
      expect(OilScanRouting.carStickerToken('https://naboo.fun/r/abc'), isNull);
      expect(
        OilScanRouting.carStickerToken('https://naboo.fun/c/short'),
        isNull,
      );
      expect(
        OilScanRouting.carStickerToken(
          'https://evil.example/c/AbCdEfGhIjKlMnOpQrStUv',
        ),
        isNull,
      );
      expect(OilScanRouting.carStickerToken('6281234567890'), isNull);
    });

    test('البطاقة: المنتج لها، المشغولة تبتلعه، الرابط يمرّ', () {
      expect(OilScanRouting.cardTakes('628123', busy: false), isTrue);
      expect(OilScanRouting.cardTakes('628123', busy: true), isFalse);
      expect(OilScanRouting.cardTakes(_carLink, busy: false), isNull);
    });
  });

  group('الجسر في الدهن', () {
    late GlobalBarcodeRouteBridge bridge;
    late List<String> toRouter;

    setUp(() {
      bridge = GlobalBarcodeRouteBridge();
      toRouter = [];
      bridge.attach((c) async => toRouter.add(c), skipHiddenWhen: () => true);
    });

    testWidgets('على البطاقة: المنتج يُضاف للبطاقة ولا يصل للموجّه', (
      tester,
    ) async {
      final added = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: _ScanScreen(bridge: bridge, onScan: _card(added)),
        ),
      );
      await bridge.dispatch('628123');
      expect(added, ['628123']);
      expect(toRouter, isEmpty);
    });

    testWidgets('البطاقة مشغولة: لا يذهب المسح للبيع المباشر', (tester) async {
      final added = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: _ScanScreen(bridge: bridge, onScan: _card(added, busy: true)),
        ),
      );
      await bridge.dispatch('628123');
      expect(added, isEmpty);
      expect(toRouter, isEmpty);
    });

    testWidgets('ملصق سيارة على البطاقة يمرّ للموجّه (بطاقة جديدة)', (
      tester,
    ) async {
      final added = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: _ScanScreen(bridge: bridge, onScan: _card(added)),
        ),
      );
      await bridge.dispatch(_carLink);
      expect(added, isEmpty);
      expect(toRouter, [_carLink]);
    });

    testWidgets('بطاقة في وحدة مخفية: المسح للموجّه لا للبطاقة', (
      tester,
    ) async {
      final added = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: TickerMode(
            enabled: false,
            child: _ScanScreen(bridge: bridge, onScan: _card(added)),
          ),
        ),
      );
      await bridge.dispatch('628123');
      expect(added, isEmpty);
      expect(toRouter, ['628123']);
    });

    testWidgets('بطاقة تحتها صفحة أخرى: المسح للموجّه', (tester) async {
      final added = <String>[];
      final nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: nav,
          home: _ScanScreen(bridge: bridge, onScan: _card(added)),
        ),
      );
      nav.currentState!.push(
        MaterialPageRoute<void>(builder: (_) => const Text('أخرى')),
      );
      await tester.pumpAndSettle();
      await bridge.dispatch('628123');
      expect(added, isEmpty);
      expect(toRouter, ['628123']);
    });

    testWidgets('حقل الباركود الخاص فوق البطاقة يأخذ المسح ثم تعود البطاقة', (
      tester,
    ) async {
      final added = <String>[];
      final field = <String>[];
      final nav = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: nav,
          home: _ScanScreen(bridge: bridge, onScan: _card(added)),
        ),
      );
      nav.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => _ScanScreen(
            bridge: bridge,
            onScan: (c) async {
              field.add(c);
              return true;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await bridge.dispatch('111');
      expect(field, ['111']);
      expect(added, isEmpty);

      nav.currentState!.pop();
      await tester.pumpAndSettle();
      await bridge.dispatch('222');
      expect(added, ['222']);
      expect(field, ['111']);
      expect(toRouter, isEmpty);
    });
  });

  group('الجسر في التخصصات الأخرى (بلا تغيير)', () {
    testWidgets('الشاشة المخفية تبقى تأخذ المسح كما كانت', (tester) async {
      final bridge = GlobalBarcodeRouteBridge();
      final toRouter = <String>[];
      bridge.attach((c) async => toRouter.add(c));
      final got = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: TickerMode(
            enabled: false,
            child: _ScanScreen(
              bridge: bridge,
              onScan: (c) async {
                got.add(c);
                return true;
              },
            ),
          ),
        ),
      );
      await bridge.dispatch('628123');
      expect(got, ['628123']);
      expect(toRouter, isEmpty);
    });

    test('خانة واحدة: إزالة الأحدث لا تعيد القديم', () async {
      final bridge = GlobalBarcodeRouteBridge();
      final toRouter = <String>[];
      bridge.attach((c) async => toRouter.add(c));
      final a = Object();
      final b = Object();
      final got = <String>[];
      bridge.setBarcodePriorityHandler(a, (c) async {
        got.add('a$c');
        return true;
      });
      bridge.setBarcodePriorityHandler(b, (c) async => true);
      bridge.clearBarcodePriorityHandler(b);
      await bridge.dispatch('1');
      expect(got, isEmpty);
      expect(toRouter, ['1']);
    });
  });

  group('الموجّه', () {
    Future<
      ({List<String> opened, int directSaleOpens, SaleDraftProvider draft})
    >
    run(
      WidgetTester tester, {
      required BusinessSetupSettingsData data,
      required String scanned,
      Set<String> known = const {'628123'},
    }) async {
      final opened = <String>[];
      var directSaleOpens = 0;
      final draft = SaleDraftProvider();
      late BuildContext ctx;
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(
              create: (_) => BusinessFeaturesProvider.testing(data),
            ),
            ChangeNotifierProvider<ProductProvider>(
              create: (_) => _FakeProducts(known),
            ),
            ChangeNotifierProvider.value(value: draft),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (c) {
                  ctx = c;
                  return const SizedBox();
                },
              ),
            ),
          ),
        ),
      );
      OilDirectSaleScans.instance.drain();
      await HomeBarcodeRouteCoordinator.handle(
        ctx,
        scanned,
        oilCreateBuilder: (_) => const Text('بطاقة'),
        openRoute: (route) async => opened.add(route.settings.name ?? '?'),
        openOilDirectSale: () async {
          directSaleOpens++;
          return true;
        },
      );
      await tester.pump();
      await tester.pump();
      return (opened: opened, directSaleOpens: directSaleOpens, draft: draft);
    }

    final oil = BusinessSetupSettingsData.createForVertical(
      BusinessVertical.oilChange,
    ).copyWith(enableOilChange: true, enablePos: false);

    testWidgets('الدهن خارج البطاقة: المنتج للبيع المباشر لا للبطاقة', (
      tester,
    ) async {
      final r = await run(tester, data: oil, scanned: '628123');
      expect(r.directSaleOpens, 1);
      expect(OilDirectSaleScans.instance.pending, ['628123']);
      expect(r.opened, isEmpty);
      expect(r.draft.pendingProductLinesCount, 0);
      OilDirectSaleScans.instance.drain();
    });

    testWidgets('البيع المباشر ممنوع: لا يبقى المسح معلّقاً', (tester) async {
      final opened = <String>[];
      late BuildContext ctx;
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(
              create: (_) => BusinessFeaturesProvider.testing(oil),
            ),
            ChangeNotifierProvider<ProductProvider>(
              create: (_) => _FakeProducts({'628123'}),
            ),
            ChangeNotifierProvider(create: (_) => SaleDraftProvider()),
          ],
          child: MaterialApp(
            home: Builder(
              builder: (c) {
                ctx = c;
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      await HomeBarcodeRouteCoordinator.handle(
        ctx,
        '628123',
        oilCreateBuilder: null,
        openRoute: (route) async => opened.add(route.settings.name ?? '?'),
        openOilDirectSale: () async => false,
      );
      expect(OilDirectSaleScans.instance.pending, isEmpty);
    });

    testWidgets('ملصق السيارة في الدهن: بطاقة غيار جديدة', (tester) async {
      HomeBarcodeRouteCoordinator.carStickerResolver = null;
      final r = await run(tester, data: oil, scanned: _carLink);
      expect(r.opened, [AppContentRoutes.oilChangeCreate]);
      expect(r.directSaleOpens, 0);
    });

    testWidgets('ملصق معروف: البطاقة الجديدة من آخر زيارة', (tester) async {
      String? asked;
      HomeBarcodeRouteCoordinator.carStickerResolver = (token) async {
        asked = token;
        return {'id': 7, 'deviceSerial': '12345 بصرة'};
      };
      final r = await run(tester, data: oil, scanned: _carLink);
      HomeBarcodeRouteCoordinator.carStickerResolver = null;
      expect(asked, 'AbCdEfGhIjKlMnOpQrStUv');
      expect(r.opened, [AppContentRoutes.oilChangeCreate]);
    });

    testWidgets('نقطة البيع (تخصص آخر): المنتج لسلة البيع كما كان', (
      tester,
    ) async {
      final pos = BusinessSetupSettingsData.defaults().copyWith(
        enableOilChange: false,
        enablePos: true,
      );
      final r = await run(tester, data: pos, scanned: '628123');
      expect(r.directSaleOpens, 0);
      expect(r.draft.pendingProductLinesCount, 1);
      expect(OilDirectSaleScans.instance.pending, isEmpty);
    });
  });
}
