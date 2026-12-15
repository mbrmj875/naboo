/// رسم قوالب ملصق السيارة الجاهزة ([StickerTemplate]).
///
/// أجزاء مشتركة: شعار نابو الحقيقي واسمه بالذهبي في الزاوية العلوية اليمنى،
/// بلاطة الرمز وفي وسطها شعار المحل، اللوحة، والسطر الحر في الأسفل.
/// في الأسود والأبيض (طابعة حرارية) يتحول كل سطح إلى أسود أو أبيض، وكل ما فوقه
/// إلى عكسه، وتُحذف الزخارف الباهتة.
library;
// ignore_for_file: library_private_types_in_public_api

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart' show TextAlign, TextDirection;
import 'package:flutter/services.dart' show rootBundle;

import 'car_sticker.dart';
import 'car_sticker_templates.dart';
import 'receipt_design.dart';
import 'receipt_renderer.dart';

/// شعار نابو (الدرع) بخلفية شفافة.
abstract final class NabooMark {
  static const asset = 'assets/images/naboo_mark.png';
  static Uint8List? _bytes;

  static Future<ui.Image?> load() async {
    try {
      _bytes ??= (await rootBundle.load(asset)).buffer.asUint8List();
      final codec = await ui.instantiateImageCodec(_bytes!, targetHeight: 200);
      return (await codec.getNextFrame()).image;
    } catch (_) {
      return null;
    }
  }
}

/// اسم نابو بخط اليد: Caveat للإنجليزي وAref Ruqaa (رقعة) للعربي.
const _brandEn = 'NabooHandEn';
const _brandAr = 'NabooHandAr';
const _sans = 'Cairo';
const _serif = 'Amiri';
const _num = 'Rubik';

// ألوان نابو.
const _blue = 0xFF1F4FA0;
const _gold = 0xFFE3B94B;
const _goldDeep = 0xFFB8892B;
const _charcoal = 0xFF1C1F26;
const _white = 0xFFFFFFFF;
const _muted = 0xFF5B6270;

enum _Div { line, double, diamond, dots, dashed, none }

enum _Plate { outline, pill, iraqi, racing, digits }

typedef _Piece = ({double h, void Function(ui.Canvas c, double y) draw});

class StickerTemplatePainter {
  StickerTemplatePainter(
    this.data,
    this.d,
    this.t,
    this.s,
    this.mono,
    this.mark,
  ) : w = d.dims.widthDots * s,
      h = d.dims.heightDots * s,
      mm = StickerSize.dotsPerMm * s * unitScale(d.dims);

  final CarStickerData data;
  final CarStickerDesign d;
  final StickerTemplate t;
  final double s;
  final bool mono;
  final ui.Image? mark;
  final double w;
  final double h;
  final double mm;
  ui.Rect? logoRect;

  /// معامل تكبير كل القياسات: الملصق الكبير يُرسم بالتصميم نفسه أكبر،
  /// والصغير جداً أصغر، فيبقى التصميم متوازناً بكل المقاسات.
  static double unitScale(StickerDims d) {
    final up = math.min(d.widthMm / 60, d.heightMm / 40);
    if (up >= 1) return math.min(up, 4);
    final down = math.min(d.widthMm / 40, d.heightMm / 30);
    return down >= 1 ? 1 : math.max(down, 0.6);
  }

  /// عرض الملصق وارتفاعه بوحدة التصميم (مم بعد التكبير).
  double get uw => w / mm;
  double get uh => h / mm;

  bool get tall => uh >= 39.5;

  /// مربع أو طولي: الرمز في الأعلى والكتابة تحته.
  bool get vertical => uw / uh < 1.15;

  double get belowBrand => pad + bh + 0.7 * mm;
  double get pad => (tall ? 2.0 : 1.7) * mm;
  double get bh => (tall ? 3.6 : 3.0) * mm;

  /// حجم الكتابة؛ يكبر قليلاً في الملصق العريض الكبير حيث المساحة واسعة.
  double get k =>
      d.textSize.scale *
      (tall && uw / uh > 1.8
          ? 1.25
          : uh / uw > 1.3
          ? 1.35
          : 1);

  String get store => d.showStoreName ? data.storeName.trim() : '';
  String get plateText => d.showPlate ? data.plate.trim() : '';
  String get caption => d.showCaption ? d.caption.trim() : '';
  double get capH => caption.isEmpty ? 0 : (tall ? 4.4 : 3.6) * mm;

  // ------------------------------------------------------------ الألوان

  static bool _dark(int c) => ui.Color(c).computeLuminance() < 0.42;

  /// لون سطح (خلفية، لوح، شريط).
  ui.Color surf(int c) =>
      mono ? ui.Color(_dark(c) ? 0xFF000000 : 0xFFFFFFFF) : ui.Color(c);

  /// لون شيء مرسوم فوق [on].
  ui.Color ink(int c, int on) =>
      mono ? ui.Color(_dark(on) ? 0xFFFFFFFF : 0xFF000000) : ui.Color(c);

  int goldOn(int surface) => _dark(surface) ? _gold : _goldDeep;

  // ------------------------------------------------------------ رسم أساسي

  void fill(ui.Canvas c, ui.Rect r, int color, {double radius = 0}) {
    final p = ui.Paint()..color = surf(color);
    radius > 0
        ? c.drawRRect(
            ui.RRect.fromRectAndRadius(r, ui.Radius.circular(radius)),
            p,
          )
        : c.drawRect(r, p);
  }

  void stroke(
    ui.Canvas c,
    ui.Rect r,
    int color,
    int on, {
    double width = 0.25,
    double radius = 0,
  }) {
    final p = ui.Paint()
      ..color = ink(color, on)
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = math.max(1, width * mm);
    radius > 0
        ? c.drawRRect(
            ui.RRect.fromRectAndRadius(r, ui.Radius.circular(radius)),
            p,
          )
        : c.drawRect(r, p);
  }

  void line(
    ui.Canvas c,
    ui.Offset a,
    ui.Offset b,
    int color,
    int on, {
    double width = 0.25,
  }) {
    c.drawLine(
      a,
      b,
      ui.Paint()
        ..color = ink(color, on)
        ..strokeWidth = math.max(1, width * mm),
    );
  }

  // ------------------------------------------------------------ الكتابة

  ui.Paragraph para(
    String text, {
    required double size,
    required double width,
    required ui.Color color,
    String family = _sans,
    bool bold = false,
    bool italic = false,
    TextAlign align = TextAlign.center,
    TextDirection dir = TextDirection.rtl,
    int maxLines = 1,
    double letter = 0,
  }) {
    final b =
        ui.ParagraphBuilder(
            ui.ParagraphStyle(
              textDirection: dir,
              textAlign: align,
              maxLines: maxLines,
              ellipsis: '…',
              fontFamily: family,
              fontSize: size,
              height: 1.12,
            ),
          )
          ..pushStyle(
            ui.TextStyle(
              color: color,
              fontFamily: family,
              fontFamilyFallback: const ['Cairo', 'Tajawal'],
              fontSize: size,
              letterSpacing: letter,
              fontStyle: italic ? ui.FontStyle.italic : ui.FontStyle.normal,
              fontWeight: bold ? ui.FontWeight.w700 : ui.FontWeight.w400,
            ),
          )
          ..addText(text);
    return b.build()..layout(ui.ParagraphConstraints(width: width));
  }

  /// أكبر خط حتى [size] يتسع في [width] (وفي [maxH] إن أُعطي) بلا قطع.
  ui.Paragraph fit(
    String text, {
    required double size,
    required double width,
    required ui.Color color,
    double? maxH,
    String family = _sans,
    bool bold = false,
    TextAlign align = TextAlign.center,
    TextDirection dir = TextDirection.rtl,
    int maxLines = 1,
    double letter = 0,
    double minSize = 1.3,
  }) {
    var sz = size;
    ui.Paragraph build() => para(
      text,
      size: sz,
      width: width,
      color: color,
      family: family,
      bold: bold,
      align: align,
      dir: dir,
      maxLines: maxLines,
      letter: letter,
    );
    var p = build();
    while ((p.didExceedMaxLines || (maxH != null && p.height > maxH)) &&
        sz > minSize * mm) {
      sz *= 0.93;
      p = build();
    }
    return p;
  }

  /// يكتب [text] في وسط [r] عمودياً.
  void textIn(
    ui.Canvas c,
    String text,
    ui.Rect r, {
    required double size,
    required int color,
    required int on,
    String family = _sans,
    bool bold = false,
    TextAlign align = TextAlign.center,
    int maxLines = 1,
    double letter = 0,
  }) {
    if (text.isEmpty) return;
    final p = fit(
      text,
      size: size,
      width: r.width,
      maxH: r.height,
      color: ink(color, on),
      family: family,
      bold: bold,
      align: align,
      maxLines: maxLines,
      letter: letter,
    );
    c.drawParagraph(p, ui.Offset(r.left, r.top + (r.height - p.height) / 2));
  }

