import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/printing/car_sticker.dart';
import 'package:naboo/printing/car_sticker_printer.dart';
import 'package:naboo/printing/escpos_raster.dart';
import 'package:naboo/printing/label_commands.dart';
import 'package:naboo/printing/printer_connection.dart';
import 'package:naboo/printing/receipt_design.dart';
import 'package:naboo/printing/receipt_model.dart';
import 'package:naboo/printing/receipt_printer.dart';
import 'package:naboo/printing/receipt_renderer.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// ملصق السيارة: التصميم، والرسم بكل الأشكال والمقاسات، وأوامر اللغات الثلاث.
///
/// لحفظ صور المراجعة: `STICKER_SHOTS_DIR=/path flutter test <file>`.
Future<void> _loadFonts() async {
  final loader = FontLoader('Tajawal');
  for (final f in ['Tajawal-Regular.ttf', 'Tajawal-Bold.ttf']) {
    loader.addFont(
      Future.value(
        ByteData.sublistView(File('assets/fonts/$f').readAsBytesSync()),
      ),
    );
  }
  await loader.load();
}

const _data = CarStickerData(
  url: CarStickerData.sampleUrl,
  storeName: 'مركز البصرة لتبديل الزيوت',
  plate: CarStickerData.samplePlate,
);

bool _has(List<int> d, List<int> key) {
  outer:
  for (var i = 0; i <= d.length - key.length; i++) {
    for (var k = 0; k < key.length; k++) {
      if (d[i + k] != key[k]) continue outer;
    }
    return true;
  }
  return false;
}

