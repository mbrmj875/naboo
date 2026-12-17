import 'dart:io';
import 'dart:ui' as ui;

import 'package:naboo/printing/barcode_label.dart';
import 'package:naboo/printing/barcode_label_printer.dart';
import 'package:naboo/printing/car_sticker.dart';
import 'package:naboo/printing/car_sticker_printer.dart';
import 'package:naboo/printing/label_commands.dart';
import 'package:naboo/printing/printer_connection.dart';
import 'package:naboo/printing/receipt_model.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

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
  await _font('Rubik', ['$r/Rubik-Regular.ttf', '$r/Rubik-Bold.ttf']);
}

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

/// كل بكسل أسود أو أبيض كما تطبعه الطابعة الحرارية (الشعار يبقى رمادياً هنا).
Future<ui.Image> _mono(ui.Image img, ui.Rect? keep) async {
  final bd = (await img.toByteData())!;
  final px = bd.buffer.asUint8List();
  for (var y = 0; y < img.height; y++) {
    for (var x = 0; x < img.width; x++) {
      if (keep != null && keep.contains(ui.Offset(x + .5, y + .5))) continue;
      final i = (y * img.width + x) * 4;
      final lum = px[i] * .3 + px[i + 1] * .59 + px[i + 2] * .11;
      final v = lum < 140 ? 0 : 255;
      px[i] = px[i + 1] = px[i + 2] = v;
      px[i + 3] = 255;
    }
  }
  final buf = await ui.ImmutableBuffer.fromUint8List(px);
  final desc = ui.ImageDescriptor.raw(
    buf,
    width: img.width,
    height: img.height,
    pixelFormat: ui.PixelFormat.rgba8888,
  );
  final codec = await desc.instantiateCodec();
  return (await codec.getNextFrame()).image;
}

ui.Paragraph _cap(String t, double size, double width) {
  final b =
      ui.ParagraphBuilder(
          ui.ParagraphStyle(
            textDirection: ui.TextDirection.rtl,
            textAlign: ui.TextAlign.right,
            fontFamily: 'Cairo',
            fontSize: size,
          ),
        )
        ..pushStyle(
          ui.TextStyle(
            color: const ui.Color(0xFF333333),
            fontFamily: 'Cairo',
            fontFamilyFallback: const ['Rubik', 'Tajawal'],
          ),
        )
        ..addText(t);
  return b.build()..layout(ui.ParagraphConstraints(width: width));
}

const _sample = BarcodeLabelData(
  name: 'زيت محرك كاسترول EDGE فل سنثتك',
  spec: '5W-30 · 4 لتر',
  price: 32000,
  barcode: '2000100002310',
  storeName: 'مركز البصرة للزيوت',
);