  // ------------------------------------------------------------ أعمدة الكتابة

  _Piece tx(
    String text,
    double width, {
    required double size,
    required int color,
    required int on,
    String family = _sans,
    bool bold = false,
    TextAlign align = TextAlign.center,
    int maxLines = 1,
    double letter = 0,
    TextDirection dir = TextDirection.rtl,
  }) {
    final p = fit(
      text,
      size: size,
      width: width,
      color: ink(color, on),
      family: family,
      bold: bold,
      align: vertical ? TextAlign.center : align,
      maxLines: maxLines,
      letter: letter,
      dir: dir,
    );
    return (h: p.height, draw: (c, y) => c.drawParagraph(p, ui.Offset(0, y)));
  }

  /// يرص الأجزاء عمودياً داخل [r] (بالوسط أو من الأعلى)، ويصغّرها معاً حتى
  /// تتسع. كل جزء يُبنى بمعامل [k] ويرسم بدءاً من x=0 فيُزاح إلى [r].
  void column(
    ui.Canvas c,
    ui.Rect r,
    List<_Piece?> Function(double k) pieces, {
    double gap = 0.9,
    bool top = false,
  }) {
    if (r.width < 4 || r.height < 4) return;
    for (var f = 1.0; f >= 0.5; f -= 0.05) {
      final ps = pieces(f).whereType<_Piece>().toList();
      if (ps.isEmpty) return;
      final g = gap * mm * f;
      final total = ps.fold<double>(0, (a, p) => a + p.h) + g * (ps.length - 1);
      if (total <= r.height || f <= 0.51) {
        var y = top ? r.top : r.top + math.max(0, (r.height - total) / 2);
        c.save();
        c.translate(r.left, 0);
        for (final p in ps) {
          p.draw(c, y);
          y += p.h + g;
        }
        c.restore();
        return;
      }
    }
  }

  // ------------------------------------------------------------ شعار نابو

  /// شعار نابو واسمه («Naboo» ثم «نابو») ملتصقاً بـ[right] من الأعلى [top].
  ui.Rect brand(
    ui.Canvas c, {
    required int on,
    double? right,
    double? top,
    bool chip = false,
    double scale = 1,
  }) {
    final r = right ?? w - pad;
    final y0 = top ?? pad;
    final hh = bh * scale;
    final color = ink(goldOn(on), on);
    final ar = para(
      'نابو',
      size: hh * 0.92,
      width: 40 * mm,
      color: color,
      family: _brandAr,
      bold: true,
      align: TextAlign.left,
    );
    final en = para(
      'Naboo',
      size: hh * 0.78,
      width: 40 * mm,
      color: color,
      family: _brandEn,
      bold: true,
      align: TextAlign.left,
      dir: TextDirection.ltr,
    );
    final base = y0 + hh * 0.82;
    final gap = hh * 0.22;
    var x = r - ar.longestLine;
    c.drawParagraph(ar, ui.Offset(x, base - ar.alphabeticBaseline));
    x -= gap + en.longestLine;
    c.drawParagraph(en, ui.Offset(x, base - en.alphabeticBaseline));
    final img = mark;
    if (img != null) {
      final mh = hh * 1.05;
      final mw = mh * img.width / img.height;
      x -= gap + mw;
      final mr = ui.Rect.fromLTWH(x, y0 + (hh - mh) / 2, mw, mh);
      if (chip && !mono) {
        fill(c, mr.inflate(hh * 0.12), _white, radius: hh * 0.22);
      }
      final paint = ui.Paint()..filterQuality = ui.FilterQuality.high;
      if (mono) {
        paint.colorFilter = ui.ColorFilter.mode(
          ink(_charcoal, on),
          ui.BlendMode.srcIn,
        );
      }
      c.drawImageRect(
        img,
        ui.Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
        mr,
        paint,
      );
    }
    return ui.Rect.fromLTRB(x, y0, r, y0 + hh);
  }

  /// شعار نابو باهتاً كبيراً (علامة مائية). لا يُطبع على الحرارية.
  void watermark(ui.Canvas c, ui.Rect r, {double opacity = 0.08}) {
    final img = mark;
    if (img == null || mono) return;
    final mh = r.height;
    final mw = mh * img.width / img.height;
    c.drawImageRect(
      img,
      ui.Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
      ui.Rect.fromLTWH(r.center.dx - mw / 2, r.top, mw, mh),
      ui.Paint()
        ..filterQuality = ui.FilterQuality.high
        ..color = ui.Color.fromRGBO(0, 0, 0, opacity),
    );
  }

  // ------------------------------------------------------------ الرمز

  /// بلاطة بيضاء وفيها الرمز، وفي وسطه شعار المحل.
  Future<void> qrTile(
    ui.Canvas c,
    ui.Rect r, {
    int qr = _charcoal,
    int tile = _white,
    double radius = 1.0,
    double inset = 0.9,
    int? border,
    int borderOn = _white,
    double borderW = 0.3,
    ReceiptQrStyle style = ReceiptQrStyle.classic,
  }) async {
    final sq = ui.Rect.fromCenter(
      center: r.center,
      width: r.shortestSide,
      height: r.shortestSide,
    );
    fill(c, sq, tile, radius: radius * mm);
    if (border != null) {
      stroke(c, sq, border, borderOn, width: borderW, radius: radius * mm);
    }
    final side = (sq.width - inset * mm * 2).floorToDouble();
    if (side < 8) return;
    // رمز أصغر من 16 مم يبقى بلا شعار: يصير أبسط فتكبر مربعاته وتقرؤه
    // الكاميرا من أبعد.
    final big = side / (StickerSize.dotsPerMm * s) >= 16;
    final hasLogo = big && data.logoBytes != null && data.logoBytes!.isNotEmpty;
    final img = await ReceiptRenderer.qrImage(
      data.url,
      design: ReceiptDesign(
        qrStyle: style,
        qrLogo: hasLogo,
        palette: const ReceiptPalette().withSlot(
          ReceiptColorSlot.qr,
          mono ? 0xFF000000 : qr,
        ),
      ),
      side: side,
      monochrome: mono,
      logoBytes: hasLogo ? data.logoBytes : null,
    );
    final o = ui.Offset(
      (sq.left + (sq.width - side) / 2).roundToDouble(),
      (sq.top + (sq.height - side) / 2).roundToDouble(),
    );
    c.drawImage(img, o, ui.Paint());
    img.dispose();
    if (hasLogo) {
      // مكان شعار المحل تقريباً (لتحسين تحويله للأسود والأبيض).
      final l = side * 0.22;
      final lr = ui.Rect.fromCenter(
        center: o + ui.Offset(side / 2, side / 2),
        width: l,
        height: l,
      );
      logoRect = logoRect == null ? lr : logoRect!.expandToInclude(lr);
    }
  }

  // ------------------------------------------------------------ اللوحة

  _Piece? plate(
    double width,
    double f, {
    required _Plate style,
    required int on,
    int fg = _charcoal,
    int bg = _white,
    int frame = _charcoal,
    TextAlign align = TextAlign.center,
    double size = 3.3,
  }) {
    if (plateText.isEmpty) return null;
    final isNum = style == _Plate.digits || style == _Plate.racing;
    final textOn = style == _Plate.pill ? bg : on;
    final p = fit(
      plateText,
      size: size * mm * k * f,
      width: width - 2.4 * mm,
      color: ink(fg, textOn),
      family: isNum ? _num : _sans,
      bold: true,
      dir: TextDirection.rtl,
    );
    // عرض النص بالضبط حتى يقع في وسط إطاره.
    p.layout(ui.ParagraphConstraints(width: p.longestLine.ceilToDouble() + 1));
    final padX = 1.2 * mm;
    final padY = (style == _Plate.digits ? 0.1 : 0.45) * mm;
    final head = style == _Plate.iraqi ? 1.7 * mm * f : 0.0;
    final bw = math.min(width, p.longestLine + padX * 2);
    final bh2 = p.height + padY * 2 + head;
    double left() => switch (vertical ? TextAlign.center : align) {
      TextAlign.right => width - bw,
      TextAlign.left => 0,
      _ => (width - bw) / 2,
    };
    return (
      h: bh2 + (style == _Plate.racing ? 0.8 * mm : 0),
      draw: (c, y) {
        final r = ui.Rect.fromLTWH(left(), y, bw, bh2);
        switch (style) {
          case _Plate.outline:
            stroke(c, r, frame, on, width: 0.3, radius: 0.7 * mm);
          case _Plate.pill:
            fill(c, r, bg, radius: bh2 / 2);
          case _Plate.iraqi:
            stroke(c, r, frame, on, width: 0.3, radius: 0.6 * mm);
            final hr = ui.Rect.fromLTWH(r.left, r.top, r.width, head);
            c.save();
            c.clipRRect(
              ui.RRect.fromRectAndRadius(r, ui.Radius.circular(0.6 * mm)),
            );
            fill(c, hr, frame);
            c.restore();
            textIn(
              c,
              'العراق · لوحة المركبة',
              hr.deflate(0.15 * mm),
              size: head * 0.8,
              color: _white,
              on: frame,
              bold: true,
            );
          case _Plate.racing:
            line(
              c,
              ui.Offset(r.left + padX, r.bottom + 0.4 * mm),
              ui.Offset(r.right - padX, r.bottom + 0.4 * mm),
              bg,
              on,
              width: 0.6,
            );
          case _Plate.digits:
            break;
        }
        c.drawParagraph(p, ui.Offset(r.left + padX, r.top + head + padY));
      },
    );
  }

