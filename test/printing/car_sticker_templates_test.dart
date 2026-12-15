import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:naboo/printing/car_sticker.dart';
import 'package:naboo/printing/car_sticker_printer.dart';
import 'package:naboo/printing/car_sticker_templates.dart';
import 'package:naboo/printing/escpos_raster.dart';
import 'package:naboo/printing/label_commands.dart';
import 'package:naboo/printing/receipt_design.dart';

/// قوالب ملصق السيارة الـ25: كل قالب بكل مقاس، ملوناً وأسود وأبيض.
///
/// لحفظ صور المراجعة: `STICKER_SHOTS_DIR=/path flutter test <file>`.
Future<void> _font(String family, List<String> files) async {
  final loader = FontLoader(family);
  for (final f in files) {
    loader.addFont(
      Future.value(ByteData.sublistView(File(f).readAsBytesSync())),
    );
  }
  await loader.load();
}

Future<void> _loadFonts() async {
  const r = 'assets/fonts/restaurant';
  await _font('Tajawal', [
    'assets/fonts/Tajawal-Regular.ttf',
    'assets/fonts/Tajawal-Bold.ttf',
  ]);
  await _font('Cairo', ['$r/Cairo-Regular.ttf', '$r/Cairo-Bold.ttf']);
  await _font('Amiri', ['$r/Amiri-Regular.ttf', '$r/Amiri-Bold.ttf']);
  await _font('Rubik', ['$r/Rubik-Regular.ttf', '$r/Rubik-Bold.ttf']);
  await _font('NabooHandEn', ['assets/fonts/brand/Caveat-Bold.ttf']);
  await _font('NabooHandAr', ['assets/fonts/brand/ArefRuqaa-Bold.ttf']);
}

/// شعار محل تجريبي: دائرة خضراء وفيها قطرة زيت.
Future<Uint8List> _shopLogo() async {
  final rec = ui.PictureRecorder();
  final c = ui.Canvas(rec);
  const s = 256.0;
  c.drawCircle(
    const ui.Offset(s / 2, s / 2),
    s / 2,
    ui.Paint()..color = const ui.Color(0xFF0B6E4F),
  );
  final drop = ui.Path()
    ..moveTo(s / 2, s * 0.18)
    ..quadraticBezierTo(s * 0.78, s * 0.55, s / 2, s * 0.82)
    ..quadraticBezierTo(s * 0.22, s * 0.55, s / 2, s * 0.18)
    ..close();
  c.drawPath(drop, ui.Paint()..color = const ui.Color(0xFFF2C14E));
  final img = await rec.endRecording().toImage(s.toInt(), s.toInt());
  final bytes = await img.toByteData(format: ui.ImageByteFormat.png);
  return bytes!.buffer.asUint8List();
}

void main() {
  setUpAll(_loadFonts);

  test('المقاس الآخر يُحفظ ويُقيَّد بحدود معقولة', () {
    final d = const CarStickerDesign(
      size: StickerSize.custom,
    ).copyWith(customWidthMm: 300, customHeightMm: 5);
    expect(d.dims.widthMm, StickerDims.maxWidthMm);
    expect(d.dims.heightMm, StickerDims.minMm);
    expect(CarStickerDesign.fromJson(d.toJson()), d);
    expect(
      const CarStickerDesign(size: StickerSize.roll80).dims.paperWidth,
      80,
    );
  });

  test('القالب يُحفظ ويُقرأ، ويُزال', () {
    final d = const CarStickerDesign().copyWith(
      template: StickerTemplate.fmSeal,
      caption: 'شكراً لثقتكم',
    );
    final back = CarStickerDesign.fromJson(d.toJson());
    expect(back.template, StickerTemplate.fmSeal);
    expect(back, d);
    expect(d.copyWith(clearTemplate: true).template, isNull);
    expect(CarStickerDesign.fromJson({'template': 'zz'}).template, isNull);
  });

  test('25 قالباً في أربع مجموعات', () {
    expect(StickerTemplate.values.length, 25);
    for (final g in StickerGroup.values) {
      expect(StickerTemplate.values.where((t) => t.group == g), isNotEmpty);
    }
  });

  for (final t in StickerTemplate.values) {
    testWidgets('${t.number} ${t.name}', (tester) async {
      await tester.runAsync(() async {
        final data = CarStickerData(
          url: CarStickerData.sampleUrl,
          storeName: 'مركز البصرة لتبديل الزيوت',
          plate: CarStickerData.samplePlate,
          logoBytes: await _shopLogo(),
        );
        final dir = Platform.environment['STICKER_SHOTS_DIR'];
        // كل المقاسات، ومقاس آخر طولي (40 × 70).
        for (final size in StickerSize.values) {
          final d = CarStickerDesign(
            template: t,
            size: size,
            customWidthMm: 40,
            customHeightMm: 70,
          );
          // الطباعة الحرارية: المقاس بالضبط، وفيه حبر، وتتحول لأوامر.
          final mono = await CarStickerRenderer.render(data, d);
          expect(mono.width, d.dims.widthDots);
          expect(mono.height, d.dims.heightDots);
          final bmp = await MonoBitmap.fromRendered(mono);
          var black = 0;
          for (var y = 0; y < bmp.height; y++) {
            for (var x = 0; x < bmp.width; x++) {
              if (bmp.isBlack(x, y)) black++;
            }
          }
          expect(black, greaterThan(bmp.width * bmp.height ~/ 30));
          final tspl = await CarStickerPrinter.commands(
            mono,
            d,
            PrinterLanguage.tspl,
          );
          final pages = LabelCommands.decodeTspl(tspl);
          expect(pages.single.width, bmp.width);
          if (dir != null) {
            final base =
                '$dir/${t.number.toString().padLeft(2, '0')}_'
                '${t.name}_${size.name}';
            File('${base}_mono.png')
              ..createSync(recursive: true)
              ..writeAsBytesSync(await mono.pngBytes());
            final color = await CarStickerRenderer.render(
              data,
              d,
              scale: 4,
              monochrome: false,
            );
            File('${base}_color.png').writeAsBytesSync(await color.pngBytes());
            color.dispose();
          }
          mono.dispose();
        }
      });
    });
  }

  testWidgets('بلا شعار محل وبلا سطر حر', (tester) async {
    await tester.runAsync(() async {
      for (final t in StickerTemplate.values) {
        final r = await CarStickerRenderer.render(
          const CarStickerData(
            url: CarStickerData.sampleUrl,
            storeName: '',
            plate: '',
          ),
          CarStickerDesign(
            template: t,
            size: t.size,
            showCaption: false,
            palette: const ReceiptPalette(),
          ),
        );
        expect(r.width, CarStickerDesign(size: t.size).dims.widthDots);
        r.dispose();
      }
    });
  });
}
