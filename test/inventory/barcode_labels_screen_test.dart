// شاشة ملصقات الباركود الجديدة (ب4): القوائم الثلاث، العدد من المخزون،
// والرمز وسعر آخر طباعة لا يُحفظان إلا بعد نجاح الطباعة.
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/printing/barcode_label.dart';
import 'package:naboo/screens/inventory/barcode_labels_screen.dart';
import 'package:naboo/services/barcode_label_repository.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<Database> _openDb() async {
  sqfliteFfiInit();
  final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
  await db.execute('''
    CREATE TABLE products(
      id INTEGER PRIMARY KEY, tenantId INTEGER NOT NULL DEFAULT 1,
      global_id TEXT, name TEXT, productCode TEXT, barcode TEXT,
      sellPrice REAL, qty REAL, stockBaseKind INTEGER DEFAULT 0,
      trackInventory INTEGER DEFAULT 1, isActive INTEGER DEFAULT 1,
      isService INTEGER DEFAULT 0, variantKind INTEGER DEFAULT 0,
      updatedAt TEXT)
  ''');
  await db.execute('''
    CREATE TABLE product_oil_grades(
      id INTEGER PRIMARY KEY, parentProductId INTEGER, viscosity TEXT,
      linkedProductId INTEGER, deleted_at TEXT)
  ''');
  Future<void> p(
    int id,
    String name, {
    String? bc,
    double price = 1000,
    double qty = 3,
    int kind = 0,
    int weight = 0,
  }) => db.insert('products', {
    'id': id,
    'global_id': 'g-$id',
    'name': name,
    'barcode': bc,
    'sellPrice': price,
    'qty': qty,
    'variantKind': kind,
    'stockBaseKind': weight,
  });
  await p(1, 'زيت كاسترول 5W-30', qty: 4, price: 32000);
  await p(2, 'فلتر هواء', bc: '', qty: 2.4);
  await p(3, 'بيبسي', bc: '6281000000013', price: 500, qty: 48);
  await p(4, 'عائلة كاسترول', kind: 2); // أم عائلة الزيت: لا تظهر
  await p(5, 'جبن', weight: 1, qty: 3.5, price: 9000);
  await p(6, 'منتج قديم', bc: 'P0100000006');
  await db.insert('product_oil_grades', {
    'parentProductId': 4,
    'viscosity': '5W-30',
    'linkedProductId': 1,
  });
  return db;
}

Future<void> _loadFonts() async {
  final loader = FontLoader('Tajawal');
  for (final f in [
    'assets/fonts/Tajawal-Regular.ttf',
    'assets/fonts/Tajawal-Bold.ttf',
  ]) {
    loader.addFont(
      Future.value(ByteData.sublistView(File(f).readAsBytesSync())),
    );
  }
  await loader.load();
}