  // ------------------------------------------------------------ السطر السفلي

  /// يرسم السطر الحر وفاصله، ويرجع أسفل منطقة المحتوى.
  double bottom(
    ui.Canvas c, {
    required int on,
    int color = _charcoal,
    int divider = _charcoal,
    _Div div = _Div.line,
    double left = -1,
    double right = -1,
    double inset = 0,
  }) {
    final l = left < 0 ? pad : left;
    final r = right < 0 ? w - pad : right;
    if (caption.isEmpty) return h - pad - inset;
    final top = h - pad - inset - capH;
    final dy = top + 0.35 * mm;
    switch (div) {
      case _Div.line:
        line(c, ui.Offset(l, dy), ui.Offset(r, dy), divider, on, width: 0.18);
      case _Div.double:
        line(c, ui.Offset(l, dy), ui.Offset(r, dy), divider, on, width: 0.15);
        line(
          c,
          ui.Offset(l, dy + 0.5 * mm),
          ui.Offset(r, dy + 0.5 * mm),
          divider,
          on,
          width: 0.15,
        );
      case _Div.diamond:
        final cx = (l + r) / 2;
        line(
          c,
          ui.Offset(l, dy),
          ui.Offset(cx - 1.2 * mm, dy),
          divider,
          on,
          width: 0.15,
        );
        line(
          c,
          ui.Offset(cx + 1.2 * mm, dy),
          ui.Offset(r, dy),
          divider,
          on,
          width: 0.15,
        );
        final dm = ui.Path()
          ..moveTo(cx, dy - 0.6 * mm)
          ..lineTo(cx + 0.6 * mm, dy)
          ..lineTo(cx, dy + 0.6 * mm)
          ..lineTo(cx - 0.6 * mm, dy)
          ..close();
        c.drawPath(dm, ui.Paint()..color = ink(divider, on));
      case _Div.dots:
        final p = ui.Paint()..color = ink(divider, on);
        for (var x = l; x <= r; x += 1.1 * mm) {
          c.drawCircle(ui.Offset(x, dy), 0.18 * mm, p);
        }
      case _Div.dashed:
        for (var x = l; x < r; x += 1.6 * mm) {
          line(
            c,
            ui.Offset(x, dy),
            ui.Offset(math.min(x + 0.9 * mm, r), dy),
            divider,
            on,
            width: 0.18,
          );
        }
      case _Div.none:
        break;
    }
    final box = ui.Rect.fromLTRB(l, dy + 0.5 * mm, r, h - pad - inset);
    final size = (tall ? 2.5 : 2.1) * mm * k;
    var cp = fit(
      caption,
      size: size,
      width: box.width,
      maxH: box.height,
      color: ink(color, on),
      bold: true,
      minSize: 1.5,
    );
    if (cp.didExceedMaxLines) {
      cp = fit(
        caption,
        size: size * 0.75,
        width: box.width,
        maxH: box.height,
        color: ink(color, on),
        bold: true,
        maxLines: 2,
        minSize: 1.1,
      );
    }
    c.drawParagraph(
      cp,
      ui.Offset(box.left, box.top + (box.height - cp.height) / 2),
    );
    return top - 0.4 * mm;
  }

  // ------------------------------------------------------------ تركيبات

  /// الرمز في جهة والكتابة في الأخرى. يرجع مستطيل الكتابة.
  ui.Rect split(ui.Rect area, {bool qrLeft = true, double maxShare = 0.5}) {
    if (vertical) {
      final q = _vq(area);
      return ui.Rect.fromLTRB(
        area.left,
        q.bottom + 1.2 * mm,
        area.right,
        area.bottom,
      );
    }
    final q = math.min(area.height, area.width * maxShare);
    final gap = 1.6 * mm;
    return qrLeft
        ? ui.Rect.fromLTRB(
            area.left + q + gap,
            area.top,
            area.right,
            area.bottom,
          )
        : ui.Rect.fromLTRB(
            area.left,
            area.top,
            area.right - q - gap,
            area.bottom,
          );
  }

  ui.Rect qrRect(ui.Rect area, {bool qrLeft = true, double maxShare = 0.5}) {
    if (vertical) return _vq(area);
    final q = math.min(area.height, area.width * maxShare);
    final x = qrLeft ? area.left : area.right - q;
    return ui.Rect.fromLTWH(x, area.top + (area.height - q) / 2, q, q);
  }

  /// في المربع والطولي: الرمز في الأعلى (تحت شعار نابو) بالوسط.
  ui.Rect _vq(ui.Rect area) {
    final top = math.max(area.top, belowBrand);
    final avail = area.bottom - top;
    final q = math.min(
      area.width * 0.82,
      math.max(avail * 0.55, avail - 13 * mm * k),
    );
    return ui.Rect.fromLTWH(area.center.dx - q / 2, top, q, q);
  }

  /// منطقة الكتابة بجانب الرمز تبدأ تحت شعار نابو؛ وتحت الرمز في الطولي.
  ui.Rect beside(ui.Rect tr) => vertical
      ? tr
      : ui.Rect.fromLTRB(tr.left, belowBrand, tr.right, tr.bottom);

  /// الرمز في لوح ملوّن أعلى الملصق (المربع والطولي)، يرجع منطقة الكتابة.
  Future<ui.Rect> _panelTop(
    ui.Canvas c,
    int color, {
    required int divider,
    int qr = _charcoal,
    int captionColor = _charcoal,
    void Function(ui.Rect panel)? decorate,
  }) async {
    final bottomY = bottom(
      c,
      on: _white,
      divider: divider,
      color: captionColor,
    );
    final avail = bottomY - belowBrand;
    final q = math.min(
      (w - pad * 2) * 0.82,
      math.max(avail * 0.55, avail - 13 * mm * k),
    );
    final panel = ui.Rect.fromLTWH(0, 0, w, belowBrand + q + pad);
    fill(c, panel, color);
    decorate?.call(ui.Rect.fromLTRB(0, belowBrand - 0.6 * mm, w, panel.bottom));
    await qrTile(
      c,
      ui.Rect.fromLTWH((w - q) / 2, belowBrand, q, q),
      qr: qr,
      radius: 1.2,
      inset: 1.4,
    );
    brand(c, on: color, chip: true);
    return ui.Rect.fromLTRB(pad, panel.bottom + 1.2 * mm, w - pad, bottomY);
  }

  /// اسم المحل ثم اللوحة (والإضافات) في عمود.
  List<_Piece?> Function(double) storePlate(
    double width, {
    required int on,
    int storeColor = _charcoal,
    _Plate plateStyle = _Plate.outline,
    int plateFg = _charcoal,
    int plateBg = _white,
    int plateFrame = _charcoal,
    TextAlign align = TextAlign.right,
    String family = _sans,
    String? kicker,
    int kickerColor = _goldDeep,
    double storeSize = 3.3,
    double letter = 0,
    List<_Piece?> Function(double f)? extra,
  }) =>
      (f) => [
        if (kicker != null)
          tx(
            kicker,
            width,
            size: 1.8 * mm * k * f,
            color: kickerColor,
            on: on,
            bold: true,
            align: align,
          ),
        if (store.isNotEmpty)
          tx(
            store,
            width,
            size: storeSize * mm * k * f,
            color: storeColor,
            on: on,
            bold: true,
            align: align,
            family: family,
            maxLines: 2,
            letter: letter,
          ),
        plate(
          width,
          f,
          style: plateStyle,
          on: on,
          fg: plateFg,
          bg: plateBg,
          frame: plateFrame,
          align: align,
        ),
        ...?extra?.call(f),
      ];