void main() {
  setUpAll(_loadFonts);

  test('الرمز الداخلي EAN-13 يبدأ بـ 2 ورقم التحقق صحيح', () {
    final c = InternalEan13.forProduct(tenantId: 1, productId: 231);
    expect(c, hasLength(13));
    expect(c.startsWith('20001'), isTrue);
    expect(InternalEan13.isValid(c), isTrue);
    expect(InternalEan13.isValid('4006381333931'), isTrue); // رمز حقيقي معروف
    expect(InternalEan13.isValid('4006381333932'), isFalse);
    expect(InternalEan13.isValid('P0100000231'), isFalse);
  });

  test('الباركود: خط بعدد صحيح من النقاط وفراغ صامت كافٍ', () {
    final ean = BarcodeFit.measure('4006381333931', 46 * 8);
    expect(ean.modules, 95);
    expect(ean.moduleDots, 3); // (95 + 20) × 3 = 345 ≤ 368
    expect(ean.totalDots, lessThanOrEqualTo(46 * 8));
    final small = BarcodeFit.measure('4006381333931', 34 * 8);
    expect(small.moduleDots, 2);
    expect(small.weak, isFalse);
    final tiny = BarcodeFit.measure('ABCDEFGHIJKLMNOPQRST', 20 * 8);
    expect(tiny.fits, isFalse);
  });

  test('السعر بفواصل الآلاف، والوزن بالكيلو', () {
    expect(_sample.priceText, '32,000 د.ع');
    expect(
      const BarcodeLabelData(
        name: 'x',
        barcode: '1',
        price: 1500,
        byWeight: true,
      ).priceText,
      '1,500 د.ع/كغم',
    );
  });

  test('كل تصميم يُرسم بكل مقاس بنقاط الطابعة', () async {
    final logo = await _shopLogo();
    for (final style in BarcodeLabelStyle.values) {
      for (final (w, h) in _sizes) {
        final r = await BarcodeLabelRenderer.render(
          BarcodeLabelData(
            name: _sample.name,
            spec: _sample.spec,
            price: _sample.price,
            barcode: _sample.barcode,
            storeName: _sample.storeName,
            logoBytes: logo,
          ),
          BarcodeLabelDesign(style: style, widthMm: w, heightMm: h),
        );
        expect(r.width, (w * 8).round());
        expect(r.height, (h * 8).round());
        r.dispose();
      }
    }
  });

  test('التصميم يُحفظ في قوالب المحل بلا المقاس، والافتراضي «السعر بارز»', () {
    expect(const BarcodeLabelDesign().style, BarcodeLabelStyle.priceTag);
    expect(
      const ReceiptTemplates({}).barcodeLabelDesign,
      const BarcodeLabelDesign(),
    );
    const d = BarcodeLabelDesign(
      style: BarcodeLabelStyle.band,
      showPrice: false,
      widthMm: 40,
    );
    final raw = const ReceiptTemplates({
      '_sticker': 1,
    }).withBarcodeLabelDesign(d);
    expect(raw['_sticker'], 1);
    final back = ReceiptTemplates(raw).barcodeLabelDesign;
    expect(back.style, BarcodeLabelStyle.band);
    expect(back.showPrice, isFalse);
    expect(back.widthMm, 50); // المقاس من ورق الجهاز لا من المحل.
    expect(
      BarcodeLabelDesign.fromJson({'style': 'xyz'}).style,
      BarcodeLabelStyle.priceTag,
    );
  });

  test('ورق الجهاز: حدود وخطوة نصف مليمتر وحفظ محلي', () async {
    SharedPreferences.setMockInitialValues({});
    final p = BarcodeLabelPaper.fromJson({
      'w': 500,
      'h': 3,
      'row': 9,
      'gap': 2.3,
    });
    expect(p.widthMm, BarcodeLabelPaper.maxMm);
    expect(p.heightMm, BarcodeLabelPaper.minMm);
    expect(p.perRow, 3);
    expect(p.columnGapMm, 2.5);
    const two = BarcodeLabelPaper(widthMm: 40, heightMm: 30, perRow: 2);
    expect(two.rowWidthMm, 82);
    expect(two.rowDims.widthDots, 656);
    await two.save();
    expect(await BarcodeLabelPaper.load(), two);
    expect(const BarcodeLabelPaper(widthMm: 41).isPreset, isFalse);
  });

  test('الصفوف: الملصقات تُرتَّب بعرض الصف والمتطابقة تُجمع', () {
    List<String> r(List<int> c, int n) => [
      for (final x in BarcodeLabelPrinter.rows(c, n)) '${x.items}×${x.repeat}',
    ];
    expect(r([3], 1), ['[0]×3']);
    expect(r([4, 3], 2), ['[0, 0]×2', '[1, 1]×1', '[1]×1']);
    expect(r([1, 1, 1], 3), ['[0, 1, 2]×1']);
    expect(BarcodeLabelPrinter.rows([0, 0], 2), isEmpty);
  });

  test('صفحة الصف: الملصق الثاني بعد العرض والفراغ بالضبط', () {
    final a = LabelPage.blank(16, 8);
    // نقطة سوداء أعلى يسار كل ملصق.
    a.bits[0] = 0x80;
    const paper = BarcodeLabelPaper(
      widthMm: 2,
      heightMm: 1,
      perRow: 2,
      columnGapMm: 1,
    );
    final row = BarcodeLabelPrinter.rowPage([a], [0, 0], paper);
    expect(row.width, 40);
    expect(row.height, 8);
    expect(row.isBlack(0, 0), isTrue);
    expect(row.isBlack(24, 0), isTrue); // (2 + 1) مم × 8
    expect(row.isBlack(16, 0), isFalse);
  });

  test(
    'الطباعة: أوامر TSPL بمقاس الصف، تُرسل على دفعات بلا أي إنترنت',
    () async {
      final sent = <List<int>>[];
      final old = CarStickerPrinter.sendBytes;
      CarStickerPrinter.sendBytes = (_, b) async => sent.add(b);
      addTearDown(() => CarStickerPrinter.sendBytes = old);
      const conn = LabelPrinterConnection(
        type: PrinterType.lan,
        lanHost: '192.168.1.9',
        language: PrinterLanguage.tspl,
      );
      const paper = BarcodeLabelPaper(widthMm: 40, heightMm: 30, perRow: 2);
      final progress = <int>[];
      final r = await BarcodeLabelPrinter.print(
        [
          const BarcodeLabelJob(_sample, 30),
          const BarcodeLabelJob(
            BarcodeLabelData(name: 'فلتر', barcode: 'P0100000007', price: 5000),
            1,
          ),
        ],
        const BarcodeLabelDesign(),
        paper,
        conn,
        onProgress: (n, _) => progress.add(n),
      );
      expect(r.ok, isTrue);
      final all = String.fromCharCodes(sent.expand((e) => e));
      expect(all, contains('SIZE 82 mm,30 mm'));
      // 30 نسخة بصفين = صف واحد ×15، ثم صف فيه الفلتر وحده.
      expect(all, contains('PRINT 1,15'));
      expect(progress, isNotEmpty);
    },
  );

  test('أكثر من 20 نسخة للصفحة تُقسم ولا تضيع', () async {
    const conn = LabelPrinterConnection(
      type: PrinterType.lan,
      lanHost: '192.168.1.9',
      language: PrinterLanguage.tspl,
    );
    final chunks = await BarcodeLabelPrinter.commandChunks(
      [const BarcodeLabelJob(_sample, 45)],
      const BarcodeLabelDesign(),
      const BarcodeLabelPaper(),
      conn,
    );
    final all = String.fromCharCodes(chunks.expand((e) => e));
    expect('PRINT 1,20'.allMatches(all).length, 2);
    expect(all, contains('PRINT 1,5'));
  });

  test('بلا طابعة ملصقات: رسالة واضحة ولا إرسال', () async {
    final r = await BarcodeLabelPrinter.print(
      [const BarcodeLabelJob(_sample, 1)],
      const BarcodeLabelDesign(),
      const BarcodeLabelPaper(),
      const LabelPrinterConnection(),
    );
    expect(r.ok, isFalse);
    expect(r.message, contains('طابعة ملصقات'));
  });

  test('لقطات التصاميم', () async {
    final out = Directory('docs/specs/barcode_labels_shots')
      ..createSync(recursive: true);
    final logo = await _shopLogo();
    const z = 3.0; // كل نقطة طابعة = 3 بكسل، بلا تنعيم.
    const gap = 60.0;
    for (final style in BarcodeLabelStyle.values) {
      final rows = [_sizes.sublist(0, 3), _sizes.sublist(3)];
      final rowW = rows
          .map((r) => r.fold<double>(0, (a, e) => a + e.$1 * 8 * z + gap))
          .reduce((a, b) => a > b ? a : b);
      final rowH = rows
          .map(
            (r) => r.map((e) => e.$2 * 8 * z).reduce((a, b) => a > b ? a : b),
          )
          .toList();
      final W = rowW + gap;
      final H = 150 + rowH[0] + rowH[1] + 2 * 90 + gap;
      final rec = ui.PictureRecorder();
      final c = ui.Canvas(rec);
      c.drawRect(
        ui.Rect.fromLTWH(0, 0, W, H),
        ui.Paint()..color = const ui.Color(0xFFE9EBEF),
      );
      c.drawParagraph(
        _cap('${style.label}: ${style.hint}', 46, W - 2 * gap),
        const ui.Offset(gap, 40),
      );
      var y = 150.0;
      for (var ri = 0; ri < rows.length; ri++) {
        var x = W - gap;
        for (final (w, h) in rows[ri]) {
          final r = await BarcodeLabelRenderer.render(
            BarcodeLabelData(
              name: _sample.name,
              spec: _sample.spec,
              price: _sample.price,
              barcode: _sample.barcode,
              storeName: _sample.storeName,
              logoBytes: logo,
            ),
            BarcodeLabelDesign(style: style, widthMm: w, heightMm: h),
          );
          final m = await _mono(r.image, r.logoRect);
          final lw = w * 8 * z;
          final lh = h * 8 * z;
          x -= lw;
          final cap = _cap('\u2066${_n(w)} × ${_n(h)}\u2069 مم', 34, lw);
          c.drawParagraph(cap, ui.Offset(x, y));
          final dst = ui.Rect.fromLTWH(x, y + 60, lw, lh);
          c.drawRRect(
            ui.RRect.fromRectAndRadius(
              dst.inflate(6),
              const ui.Radius.circular(14),
            ),
            ui.Paint()..color = const ui.Color(0x22000000),
          );
          c.drawImageRect(
            m,
            ui.Rect.fromLTWH(0, 0, m.width.toDouble(), m.height.toDouble()),
            dst,
            ui.Paint()..filterQuality = ui.FilterQuality.none,
          );
          x -= gap;
          r.dispose();
        }
        y += rowH[ri] + 90;
      }
      final img = await rec.endRecording().toImage(W.ceil(), H.ceil());
      final png = await img.toByteData(format: ui.ImageByteFormat.png);
      File(
        '${out.path}/${style.index + 1}_${style.name}.png',
      ).writeAsBytesSync(png!.buffer.asUint8List());
    }
  }, skip: Platform.environment['SHOTS'] != '1');

  test('العبارة اللاتينية تبقى بترتيبها داخل السطر العربي', () {
    expect(
      BarcodeLabelRenderer.isolateLatin('MOBILX – 20W50'),
      '\u2066MOBILX – 20W50\u2069',
    );
    expect(
      BarcodeLabelRenderer.isolateLatin('زيت كاسترول EDGE فل'),
      'زيت كاسترول \u2066EDGE\u2069 فل',
    );
    expect(
      BarcodeLabelRenderer.isolateLatin('5W-30 · 4 لتر'),
      '\u20665W-30\u2069 · 4 لتر',
    );
  });
}

const _sizes = <(double, double)>[
  (50, 30),
  (40, 30),
  (38, 25),
  (60, 40),
  (30, 50),
];

String _n(double v) =>
    v == v.roundToDouble() ? '${v.toInt()}' : v.toStringAsFixed(1);