void main() {
  setUpAll(_loadFonts);

  group('التصميم', () {
    test('يُحفظ ويُقرأ كما هو مع قوالب المحل', () {
      final d = const CarStickerDesign().copyWith(
        size: StickerSize.s60x40,
        layout: StickerLayout.banner,
        qrStyle: ReceiptQrStyle.dotsRounded,
        showLogo: false,
        caption: 'سجل سيارتك',
        palette: const ReceiptPalette(accent: 0xFF0A7A3E),
      );
      final raw = const ReceiptTemplates({}).withStickerDesign(d);
      expect(ReceiptTemplates(raw).stickerDesign, d);
      // لا يمسّ تصميم الإيصال.
      expect(raw.containsKey('_design'), isFalse);
    });

    test('قيم ناقصة أو غريبة تعود للافتراضي', () {
      final d = CarStickerDesign.fromJson({'size': 'xx', 'layout': 7});
      expect(d.size, StickerSize.s50x30);
      expect(d.layout, StickerLayout.qrSide);
      expect(d.showPlate, isTrue);
      expect(d.caption, CarStickerDesign.defaultCaption);
    });

    test('سطر الدعوة لا يتجاوز الحد', () {
      final d = const CarStickerDesign().copyWith(caption: 'أ' * 200);
      expect(d.caption.length, CarStickerDesign.maxCaption);
    });
  });

  group('الرسم', () {
    for (final size in StickerSize.values) {
      for (final layout in StickerLayout.values) {
        testWidgets('${size.name} · ${layout.name}', (tester) async {
          await tester.runAsync(() async {
            final d = CarStickerDesign(size: size, layout: layout);
            final r = await CarStickerRenderer.render(_data, d);
            expect(r.width, d.dims.widthDots);
            expect(r.height, d.dims.heightDots);
            final bmp = await MonoBitmap.fromRendered(r);
            var black = 0;
            for (var y = 0; y < bmp.height; y++) {
              for (var x = 0; x < bmp.width; x++) {
                if (bmp.isBlack(x, y)) black++;
              }
            }
            // فيه رمز وكتابة، وليس صفحة سوداء.
            expect(black, greaterThan(bmp.width * bmp.height * 0.08));
            expect(black, lessThan(bmp.width * bmp.height * 0.75));
            final dir = Platform.environment['STICKER_SHOTS_DIR'];
            if (dir != null) {
              File('$dir/${size.name}_${layout.name}.png')
                ..createSync(recursive: true)
                ..writeAsBytesSync(await r.pngBytes());
              final c = await CarStickerRenderer.render(
                _data,
                d.copyWith(
                  palette: const ReceiptPalette(
                    accent: 0xFF0B5D8C,
                    ink: 0xFF14213D,
                    extra: {ReceiptColorSlot.qr: 0xFF0B5D8C},
                  ),
                ),
                scale: 3,
                monochrome: false,
              );
              File(
                '$dir/${size.name}_${layout.name}_color.png',
              ).writeAsBytesSync(await c.pngBytes());
              c.dispose();
            }
            r.dispose();
          });
        });
      }
    }
  });

  // صور ما يصل الطابعة بعد فك أوامرها (TSPL)، لكل شكل رمز على أصغر ملصق،
  // لفحصها بقارئ QR خارجي. تعمل فقط مع STICKER_SHOTS_DIR.
  testWidgets('صور ما يصل الطابعة لكل شكل رمز', (tester) async {
    final dir = Platform.environment['STICKER_SHOTS_DIR'];
    if (dir == null) return;
    await tester.runAsync(() async {
      for (final q in ReceiptQrStyle.values) {
        for (final size in [StickerSize.s40x30, StickerSize.s50x30]) {
          final d = CarStickerDesign(size: size, qrStyle: q);
          final r = await CarStickerRenderer.render(_data, d);
          final bytes = await CarStickerPrinter.commands(
            r,
            d,
            PrinterLanguage.tspl,
          );
          r.dispose();
          final page = LabelCommands.decodeAny(bytes).single;
          File('$dir/printed/${size.name}_${q.name}.pbm')
            ..createSync(recursive: true)
            ..writeAsBytesSync([
              ...'P4\n${page.width} ${page.height}\n'.codeUnits,
              ...page.bits,
            ]);
        }
      }
    });
  });

  group('أوامر الطابعة', () {
    Future<(MonoBitmap, Uint8List)> build(
      PrinterLanguage lang,
      StickerSize size,
    ) async {
      final d = CarStickerDesign(size: size);
      final r = await CarStickerRenderer.render(_data, d);
      final bmp = await MonoBitmap.fromRendered(r);
      final bytes = await CarStickerPrinter.commands(r, d, lang, copies: 2);
      r.dispose();
      return (bmp, bytes);
    }

    void same(LabelPage page, MonoBitmap bmp) {
      expect(page.width, bmp.width);
      expect(page.height, bmp.height);
      expect(page.bits, bmp.bits);
    }

    testWidgets('TSPL: المقاس والفراغ والصورة نقطةً بنقطة', (tester) async {
      await tester.runAsync(() async {
        final (bmp, bytes) = await build(
          PrinterLanguage.tspl,
          StickerSize.s50x30,
        );
        final text = String.fromCharCodes(bytes.take(80));
        expect(text, startsWith('SIZE 50 mm,30 mm\r\nGAP 2 mm,0 mm\r\n'));
        expect(
          String.fromCharCodes(bytes.skip(bytes.length - 20)),
          endsWith('PRINT 1,2\r\n'),
        );
        final pages = LabelCommands.decodeAny(bytes);
        expect(pages, hasLength(1));
        same(pages.single, bmp);
      });
    });

    testWidgets('TSPL للفافة 58: بلا فراغ', (tester) async {
      await tester.runAsync(() async {
        final (_, bytes) = await build(
          PrinterLanguage.tspl,
          StickerSize.roll58,
        );
        expect(
          String.fromCharCodes(bytes.take(40)),
          startsWith('SIZE 58 mm,40 mm\r\nGAP 0 mm,0 mm'),
        );
      });
    });

    testWidgets('ZPL: العرض والطول والصورة', (tester) async {
      await tester.runAsync(() async {
        final (bmp, bytes) = await build(
          PrinterLanguage.zpl,
          StickerSize.s60x40,
        );
        final text = String.fromCharCodes(bytes);
        expect(text, startsWith('^XA^PW480^LL320'));
        expect(text, endsWith('^PQ2^XZ'));
        same(LabelCommands.decodeAny(bytes).single, bmp);
      });
    });

    testWidgets('ESC/POS: ملصقان وبعد كل واحد تغذية الفراغ بالضبط', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final (bmp, bytes) = await build(
          PrinterLanguage.escpos,
          StickerSize.s40x30,
        );
        final pages = LabelCommands.decodeAny(bytes);
        expect(pages, hasLength(2));
        same(pages.first, bmp);
        // طابعة الوصل لا تعرف GS FF: خطوة الملصق = صورته + فراغ 2 مم.
        expect(bytes.sublist(bytes.length - 3), [0x1B, 0x4A, 16]);
        expect(_has(bytes, const [0x1D, 0x0C]), isFalse);
      });
    });

    testWidgets('ESC/POS بحسّاس الطابعة: GS FF كما كان', (tester) async {
      await tester.runAsync(() async {
        const d = CarStickerDesign(size: StickerSize.s40x30);
        final r = await CarStickerRenderer.render(_data, d);
        final bytes = await CarStickerPrinter.commands(
          r,
          d,
          PrinterLanguage.escpos,
          setup: const LabelPrinterConnection(media: LabelMedia.sensor),
        );
        r.dispose();
        expect(bytes.sublist(bytes.length - 2), [0x1D, 0x0C]);
      });
    });

    testWidgets('ESC/POS للفافة 58: بعرض الطابعة الصغيرة ثم قص', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final (bmp, bytes) = await build(
          PrinterLanguage.escpos,
          StickerSize.roll58,
        );
        expect(bmp.width, ReceiptPaper.mm58.dots);
        expect(bytes.sublist(bytes.length - 4), [0x1D, 0x56, 0x42, 0x00]);
      });
    });
  });

  group('اتجاه الملصق في الطابعة', () {
    LabelPage page() {
      // 16×8 بنقطة سوداء واحدة في (2,1).
      final p = LabelPage.blank(16, 8);
      p.bits[1 * p.bytesPerRow] = 0x80 >> 2;
      return p;
    }

    test('التدوير بأرباع دورة يحفظ النقطة ويقلب المقاس', () {
      final p = page();
      final r1 = p.rotated(1);
      expect((r1.width, r1.height), (8, 16));
      expect(r1.isBlack(8 - 1 - 1, 2), isTrue);
      final r2 = p.rotated(2);
      expect(r2.isBlack(16 - 1 - 2, 8 - 1 - 1), isTrue);
      final r3 = p.rotated(3);
      expect(r3.isBlack(1, 16 - 1 - 2), isTrue);
      final back = p.rotated(1).rotated(3);
      expect(back.bits, p.bits);
    });

    test('الإزاحة داخل الملصق نفسه، وما يخرج يُقص', () {
      final p = page();
      expect(p.shifted(3, 2).isBlack(5, 3), isTrue);
      expect(p.shifted(-5, 0).bits.every((b) => b == 0), isTrue);
    });

    test('رأس طابعة الوصل: الأضيق يتوسط، والأعرض يُصغَّر', () {
      final p = page();
      final wide = p.fittedToHead(32);
      expect(wide.width, 32);
      expect(wide.isBlack(2 + 8, 1), isTrue);
      final narrow = LabelPage.blank(64, 40).fittedToHead(32);
      expect((narrow.width, narrow.height), (32, 20));
    });

    testWidgets('TSPL مدوَّر 90°: مقاس اللفّة معكوس والصورة مدارة', (
      tester,
    ) async {
      await tester.runAsync(() async {
        const d = CarStickerDesign(size: StickerSize.s50x30);
        final r = await CarStickerRenderer.render(_data, d);
        final bmp = await MonoBitmap.fromRendered(r);
        final bytes = await CarStickerPrinter.commands(
          r,
          d,
          PrinterLanguage.tspl,
          setup: const LabelPrinterConnection(turns: 1, gapMm: 3),
        );
        r.dispose();
        expect(
          String.fromCharCodes(bytes.take(40)),
          startsWith('SIZE 30 mm,50 mm\r\nGAP 3 mm,0 mm'),
        );
        final got = LabelCommands.decodeAny(bytes).single;
        final want = LabelPage(bmp.width, bmp.height, bmp.bits).rotated(1);
        expect((got.width, got.height), (want.width, want.height));
        expect(got.bits, want.bits);
      });
    });

    testWidgets('ملصق القياس بمقاس الملصق وفيه رسم', (tester) async {
      await tester.runAsync(() async {
        const d = CarStickerDesign(size: StickerSize.s40x30);
        final r = await CarStickerRenderer.calibration(d);
        expect((r.width, r.height), (320, 240));
        final bmp = await MonoBitmap.fromRendered(r);
        r.dispose();
        expect(bmp.bits.any((b) => b != 0), isTrue);
      });
    });

    test('الضبط يُحفظ ويُقرأ بحدوده', () {
      final c = LabelPrinterConnection.fromJson({
        'type': 'bluetooth',
        'turns': 7,
        'media': 'gap',
        'gapMm': 50,
        'shiftXMm': -20,
        'shiftYMm': 1.5,
        'headMm': 48,
      });
      expect(c.turns, 3);
      expect(c.media, LabelMedia.gap);
      expect(c.gapMm, LabelPrinterConnection.maxGapMm);
      expect(c.shiftXMm, -LabelPrinterConnection.maxShiftMm);
      expect(c.shiftYMm, 1.5);
      expect(c.headMm, 48);
      final back = LabelPrinterConnection.fromJson(c.toJson());
      expect(back.toJson(), c.toJson());
      expect(LabelPrinterConnection.fromJson({'headMm': 50}).headMm, 0);
      final dims = const CarStickerDesign(size: StickerSize.s50x30).dims;
      expect(c.physicalFor(dims), (30.0, 50.0));
      expect(const LabelPrinterConnection().continuousFor(dims), isFalse);
      expect(
        const LabelPrinterConnection().continuousFor(
          const CarStickerDesign(size: StickerSize.roll58).dims,
        ),
        isTrue,
      );
    });
  });

  group('الطباعة', () {
    setUp(() => SharedPreferences.setMockInitialValues({}));

    test('طابعة الملصقات تُحفظ مستقلة عن طابعة الوصل', () async {
      const c = LabelPrinterConnection(
        type: PrinterType.lan,
        language: PrinterLanguage.zpl,
        lanHost: '192.168.1.50',
        lanPort: 9101,
      );
      await c.save();
      final back = await LabelPrinterConnection.load();
      expect(back.type, PrinterType.lan);
      expect(back.language, PrinterLanguage.zpl);
      expect(back.lanPort, 9101);
      expect((await PrinterConnection.load()).type, PrinterType.none);
    });

    test('بلا طابعة ملصقات: لا شيء يُرسل', () async {
      var sent = 0;
      CarStickerPrinter.sendBytes = (_, _) async => sent++;
      final r = await CarStickerPrinter.print(
        _data,
        const CarStickerDesign(),
        const LabelPrinterConnection(),
      );
      expect(r.outcome, PrintOutcome.notConfigured);
      expect(sent, 0);
    });

    testWidgets('طابعة شبكة: تصلها أوامر لغتها', (tester) async {
      await tester.runAsync(() async {
        Uint8List? got;
        LabelPrinterConnection? to;
        CarStickerPrinter.sendBytes = (c, b) async {
          to = c;
          got = b;
        };
        const conn = LabelPrinterConnection(
          type: PrinterType.lan,
          lanHost: '10.0.0.9',
        );
        final r = await CarStickerPrinter.print(
          _data,
          const CarStickerDesign(),
          conn,
        );
        expect(r.ok, isTrue);
        expect(to!.lanHost, '10.0.0.9');
        expect(String.fromCharCodes(got!.take(4)), 'SIZE');
      });
    });
  });
}