  // ------------------------------------------------------------ الرسم

  Future<RenderedReceipt> paint() async {
    final rec = ui.PictureRecorder();
    final c = ui.Canvas(rec);
    c.clipRect(ui.Rect.fromLTWH(0, 0, w, h));
    fill(c, ui.Rect.fromLTWH(0, 0, w, h), _white);
    await _draw(c);
    final pic = rec.endRecording();
    final img = await pic.toImage(w.round(), h.round());
    pic.dispose();
    return RenderedReceipt(img, logoRect);
  }

  Future<void> _draw(ui.Canvas c) async {
    final full = ui.Rect.fromLTWH(0, 0, w, h);
    switch (t) {
      // ======================================================== هوية نابو
      case StickerTemplate.idBand:
        if (vertical) {
          final tr = await _panelTop(c, _blue, divider: _gold);
          column(
            c,
            tr,
            storePlate(
              tr.width,
              on: _white,
              storeColor: _blue,
              plateFrame: _gold,
            ),
          );
          break;
        }
        // اللوح ينتهي فوق السطر الحر، فيأخذ السطر عرض الملصق كله.
        final bandB = caption.isEmpty ? h : h - pad - capH;
        final q = math.min(bandB - pad * 2, w * 0.4);
        final band = ui.Rect.fromLTWH(0, 0, q + pad * 2, bandB);
        fill(c, band, _blue);
        await qrTile(
          c,
          ui.Rect.fromLTWH(pad, (bandB - q) / 2, q, q),
          qr: _charcoal,
          radius: 1.2,
          inset: 1.4,
        );
        brand(c, on: _white);
        final bottomY = bottom(c, on: _white, divider: _gold);
        final tr = ui.Rect.fromLTRB(
          band.right + 1.6 * mm,
          belowBrand,
          w - pad,
          bottomY,
        );
        column(
          c,
          tr,
          storePlate(
            tr.width,
            on: _white,
            plateStyle: _Plate.outline,
            plateFrame: _gold,
          ),
        );

      case StickerTemplate.idFull:
        fill(c, full, _blue, radius: 0);
        final bottomY = bottom(c, on: _blue, color: _white, divider: _gold);
        final area = ui.Rect.fromLTRB(pad, pad, w - pad, bottomY);
        await qrTile(c, qrRect(area), qr: _blue, radius: 1.4, inset: 1.4);
        brand(c, on: _blue, chip: true);
        final tr = split(area);
        column(
          c,
          beside(tr),
          storePlate(
            tr.width,
            on: _blue,
            storeColor: _white,
            plateFg: _white,
            plateFrame: _white,
          ),
        );

      case StickerTemplate.idSash:
        final sz = math.min(w, h) * (vertical ? 0.7 : 1);
        final sash = ui.Path()
          ..moveTo(0, h - sz * 0.38)
          ..lineTo(sz * 0.36, h)
          ..lineTo(0, h)
          ..close();
        c.drawPath(sash, ui.Paint()..color = surf(_gold));
        brand(c, on: _white);
        final bottomY = bottom(c, on: _white, divider: _gold, left: sz * 0.34);
        final area = ui.Rect.fromLTRB(pad, belowBrand, w - pad, bottomY);
        await qrTile(
          c,
          qrRect(area, qrLeft: false),
          qr: _charcoal,
          border: _blue,
          borderW: 0.25,
        );
        final tr = split(area, qrLeft: false);
        column(
          c,
          tr,
          storePlate(
            tr.width,
            on: _white,
            storeColor: _blue,
            plateStyle: _Plate.iraqi,
            plateFrame: _blue,
            align: TextAlign.center,
          ),
        );

      case StickerTemplate.idFrame:
        brand(c, on: _white, scale: 0.9);
        final bottomY = bottom(c, on: _white, divider: _gold);
        final area = ui.Rect.fromLTRB(
          pad,
          belowBrand - 0.3 * mm,
          w - pad,
          bottomY,
        );
        final qr = qrRect(area, maxShare: 0.56);
        await qrTile(c, qr.deflate(0.5 * mm), qr: _blue, radius: 0.8);
        stroke(c, qr, _blue, _white, width: 0.35, radius: 1.2 * mm);
        _goldCorners(c, qr.inflate(0.45 * mm));
        final tr = split(area, maxShare: 0.56);
        column(
          c,
          tr,
          storePlate(
            tr.width,
            on: _white,
            storeColor: _blue,
            plateStyle: _Plate.pill,
            plateBg: _gold,
            plateFg: _charcoal,
            align: TextAlign.center,
            storeSize: 2.8,
          ),
        );

      case StickerTemplate.idSplit:
        final bandH = math.min(h * 0.3, 16 * mm);
        final band = ui.Rect.fromLTWH(0, h - bandH, w, bandH);
        fill(c, band, _blue);
        brand(c, on: _white);
        final area = ui.Rect.fromLTRB(pad, pad, w - pad, band.top - 1.2 * mm);
        // في المربع: سطر واحد لاسم المحل تحت الرمز، فيأخذ الرمز الباقي.
        final vq = vertical
            ? () {
                final avail = area.bottom - belowBrand;
                final q = math.min(area.width * 0.82, avail - 5.5 * mm * k);
                return ui.Rect.fromLTWH((w - q) / 2, belowBrand, q, q);
              }()
            : qrRect(area);
        await qrTile(c, vq, qr: _blue, border: 0xFFDCE3F0, borderW: 0.2);
        final tr = vertical
            ? ui.Rect.fromLTRB(
                area.left,
                vq.bottom + 0.8 * mm,
                area.right,
                area.bottom,
              )
            : split(area);
        column(
          c,
          beside(tr),
          (f) => [
            if (!vertical)
              tx(
                'سجل صيانة السيارة',
                tr.width,
                size: 1.9 * mm * k * f,
                color: _goldDeep,
                on: _white,
                bold: true,
                align: TextAlign.right,
              ),
            if (store.isNotEmpty)
              tx(
                store,
                tr.width,
                size: 3.8 * mm * k * f,
                color: _blue,
                on: _white,
                bold: true,
                align: TextAlign.right,
                maxLines: 2,
              ),
          ],
        );
        // الشريط: اللوحة ثم السطر الحر.
        final inBand = band.deflate(1.2 * mm);
        column(
          c,
          inBand,
          (f) => [
            plate(
              inBand.width,
              f,
              style: _Plate.pill,
              on: _blue,
              bg: _gold,
              fg: _charcoal,
            ),
            if (caption.isNotEmpty)
              tx(
                caption,
                inBand.width,
                size: 2.4 * mm * k * f,
                color: _white,
                on: _blue,
                bold: true,
              ),
          ],
          gap: 0.7,
        );

      case StickerTemplate.idShield:
        brand(c, on: _white);
        final bottomY = bottom(c, on: _white, divider: _gold);
        final area = ui.Rect.fromLTRB(pad, belowBrand, w - pad, bottomY);
        watermark(c, area.inflate(1 * mm), opacity: 0.1);
        await _centered(
          c,
          area,
          storeColor: _blue,
          plateStyle: _Plate.outline,
          plateFrame: _blue,
          qr: _blue,
          ruleColor: _gold,
        );

      case StickerTemplate.idCircuit:
        brand(c, on: _white);
        final bottomY = bottom(c, on: _white, divider: _blue);
        _circuit(
          c,
          ui.Rect.fromLTRB(w - 3.2 * mm, belowBrand, w - 0.6 * mm, bottomY),
        );
        final area = ui.Rect.fromLTRB(pad, pad, w - 3.6 * mm, bottomY);
        await qrTile(c, qrRect(area), qr: _blue, border: _blue, borderW: 0.2);
        final tr = split(area);
        column(
          c,
          beside(tr),
          storePlate(
            tr.width,
            on: _white,
            storeColor: _blue,
            plateFrame: _blue,
            plateFg: _blue,
            kicker: 'سجل الصيانة الرقمي',
          ),
        );

      // ======================================================== رسمي
      case StickerTemplate.fmCertificate:
        const navy = 0xFF14213D;
        final o = full.deflate(0.9 * mm);
        stroke(c, o, navy, _white, width: 0.3);
        stroke(c, o.deflate(0.6 * mm), navy, _white, width: 0.15);
        for (final p in [o.topLeft, o.topRight, o.bottomLeft, o.bottomRight]) {
          final q = ui.Offset(
            p.dx + (p.dx < w / 2 ? 1.4 : -1.4) * mm,
            p.dy + (p.dy < h / 2 ? 1.4 : -1.4) * mm,
          );
          c.drawCircle(q, 0.3 * mm, ui.Paint()..color = ink(navy, _white));
        }
        final ip = pad + 0.6 * mm;
        brand(c, on: _white, right: w - ip, top: ip);
        // الملصق القصير: اسم المحل بجانب الرمز بدل العنوان، فيكبر الرمز.
        final short = !vertical && uh < 36;
        final head = ui.Rect.fromLTRB(
          ip,
          ip + bh + 0.4 * mm,
          w - ip,
          ip + bh + 0.4 * mm + (short ? 0 : 6.4 * mm),
        );
        if (!short) {
          column(
            c,
            head,
            (f) => [
              if (store.isNotEmpty)
                tx(
                  store,
                  head.width,
                  size: 4.2 * mm * k * f,
                  color: navy,
                  on: _white,
                  family: _serif,
                  bold: true,
                ),
              tx(
                'سجل خدمة المركبة',
                head.width,
                size: 1.8 * mm * k * f,
                color: _muted,
                on: _white,
              ),
            ],
            gap: 0.3,
          );
        }
        final bottomY = bottom(
          c,
          on: _white,
          divider: navy,
          div: _Div.diamond,
          inset: 0.6 * mm,
          left: ip,
          right: w - ip,
        );
        final area = ui.Rect.fromLTRB(
          ip + 1 * mm,
          short ? ip + 1.0 * mm : head.bottom + 0.6 * mm,
          w - ip - 1 * mm,
          bottomY,
        );
        await qrTile(c, qrRect(area, maxShare: 0.42), qr: navy, inset: 0.5);
        final tr = split(area, maxShare: 0.42);
        column(
          c,
          short ? beside(tr) : tr,
          (f) => [
            if (short && store.isNotEmpty)
              tx(
                store,
                tr.width,
                size: 3.4 * mm * k * f,
                color: navy,
                on: _white,
                family: _serif,
                bold: true,
                maxLines: 2,
              ),
            tx(
              'رقم اللوحة',
              tr.width,
              size: 1.7 * mm * k * f,
              color: _muted,
              on: _white,
            ),
            plate(
              tr.width,
              f,
              style: _Plate.outline,
              on: _white,
              frame: navy,
              fg: navy,
              size: 4.2,
            ),
          ],
          gap: 0.4,
        );

      case StickerTemplate.fmCard:
        final card = full.deflate(0.5 * mm);
        stroke(c, card, 0xFFCDD2DA, _white, width: 0.2, radius: 2 * mm);
        _guilloche(
          c,
          ui.Rect.fromLTRB(w * 0.45, 0.8 * mm, w - 0.8 * mm, h - 0.8 * mm),
        );
        brand(c, on: _white);
        final bottomY = bottom(c, on: _white, divider: _charcoal);
        final area = ui.Rect.fromLTRB(pad, pad, w - pad, bottomY);
        await qrTile(
          c,
          qrRect(area),
          qr: _charcoal,
          border: _charcoal,
          borderW: 0.2,
        );
        final tr = split(area);
        column(
          c,
          beside(tr),
          storePlate(
            tr.width,
            on: _white,
            plateStyle: _Plate.digits,
            letter: 0.1 * mm,
          ),
        );

      case StickerTemplate.fmDocument:
        const navy = 0xFF14213D;
        final barH = bh + 1.6 * mm;
        final bar = ui.Rect.fromLTWH(0, 0, w, barH);
        fill(c, bar, navy);
        brand(c, on: navy, top: (barH - bh) / 2);
        textIn(
          c,
          'سجل المركبة',
          ui.Rect.fromLTRB(pad, 0, w * 0.45, barH),
          size: 2.3 * mm * k,
          color: _white,
          on: navy,
          bold: true,
          align: TextAlign.left,
        );
        final bottomY = bottom(c, on: _white, divider: navy, div: _Div.double);
        final area = ui.Rect.fromLTRB(pad, barH + 1.2 * mm, w - pad, bottomY);
        await qrTile(c, qrRect(area), qr: navy, inset: 0.5);
        final tr = split(area);
        column(
          c,
          tr,
          (f) => [
            tx(
              'المحل',
              tr.width,
              size: 1.7 * mm * k * f,
              color: _muted,
              on: _white,
              align: TextAlign.right,
            ),
            if (store.isNotEmpty)
              tx(
                store,
                tr.width,
                size: 2.9 * mm * k * f,
                color: navy,
                on: _white,
                bold: true,
                align: TextAlign.right,
                maxLines: 2,
              ),
            tx(
              'اللوحة',
              tr.width,
              size: 1.7 * mm * k * f,
              color: _muted,
              on: _white,
              align: TextAlign.right,
            ),
            plate(
              tr.width,
              f,
              style: _Plate.outline,
              on: _white,
              frame: navy,
              fg: navy,
              align: TextAlign.right,
              size: 3.0,
            ),
          ],
          gap: 0.4,
        );

      case StickerTemplate.fmSeal:
        const burgundy = 0xFF7A1F2B;
        brand(c, on: _white, scale: 0.9);
        final bottomY = bottom(
          c,
          on: _white,
          divider: burgundy,
          div: _Div.diamond,
        );
        final area = ui.Rect.fromLTRB(
          pad,
          belowBrand - 0.3 * mm,
          w - pad,
          bottomY,
        );
        final qr = qrRect(area, maxShare: 0.55);
        await qrTile(c, qr.deflate(0.6 * mm), qr: _charcoal, inset: 0.6);
        stroke(c, qr, burgundy, _white, width: 0.15, radius: 0.8 * mm);
        stroke(
          c,
          qr.deflate(0.3 * mm),
          _charcoal,
          _white,
          width: 0.25,
          radius: 0.6 * mm,
        );
        final tr = split(area, maxShare: 0.55);
        final sealD = math.min(tr.width, tr.height * 0.45);
        column(
          c,
          tr,
          (f) => [
            (
              h: sealD * f,
              draw: (cc, y) {
                final ctr = ui.Offset(tr.width / 2, y + sealD * f / 2);
                final rr = sealD * f / 2;
                final pnt = ui.Paint()
                  ..color = ink(burgundy, _white)
                  ..style = ui.PaintingStyle.stroke
                  ..strokeWidth = math.max(1, 0.2 * mm);
                cc.drawCircle(ctr, rr, pnt);
                cc.drawCircle(
                  ctr,
                  rr * 0.8,
                  pnt..strokeWidth = math.max(1, 0.12 * mm),
                );
                final p = fit(
                  'سجل',
                  size: rr * 0.55,
                  width: rr * 1.5,
                  color: ink(burgundy, _white),
                  family: _serif,
                  bold: true,
                );
                cc.drawParagraph(
                  p,
                  ui.Offset(ctr.dx - rr * 0.75, ctr.dy - p.height / 2),
                );
              },
            ),
            if (store.isNotEmpty)
              tx(
                store,
                tr.width,
                size: 2.2 * mm * k * f,
                color: _charcoal,
                on: _white,
                bold: true,
                maxLines: 2,
              ),
            plate(tr.width, f, style: _Plate.digits, on: _white, size: 2.6),
          ],
          gap: 0.5,
        );

      case StickerTemplate.fmSwiss:
        brand(c, on: _white);
        // الملصق القصير: اسم المحل والخط العريض فوق الكتابة بجانب الرمز.
        final short = !vertical && uh < 36;
        final head = ui.Rect.fromLTRB(
          pad,
          belowBrand,
          w - pad,
          belowBrand + 5.2 * mm,
        );
        if (!short) {
          textIn(
            c,
            store,
            head,
            size: 4.6 * mm * k,
            color: 0xFF000000,
            on: _white,
            bold: true,
            align: TextAlign.right,
          );
          line(
            c,
            ui.Offset(pad, head.bottom + 0.6 * mm),
            ui.Offset(w - pad, head.bottom + 0.6 * mm),
            0xFF000000,
            _white,
            width: 0.6,
          );
        }
        final bottomY = bottom(c, on: _white, divider: 0xFF000000);
        final area = ui.Rect.fromLTRB(
          pad,
          short ? pad : head.bottom + 1.8 * mm,
          w - pad,
          bottomY,
        );
        await qrTile(c, qrRect(area), qr: 0xFF000000, inset: 0.3);
        final tr = split(area);
        column(
          c,
          short ? beside(tr) : tr,
          (f) => [
            if (short && store.isNotEmpty) ...[
              tx(
                store,
                tr.width,
                size: 3.4 * mm * k * f,
                color: 0xFF000000,
                on: _white,
                bold: true,
                align: TextAlign.right,
                maxLines: 2,
              ),
              (
                h: 0.9 * mm,
                draw: (cc, y) => line(
                  cc,
                  ui.Offset(0, y + 0.3 * mm),
                  ui.Offset(tr.width, y + 0.3 * mm),
                  0xFF000000,
                  _white,
                  width: 0.5,
                ),
              ),
            ],
            tx(
              'اللوحة',
              tr.width,
              size: 1.8 * mm * k * f,
              color: _muted,
              on: _white,
              bold: true,
              align: TextAlign.right,
            ),
            plate(
              tr.width,
              f,
              style: _Plate.digits,
              on: _white,
              fg: 0xFF000000,
              align: TextAlign.right,
              size: 4.0,
            ),
            tx(
              'السجل',
              tr.width,
              size: 1.8 * mm * k * f,
              color: _muted,
              on: _white,
              bold: true,
              align: TextAlign.right,
            ),
            tx(
              'naboo.fun',
              tr.width,
              size: 2.4 * mm * k * f,
              color: 0xFF000000,
              on: _white,
              bold: true,
              align: TextAlign.right,
              family: _num,
            ),
          ],
          gap: 0.35,
          top: true,
        );

      case StickerTemplate.fmClassic:
        stroke(
          c,
          full.deflate(0.8 * mm),
          _charcoal,
          _white,
          width: 0.2,
          radius: 1.6 * mm,
        );
        brand(c, on: _white);
        final bottomY = bottom(
          c,
          on: _white,
          divider: _charcoal,
          div: _Div.diamond,
        );
        final area = ui.Rect.fromLTRB(pad, belowBrand, w - pad, bottomY);
        await _centered(
          c,
          area,
          storeColor: _charcoal,
          storeFamily: _serif,
          subtitle: 'Vehicle Service Record',
          plateStyle: _Plate.outline,
          qr: _charcoal,
        );

      // ======================================================== ملوّن
      case StickerTemplate.clTeal:
        const teal = 0xFF0F766E, coral = 0xFFF0614E;
        if (vertical) {
          final tr = await _panelTop(
            c,
            teal,
            divider: teal,
            captionColor: _muted,
          );
          column(
            c,
            tr,
            storePlate(
              tr.width,
              on: _white,
              storeColor: teal,
              plateStyle: _Plate.pill,
              plateBg: coral,
              plateFg: _white,
            ),
          );
          break;
        }
        final bandB = caption.isEmpty ? h : h - pad - capH;
        final q = math.min(bandB - pad * 2, w * 0.4);
        final panel = ui.Rect.fromLTWH(0, 0, q + pad * 2, bandB);
        fill(c, panel, teal);
        stroke(
          c,
          panel.deflate(0.8 * mm),
          0xFF5EB5AD,
          teal,
          width: 0.12,
          radius: 1.6 * mm,
        );
        await qrTile(
          c,
          ui.Rect.fromLTWH(pad, (bandB - q) / 2, q, q),
          qr: _charcoal,
          radius: 1.4,
          inset: 1.4,
        );
        brand(c, on: _white);
        final bottomY = bottom(c, on: _white, color: _muted, divider: teal);
        final tr = ui.Rect.fromLTRB(
          panel.right + 1.6 * mm,
          belowBrand,
          w - pad,
          bottomY,
        );
        column(
          c,
          tr,
          storePlate(
            tr.width,
            on: _white,
            plateStyle: _Plate.pill,
            plateBg: coral,
            plateFg: _white,
          ),
        );

      case StickerTemplate.clEmerald:
        const emerald = 0xFF0B6E4F, amber = 0xFFF2A93B;
        final waveTop = h - (capH + pad + 1.2 * mm);
        final wave = ui.Path()..moveTo(0, waveTop);
        for (var x = 0.0; x <= w; x += w / 40) {
          wave.lineTo(x, waveTop + math.sin(x / w * math.pi * 2) * 1.0 * mm);
        }
        wave
          ..lineTo(w, h)
          ..lineTo(0, h)
          ..close();
        c.drawPath(wave, ui.Paint()..color = surf(amber));
        brand(c, on: _white);
        bottom(c, on: amber, color: 0xFF1F2A24, div: _Div.none);
        final area = ui.Rect.fromLTRB(pad, pad, w - pad, waveTop - 1.6 * mm);
        await qrTile(
          c,
          qrRect(area),
          qr: emerald,
          border: emerald,
          borderW: 0.2,
          radius: 1.4,
        );
        final tr = split(area);
        column(
          c,
          beside(tr),
          storePlate(
            tr.width,
            on: _white,
            storeColor: emerald,
            plateStyle: _Plate.pill,
            plateBg: amber,
            plateFg: 0xFF1F2A24,
          ),
        );

      case StickerTemplate.clMosaic:
        const indigo = 0xFF3730A3, peach = 0xFFFFC9A9;
        if (vertical) {
          final tr = await _panelTop(c, indigo, divider: indigo, qr: indigo);
          final low = ui.Rect.fromLTRB(0, tr.top - 1.2 * mm, w, tr.bottom);
          fill(c, low, peach);
          final lr = low.deflate(1.0 * mm);
          column(
            c,
            lr,
            (f) => [
              if (store.isNotEmpty)
                tx(
                  store,
                  lr.width,
                  size: 3.0 * mm * k * f,
                  color: indigo,
                  on: peach,
                  bold: true,
                  maxLines: 2,
                ),
              plate(
                lr.width,
                f,
                style: _Plate.digits,
                on: peach,
                fg: indigo,
                size: 3.6,
              ),
            ],
          );
          break;
        }
        final bottomY = bottom(c, on: _white, divider: indigo);
        final area = ui.Rect.fromLTRB(pad, pad, w - pad, bottomY);
        final qr = qrRect(area, maxShare: 0.46);
        final blocksL = qr.right + 1.4 * mm;
        final mid = pad + (bottomY - pad) * 0.56;
        final top = ui.Rect.fromLTRB(blocksL, 0, w, mid);
        final low = ui.Rect.fromLTRB(blocksL, mid, w, bottomY - 0.6 * mm);
        fill(c, top, indigo);
        fill(c, low, peach);
        await qrTile(c, qr, qr: indigo, border: indigo, borderW: 0.2);
        brand(c, on: indigo);
        textIn(
          c,
          store,
          ui.Rect.fromLTRB(
            blocksL + 1.2 * mm,
            belowBrand,
            w - pad,
            mid - 0.8 * mm,
          ),
          size: 3.0 * mm * k,
          color: _white,
          on: indigo,
          bold: true,
          maxLines: 2,
        );
        final lr = low.deflate(1.0 * mm);
        column(
          c,
          lr,
          (f) => [
            plate(
              lr.width,
              f,
              style: _Plate.digits,
              on: peach,
              fg: indigo,
              size: 3.6,
            ),
          ],
        );

      case StickerTemplate.clRetro:
        const cream = 0xFFF6EBD9, red = 0xFFC8102E;
        fill(c, full, cream);
        final o = full.deflate(0.7 * mm);
        stroke(c, o, red, cream, width: 0.35, radius: 1.8 * mm);
        stroke(
          c,
          o.deflate(0.55 * mm),
          red,
          cream,
          width: 0.15,
          radius: 1.3 * mm,
        );
        brand(
          c,
          on: cream,
          scale: 0.9,
          right: w - pad - 0.3 * mm,
          top: pad + 0.2 * mm,
        );
        final bottomY = bottom(
          c,
          on: cream,
          color: red,
          divider: red,
          div: _Div.dots,
          inset: 0.3 * mm,
        );
        final area = ui.Rect.fromLTRB(
          pad + 0.3 * mm,
          belowBrand - 0.2 * mm,
          w - pad - 0.3 * mm,
          bottomY,
        );
        await qrTile(
          c,
          qrRect(area, maxShare: 0.55),
          qr: 0xFF2A1A12,
          border: red,
          borderOn: cream,
          borderW: 0.25,
        );
        final tr = split(area, maxShare: 0.55);
        column(
          c,
          tr,
          storePlate(
            tr.width,
            on: cream,
            storeColor: red,
            plateFrame: red,
            plateFg: red,
            align: TextAlign.center,
            storeSize: 2.6,
          ),
        );

      case StickerTemplate.clSport:
        const purple = 0xFF4C1D95, lime = 0xFFA3E635;
        void stripes(ui.Rect panel) {
          if (mono) return;
          c.save();
          c.clipRect(panel);
          final p = ui.Paint()
            ..color = const ui.Color(lime)
            ..strokeWidth = 0.5 * mm;
          for (var x = -panel.height; x < panel.right; x += 2.4 * mm) {
            c.drawLine(
              ui.Offset(x, panel.bottom),
              ui.Offset(x + panel.height, panel.top),
              p,
            );
          }
          c.restore();
        }
        if (vertical) {
          final tr = await _panelTop(
            c,
            purple,
            divider: purple,
            qr: purple,
            decorate: stripes,
          );
          column(
            c,
            tr,
            storePlate(
              tr.width,
              on: _white,
              storeColor: purple,
              plateStyle: _Plate.racing,
              plateFg: purple,
              plateBg: lime,
            ),
          );
          break;
        }
        final bottomY = bottom(
          c,
          on: _white,
          divider: purple,
          div: _Div.dashed,
        );
        final area = ui.Rect.fromLTRB(pad, pad, w - pad, bottomY);
        final q = math.min(area.height, area.width * 0.46);
        final panel = ui.Rect.fromLTWH(0, 0, q + pad * 2, bottomY + 0.4 * mm);
        fill(c, panel, purple);
        stripes(panel);
        await qrTile(
          c,
          ui.Rect.fromLTWH(pad, area.top + (area.height - q) / 2, q, q),
          qr: purple,
          radius: 1.2,
          inset: 1.4,
        );
        brand(c, on: _white);
        final tr = ui.Rect.fromLTRB(
          panel.right + 1.6 * mm,
          belowBrand,
          w - pad,
          bottomY,
        );
        column(
          c,
          tr,
          storePlate(
            tr.width,
            on: _white,
            storeColor: purple,
            plateStyle: _Plate.racing,
            plateFg: purple,
            plateBg: lime,
          ),
        );

      case StickerTemplate.clSunset:
        const orange = 0xFFF97316, deep = 0xFF1E3A8A;
        brand(c, on: _white);
        final bottomY = bottom(c, on: _white, divider: orange);
        final area = ui.Rect.fromLTRB(pad, belowBrand, w - pad, bottomY);
        await _centered(
          c,
          area,
          storeColor: deep,
          plateStyle: _Plate.pill,
          plateBg: orange,
          plateFg: _white,
          qr: deep,
          sun: orange,
        );

      // ======================================================== عصري
      case StickerTemplate.mdElectric:
        const electric = 0xFF2563EB;
        brand(c, on: _white);
        final bottomY = bottom(c, on: _white, divider: electric);
        final area = ui.Rect.fromLTRB(pad, pad, w - pad, bottomY);
        await qrTile(
          c,
          qrRect(area),
          qr: electric,
          style: ReceiptQrStyle.dotsRounded,
          inset: 0.5,
        );
        final tr = split(area);
        column(
          c,
          beside(tr),
          storePlate(
            tr.width,
            on: _white,
            storeSize: 2.6,
            plateStyle: _Plate.digits,
            plateFg: electric,
            kicker: 'سجل رقمي',
            kickerColor: electric,
          ),
        );

      case StickerTemplate.mdDashboard:
        const mint = 0xFF10B981;
        brand(c, on: _white);
        final bottomY = bottom(c, on: _white, divider: mint);
        final area = ui.Rect.fromLTRB(pad, pad, w - pad, bottomY);
        await qrTile(
          c,
          qrRect(area),
          qr: _charcoal,
          border: mint,
          borderW: 0.25,
          radius: 1.6,
        );
        final tr = split(area);
        column(
          c,
          beside(tr),
          storePlate(
            tr.width,
            on: _white,
            storeSize: 3.0,
            plateStyle: _Plate.outline,
            plateFrame: mint,
            extra: (f) => [
              _chip(tr.width, f, 'آخر غيار', mint),
              _chip(tr.width, f, 'القادم', mint),
            ],
          ),
        );

      case StickerTemplate.mdMinimal:
        const orange = 0xFFF97316;
        final br = brand(c, on: _white, scale: 0.9);
        c.drawCircle(
          ui.Offset(br.left - 1.0 * mm, br.center.dy),
          0.45 * mm,
          ui.Paint()..color = ink(orange, _white),
        );
        textIn(
          c,
          store,
          ui.Rect.fromLTRB(pad, pad, br.left - 2.2 * mm, pad + bh * 0.9),
          size: 2.0 * mm * k,
          color: _muted,
          on: _white,
          align: TextAlign.left,
        );
        final bottomY = bottom(c, on: _white, divider: 0xFFE5E7EB);
        final area = ui.Rect.fromLTRB(
          pad,
          belowBrand - 0.3 * mm,
          w - pad,
          bottomY,
        );
        final qr = qrRect(area, maxShare: 0.6);
        await qrTile(c, qr, qr: _charcoal, inset: 0.3);
        final tr = split(area, maxShare: 0.6);
        column(
          c,
          tr,
          (f) => [
            plate(tr.width, f, style: _Plate.digits, on: _white, size: 3.0),
          ],
        );

      case StickerTemplate.mdTinted:
        const tint = 0xFFE8F0FE, edge = 0xFF9DB7E8;
        final panel = full.deflate(0.8 * mm);
        fill(c, panel, tint, radius: 2.2 * mm);
        stroke(c, panel, edge, tint, width: 0.2, radius: 2.2 * mm);
        brand(c, on: tint);
        final bottomY = bottom(c, on: tint, divider: edge);
        final area = ui.Rect.fromLTRB(pad, belowBrand, w - pad, bottomY);
        await qrTile(
          c,
          qrRect(area, qrLeft: false),
          qr: _charcoal,
          radius: 1.6,
        );
        final tr = split(area, qrLeft: false);
        column(
          c,
          tr,
          storePlate(
            tr.width,
            on: tint,
            storeColor: 0xFF0F172A,
            storeSize: 4.0,
            plateStyle: _Plate.pill,
            plateBg: _white,
            plateFg: 0xFF0F172A,
          ),
        );

      case StickerTemplate.mdDark:
        const night = 0xFF0B0F14, cyan = 0xFF22D3EE;
        fill(c, full, night);
        line(
          c,
          ui.Offset(w * 0.2, 0.25 * mm),
          ui.Offset(w * 0.8, 0.25 * mm),
          cyan,
          night,
          width: 0.3,
        );
        brand(c, on: night);
        final bottomY = bottom(
          c,
          on: night,
          color: 0xFFE5E7EB,
          divider: 0xFF1F2937,
        );
        final area = ui.Rect.fromLTRB(pad, pad, w - pad, bottomY);
        await qrTile(
          c,
          qrRect(area),
          qr: night,
          border: cyan,
          borderOn: night,
          borderW: 0.25,
          radius: 1.4,
        );
        final tr = split(area);
        column(
          c,
          beside(tr),
          storePlate(
            tr.width,
            on: night,
            storeColor: _white,
            storeSize: 3.0,
            plateFrame: cyan,
            plateFg: cyan,
            kicker: 'سجل الصيانة الرقمي',
            kickerColor: cyan,
          ),
        );

      case StickerTemplate.mdGrid:
        const magenta = 0xFFDB2777;
        if (!mono) {
          final p = ui.Paint()
            ..color = const ui.Color(0xFFE9EDF3)
            ..strokeWidth = math.max(1, 0.1 * mm);
          for (var x = 0.0; x < w; x += 2 * mm) {
            c.drawLine(ui.Offset(x, 0), ui.Offset(x, h), p);
          }
          for (var y = 0.0; y < h; y += 2 * mm) {
            c.drawLine(ui.Offset(0, y), ui.Offset(w, y), p);
          }
        }
        brand(c, on: _white);
        final bottomY = bottom(c, on: _white, divider: magenta);
        final area = ui.Rect.fromLTRB(pad, belowBrand, w - pad, bottomY);
        await _centered(
          c,
          area,
          storeColor: _charcoal,
          plateStyle: _Plate.digits,
          qr: _charcoal,
          cropMarks: magenta,
          label: 'امسح · SCAN',
          labelColor: magenta,
        );
    }
  }