/// للصور: `SHOTS_DIR=/path flutter test <file>`.
void main() {
  setUpAll(_loadFonts);
  late Database db;
  late BarcodeLabelRepository repo;

  setUp(() async {
    BarcodeLabelRepository.syncEnabled = false;
    db = await _openDb();
    repo = BarcodeLabelRepository(db: () async => db);
  });
  tearDown(() => db.close());

  test('الرمز الداخلي: رقمي، 13 رقماً، يبدأ بـ 2، وثابت لنفس المعرّف', () {
    final a = InternalEan13.forGlobalId('g-1');
    expect(a, hasLength(13));
    expect(a, startsWith('2'));
    expect(InternalEan13.isValid(a), isTrue);
    expect(InternalEan13.forGlobalId('g-1'), a);
    expect(InternalEan13.forGlobalId('g-1', salt: 1), isNot(a));
    expect(BarcodeLabelRepository.isInternalCode(a), isTrue);
    expect(BarcodeLabelRepository.isInternalCode('P0100000006'), isTrue);
    expect(BarcodeLabelRepository.isInternalCode('6281000000013'), isFalse);
  });

  test(
    'بلا باركود: بلا أم العائلة، ومع اللزوجة، والقديم P يُعد بلا باركود',
    () async {
      final l = await repo.list(LabelTab.missing);
      expect(l.map((e) => e.id).toSet(), {1, 2, 5, 6});
      expect(l.firstWhere((e) => e.id == 1).spec, '5W-30');
      final all = await repo.list(LabelTab.all);
      expect(all.map((e) => e.id), isNot(contains(4)));
      expect(all, hasLength(5));
    },
  );

  test(
    'العدد المقترح: كمية المخزون مقرّبة لأعلى، ومنتج الوزن ملصق واحد',
    () async {
      final all = {for (final p in await repo.list(LabelTab.all)) p.id: p};
      expect(all[1]!.suggestedCopies, 4);
      expect(all[2]!.suggestedCopies, 3);
      expect(all[3]!.suggestedCopies, 48);
      expect(all[5]!.suggestedCopies, 1);
    },
  );

  test(
    'withCodes لا يحفظ شيئاً، وmarkPrinted يثبّت الرمز ويسجّل السعر',
    () async {
      final picked = (await repo.list(
        LabelTab.missing,
      )).where((p) => p.id == 1 || p.id == 2).toList();
      final coded = await repo.withCodes(picked);
      expect(coded.every((p) => InternalEan13.isValid(p.barcode)), isTrue);
      final before = await db.query('products', where: 'id = 1');
      expect(before.first['barcode'], isNull);

      await repo.markPrinted(coded);
      final after = await db.query('products', where: 'id = 1');
      expect(
        after.first['barcode'],
        coded.firstWhere((p) => p.id == 1).barcode,
      );
      final missing = await repo.list(LabelTab.missing);
      expect(missing.map((e) => e.id), isNot(contains(1)));
      expect(missing.map((e) => e.id), isNot(contains(2)));
    },
  );

  test('تغيّر سعره: يظهر بعد تعديل السعر، ويختفي بعد إعادة الطباعة', () async {
    final p3 = (await repo.list(LabelTab.all)).firstWhere((p) => p.id == 3);
    await repo.markPrinted([p3]);
    expect(await repo.list(LabelTab.priceChanged), isEmpty);
    await db.update('products', {'sellPrice': 750}, where: 'id = 3');
    final changed = await repo.list(LabelTab.priceChanged);
    expect(changed.single.id, 3);
    expect(changed.single.printedPrice, 500);
    await repo.markPrinted(changed);
    expect(await repo.list(LabelTab.priceChanged), isEmpty);
    // باركود المصنع لا يُمس.
    final row = await db.query('products', where: 'id = 3');
    expect(row.first['barcode'], '6281000000013');
  });

  test('رمز مستخدم في المحل لا يتكرر', () async {
    final taken = InternalEan13.forGlobalId('g-2');
    await db.update('products', {'barcode': taken}, where: 'id = 3');
    final p2 = (await repo.list(LabelTab.all)).firstWhere((p) => p.id == 2);
    final coded = await repo.withCodes([p2]);
    expect(coded.single.barcode, isNot(taken));
    expect(InternalEan13.isValid(coded.single.barcode), isTrue);
  });

  for (final dark in [false, true]) {
    for (final width in [360.0, 1280.0]) {
      testWidgets('الشاشة: ${dark ? 'داكن' : 'فاتح'} $width بلا فيضان', (
        t,
      ) async {
        SharedPreferences.setMockInitialValues({});
        t.view.physicalSize = Size(width, 800);
        t.view.devicePixelRatio = 1;
        addTearDown(t.view.reset);
        await t.runAsync(() async {
          await t.pumpWidget(
            MaterialApp(
              theme: ThemeData(
                brightness: dark ? Brightness.dark : Brightness.light,
                fontFamily: 'Tajawal',
                colorSchemeSeed: const Color(0xFF1565C0),
              ),
              home: RepaintBoundary(
                key: const ValueKey('shot'),
                child: BarcodeLabelsScreen(repository: repo),
              ),
            ),
          );
          await Future<void>.delayed(const Duration(milliseconds: 300));
        });
        await t.pump();
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)),
        );
        await t.pump();

        expect(find.text('بلا باركود (4)'), findsOneWidget);
        expect(find.byKey(const ValueKey('labels-row-1')), findsOneWidget);
        expect(find.byKey(const ValueKey('labels-row-3')), findsNothing);

        await t.tap(find.byKey(const ValueKey('labels-select-all')));
        await t.pump();
        // 4 + 3 + 1 + 1 (منتج 6 كميته 3 → 3)
        expect(find.text('4 منتج · 11 ملصق'), findsOneWidget);

        await t.tap(find.byKey(const ValueKey('labels-row-2')));
        await t.pump();
        expect(find.text('3 منتج · 8 ملصق'), findsOneWidget);
        final dir = Platform.environment['SHOTS_DIR'];
        if (dir != null) {
          await t.pump(const Duration(milliseconds: 400));
          await t.runAsync(() async {
            final b = t.renderObject<RenderRepaintBoundary>(
              find.byKey(const ValueKey('shot')),
            );
            final im = await b.toImage();
            final png = await im.toByteData(format: ui.ImageByteFormat.png);
            File('$dir/labels_${dark ? 'dark' : 'light'}_${width.toInt()}.png')
              ..createSync(recursive: true)
              ..writeAsBytesSync(png!.buffer.asUint8List());
          });
        }

        await t.tap(find.byKey(const ValueKey('labels-tab-all')));
        for (var i = 0; i < 5; i++) {
          await t.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)),
          );
          await t.pump();
        }
        expect(find.byKey(const ValueKey('labels-row-3')), findsOneWidget);
        // الاختيار يبقى عند تغيير التبويب.
        expect(find.text('3 منتج · 8 ملصق'), findsOneWidget);
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox());
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 200)),
        );
      });
    }
  }
}