  // ------------------------------------------------------------ تركيبة الوسط

  /// اسم المحل في الأعلى، الرمز في الوسط، اللوحة تحته.
  Future<void> _centered(
    ui.Canvas c,
    ui.Rect area, {
    required int storeColor,
    required _Plate plateStyle,
    required int qr,
    String storeFamily = _sans,
    String? subtitle,
    int plateFrame = _charcoal,
    int plateFg = _charcoal,
    int plateBg = _white,
    int? ruleColor,
    int? sun,
    int? cropMarks,
    String? label,
    int labelColor = _charcoal,
  }) async {
    if (area.width > area.height * 1.45) {
      // ملصق عريض: الرمز جانباً بكامل الارتفاع، والكتابة بجانبه.
      final q = math.min(area.height, area.width * 0.45);
      final qr2 = ui.Rect.fromLTWH(
        area.left + (sun != null ? q * 0.06 : 0),
        area.top + (area.height - q) / 2,
        q,
        q,
      );
      if (sun != null && !mono) {
        c.drawCircle(
          qr2.center,
          math.min(q * 0.56, q / 2 + 2.2 * mm),
          ui.Paint()..color = ui.Color(sun),
        );
      }
      await qrTile(
        c,
        qr2.deflate(cropMarks != null ? 0.9 * mm : 0),
        qr: qr,
        radius: 1.2,
        border: sun == null ? qr : null,
        borderW: 0.18,
      );
      if (cropMarks != null) _cropMarks(c, qr2, cropMarks);
      final tr = ui.Rect.fromLTRB(
        qr2.right + (sun != null ? q * 0.1 : 0) + 2 * mm,
        area.top,
        area.right,
        area.bottom,
      );
      column(
        c,
        tr,
        (f) => [
          if (label != null)
            tx(
              label,
              tr.width,
              size: 1.9 * mm * k * f,
              color: labelColor,
              on: _white,
              bold: true,
              letter: 0.1 * mm,
            ),
          if (store.isNotEmpty)
            tx(
              store,
              tr.width,
              size: 3.4 * mm * k * f,
              color: storeColor,
              on: _white,
              bold: true,
              family: storeFamily,
              maxLines: 2,
            ),
          if (subtitle != null)
            tx(
              subtitle,
              tr.width,
              size: 1.6 * mm * k * f,
              color: _muted,
              on: _white,
              dir: TextDirection.ltr,
              letter: 0.08 * mm,
            ),
          if (ruleColor != null)
            (
              h: 0.6 * mm,
              draw: (cc, y) => line(
                cc,
                ui.Offset(tr.width * 0.3, y + 0.3 * mm),
                ui.Offset(tr.width * 0.7, y + 0.3 * mm),
                ruleColor,
                _white,
                width: 0.2,
              ),
            ),
          plate(
            tr.width,
            f,
            style: plateStyle,
            on: _white,
            fg: plateFg,
            bg: plateBg,
            frame: plateFrame,
          ),
        ],
      );
      return;
    }
    final width = area.width;
    final head = <_Piece>[
      if (label != null)
        tx(
          label,
          width,
          size: 1.9 * mm * k,
          color: labelColor,
          on: _white,
          bold: true,
          letter: 0.1 * mm,
        ),
      if (store.isNotEmpty)
        tx(
          store,
          width,
          size: 2.9 * mm * k,
          color: storeColor,
          on: _white,
          bold: true,
          family: storeFamily,
        ),
      if (subtitle != null)
        tx(
          subtitle,
          width,
          size: 1.6 * mm * k,
          color: _muted,
          on: _white,
          dir: TextDirection.ltr,
          letter: 0.08 * mm,
        ),
    ];
    final pl = plate(
      width,
      1,
      style: plateStyle,
      on: _white,
      fg: plateFg,
      bg: plateBg,
      frame: plateFrame,
    );
    final gap = 0.8 * mm;
    final headH =
        head.fold<double>(0, (a, p) => a + p.h) +
        gap * 0.5 * math.max(0, head.length - 1);
    final plH = pl?.h ?? 0;
    final q = math.min(
      width * 0.7,
      area.height - headH - plH - gap * 2 - (ruleColor != null ? gap : 0),
    );
    var y = area.top;
    c.save();
    c.translate(area.left, 0);
    for (final p in head) {
      p.draw(c, y);
      y += p.h + gap * 0.5;
    }
    c.restore();
    y += gap * 0.5;
    final qr2 = ui.Rect.fromLTWH(area.left + (width - q) / 2, y, q, q);
    if (sun != null) {
      c.drawCircle(
        qr2.center,
        math.min(q * 0.6, q / 2 + 2.2 * mm),
        ui.Paint()..color = mono ? const ui.Color(0x00000000) : ui.Color(sun),
      );
    }
    await qrTile(
      c,
      qr2,
      qr: qr,
      radius: 1.2,
      border: sun == null ? qr : null,
      borderW: 0.18,
    );
    if (cropMarks != null) _cropMarks(c, qr2.inflate(0.8 * mm), cropMarks);
    y = qr2.bottom + gap;
    if (ruleColor != null) {
      line(
        c,
        ui.Offset(area.left + width * 0.3, y - gap * 0.4),
        ui.Offset(area.right - width * 0.3, y - gap * 0.4),
        ruleColor,
        _white,
        width: 0.2,
      );
      y += gap * 0.4;
    }
    if (pl != null) {
      c.save();
      c.translate(area.left, 0);
      pl.draw(c, y);
      c.restore();
    }
  }

  // ------------------------------------------------------------ زخارف

  void _goldCorners(ui.Canvas c, ui.Rect r) {
    final l = math.min(r.width, r.height) * 0.18;
    final p = ui.Paint()
      ..color = ink(_gold, _white)
      ..strokeWidth = math.max(1, 0.45 * mm)
      ..style = ui.PaintingStyle.stroke
      ..strokeCap = ui.StrokeCap.round;
    for (final (o, dx, dy) in [
      (r.topLeft, 1.0, 1.0),
      (r.topRight, -1.0, 1.0),
      (r.bottomLeft, 1.0, -1.0),
      (r.bottomRight, -1.0, -1.0),
    ]) {
      c.drawPath(
        ui.Path()
          ..moveTo(o.dx, o.dy + dy * l)
          ..lineTo(o.dx, o.dy)
          ..lineTo(o.dx + dx * l, o.dy),
        p,
      );
    }
  }

  void _cropMarks(ui.Canvas c, ui.Rect r, int color) {
    final l = 1.2 * mm;
    for (final (o, dx, dy) in [
      (r.topLeft, 1.0, 1.0),
      (r.topRight, -1.0, 1.0),
      (r.bottomLeft, 1.0, -1.0),
      (r.bottomRight, -1.0, -1.0),
    ]) {
      line(c, o, o + ui.Offset(dx * l, 0), color, _white, width: 0.25);
      line(c, o, o + ui.Offset(0, dy * l), color, _white, width: 0.25);
    }
  }

  void _circuit(ui.Canvas c, ui.Rect r) {
    final p = ui.Paint()
      ..color = ink(_gold, _white)
      ..strokeWidth = math.max(1, 0.18 * mm)
      ..style = ui.PaintingStyle.stroke;
    final dot = ui.Paint()..color = ink(_gold, _white);
    final x = r.center.dx;
    c.drawLine(ui.Offset(x, r.top), ui.Offset(x, r.bottom), p);
    final rnd = math.Random(7);
    for (var y = r.top + 1.5 * mm; y < r.bottom - 1 * mm; y += 2.6 * mm) {
      final side = rnd.nextBool() ? -1 : 1;
      final e = ui.Offset(x + side * r.width * 0.42, y + 0.9 * mm);
      c.drawLine(ui.Offset(x, y), e, p);
      c.drawCircle(e, 0.38 * mm, dot);
      c.drawCircle(ui.Offset(x, y), 0.26 * mm, dot);
    }
  }

  void _guilloche(ui.Canvas c, ui.Rect r) {
    if (mono) return;
    final p = ui.Paint()
      ..color = const ui.Color(0xFFE3E6EB)
      ..strokeWidth = math.max(1, 0.08 * mm)
      ..style = ui.PaintingStyle.stroke;
    c.save();
    c.clipRect(r);
    for (var i = 0; i < 9; i++) {
      final path = ui.Path();
      for (var x = r.left; x <= r.right; x += 0.4 * mm) {
        final y =
            r.center.dy +
            math.sin((x - r.left) / (4.2 * mm) + i * 0.7) * r.height * 0.32 +
            (i - 4) * 0.5 * mm;
        x == r.left ? path.moveTo(x, y) : path.lineTo(x, y);
      }
      c.drawPath(path, p);
    }
    c.restore();
  }

  _Piece _chip(double width, double f, String label, int accent) {
    final hh = 3.0 * mm * f;
    final lp = para(
      label,
      size: 1.8 * mm * k * f,
      width: width,
      color: ink(_muted, _white),
      bold: true,
      align: TextAlign.right,
    );
    return (
      h: hh,
      draw: (c, y) {
        final r = ui.Rect.fromLTWH(0, y, width, hh);
        stroke(c, r, accent, _white, width: 0.18, radius: hh / 2);
        c.drawParagraph(lp, ui.Offset(-1.2 * mm, y + (hh - lp.height) / 2));
        c.drawParagraph(
          para(
            '_____ كم',
            size: 1.8 * mm * k * f,
            width: width,
            color: ink(_muted, _white),
            align: TextAlign.left,
          ),
          ui.Offset(1.2 * mm, y + (hh - lp.height) / 2),
        );
      },
    );
  }
}
