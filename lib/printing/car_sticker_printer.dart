/// رسم ملصق السيارة وطباعته: صورة بمقاس الملصق بالضبط، ثم أوامر بلغة الطابعة
/// (TSPL / ESC/POS / ZPL)، أو PDF بمقاسه لطابعة النظام والمشاركة.
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart' show TextAlign, TextDirection;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart' as printing;

import '../services/thermal_network_printer_service.dart';
import '../utils/app_logger.dart';
import 'car_sticker.dart';
import 'car_sticker_template_painter.dart';
import 'escpos_raster.dart';
import 'label_commands.dart';
import 'printer_connection.dart';
import 'receipt_design.dart';
import 'receipt_printer.dart' show PrintOutcome, PrintResult;
import 'receipt_renderer.dart';
import 'transports/bluetooth_transport.dart';

abstract final class CarStickerRenderer {
  /// يرسم الملصق. [scale] نقاط الصورة لكل نقطة طابعة: 1 للطباعة، وأكبر
  /// للمعاينة وPDF حتى يكون الرسم ناعماً. [monochrome] = طابعة حرارية.
  static Future<RenderedReceipt> render(
    CarStickerData data,
    CarStickerDesign design, {
    double scale = 1,
    bool monochrome = true,
  }) async {
    final template = design.template;
    if (template != null) {
      final mark = await NabooMark.load();
      try {
        return await StickerTemplatePainter(
          data,
          design,
          template,
          scale,
          monochrome,
          mark,
        ).paint();
      } finally {
        mark?.dispose();
      }
    }
    final logo = design.showLogo || design.qrLogo
        ? await _decode(data.logoBytes)
        : null;
    try {
      final p = _Painter(data, design, scale, monochrome, logo);
      return await p.paint();
    } finally {
      logo?.dispose();
    }
  }

  /// «ملصق القياس»: إطار على حافة الملصق، وسهم «أعلى»، والمقاس، وعلامات
  /// كل 5 مم. يُطبع بضبط الطابعة نفسه ليُعرف كيف يخرج الملصق.
  static Future<RenderedReceipt> calibration(
    CarStickerDesign design, {
    double scale = 1,
  }) async {
    final dims = design.dims;
    final mm = StickerSize.dotsPerMm * scale;
    final w = dims.widthDots * scale;
    final h = dims.heightDots * scale;
    final rec = ui.PictureRecorder();
    final c = ui.Canvas(rec);
    c.drawRect(
      ui.Rect.fromLTWH(0, 0, w, h),
      ui.Paint()..color = const ui.Color(0xFFFFFFFF),
    );
    final ink = ui.Paint()
      ..color = const ui.Color(0xFF000000)
      ..style = ui.PaintingStyle.stroke
      ..strokeWidth = 0.5 * mm;
    c.drawRect(ui.Rect.fromLTWH(0, 0, w, h).deflate(0.6 * mm), ink);
    // علامات كل 5 مم على الحافتين العليا واليسرى (10 مم أطول).
    final tick = ui.Paint()
      ..color = const ui.Color(0xFF000000)
      ..strokeWidth = 0.3 * mm;
    for (var x = 5.0; x * mm < w - mm; x += 5) {
      final len = (x % 10 == 0 ? 2.5 : 1.5) * mm;
      c.drawLine(ui.Offset(x * mm, 0), ui.Offset(x * mm, len), tick);
    }
    for (var y = 5.0; y * mm < h - mm; y += 5) {
      final len = (y % 10 == 0 ? 2.5 : 1.5) * mm;
      c.drawLine(ui.Offset(0, y * mm), ui.Offset(len, y * mm), tick);
    }
    // السهم «أعلى» في الثلث الأيمن.
    final ax = w * 0.78;
    final top = 4 * mm;
    final bottom = h - 4 * mm;
    final head = math.min(w * 0.12, (bottom - top) * 0.35);
    final arrow = ui.Paint()
      ..color = const ui.Color(0xFF000000)
      ..strokeWidth = 0.9 * mm
      ..strokeCap = ui.StrokeCap.round;
    c.drawLine(ui.Offset(ax, top + head * 0.4), ui.Offset(ax, bottom), arrow);
    c.drawPath(
      ui.Path()
        ..moveTo(ax, top)
        ..lineTo(ax - head * 0.55, top + head)
        ..lineTo(ax + head * 0.55, top + head)
        ..close(),
      ui.Paint()..color = const ui.Color(0xFF000000),
    );
    void text(String t, double size, double y, {bool bold = false}) {
      final pb =
          ui.ParagraphBuilder(
              ui.ParagraphStyle(
                textAlign: TextAlign.center,
                textDirection: TextDirection.rtl,
                fontFamily: 'Tajawal',
                fontSize: size,
                fontWeight: bold ? ui.FontWeight.w700 : ui.FontWeight.w400,
                maxLines: 1,
                ellipsis: '…',
              ),
            )
            ..pushStyle(ui.TextStyle(color: const ui.Color(0xFF000000)))
            ..addText(t);
      final para = pb.build()..layout(ui.ParagraphConstraints(width: w * 0.62));
      c.drawParagraph(para, ui.Offset(w * 0.06, y - para.height / 2));
    }

    final base = math.min(h / 6, w / 9);
    text('أعلى', base * 1.1, h * 0.24, bold: true);
    text(dims.label, base * 0.95, h * 0.5, bold: true);
    text('ملصق قياس · نابو', base * 0.6, h * 0.76);
    final pic = rec.endRecording();
    try {
      return RenderedReceipt(await pic.toImage(w.ceil(), h.ceil()), null);
    } finally {
      pic.dispose();
    }
  }

  static Future<ui.Image?> _decode(Uint8List? bytes) async {
    if (bytes == null || bytes.isEmpty) return null;
    try {
      final codec = await ui.instantiateImageCodec(bytes, targetWidth: 256);
      return (await codec.getNextFrame()).image;
    } catch (_) {
      return null;
    }
  }
}

class _Painter {
  _Painter(this.data, this.d, this.s, this.mono, this.logo)
    : w = d.dims.widthDots * s,
      h = d.dims.heightDots * s,
      pad = 2 * StickerSize.dotsPerMm * s;

  final CarStickerData data;
  final CarStickerDesign d;
  final double s;
  final bool mono;
  final ui.Image? logo;
  final double w;
  final double h;
  final double pad;
  ui.Rect? _logoRect;

  static const _black = ui.Color(0xFF000000);
  static const _white = ui.Color(0xFFFFFFFF);

  ui.Color _c(ReceiptColorSlot slot) =>
      mono ? _black : ui.Color(d.palette.of(slot));
  ui.Color get paper =>
      mono ? _white : ui.Color(d.palette.of(ReceiptColorSlot.paper));
  ui.Color get ink => _c(ReceiptColorSlot.ink);
  ui.Color get accent => _c(ReceiptColorSlot.accent);
  ui.Color get onAccent =>
      mono ? _white : ui.Color(d.palette.of(ReceiptColorSlot.onAccent));

  String get store => data.storeName.trim();
  String get plate => data.plate.trim();
  String get caption => d.caption.trim();

  Future<RenderedReceipt> paint() async {
    final rec = ui.PictureRecorder();
    final c = ui.Canvas(rec);
    c.drawRect(ui.Rect.fromLTWH(0, 0, w, h), ui.Paint()..color = paper);
    // المربع والطولي لا يتسعان للكتابة بجانب الرمز: الرمز بالوسط والكتابة تحته.
    final layout = w / h < 1.15 && d.layout != StickerLayout.qrOnly
        ? StickerLayout.qrCenter
        : d.layout;
    switch (layout) {
      case StickerLayout.qrSide:
        await _side(c, ui.Rect.fromLTWH(0, 0, w, h), withStore: true);
      case StickerLayout.framed:
        final stroke = 0.5 * StickerSize.dotsPerMm * s;
        final r = ui.Rect.fromLTWH(0, 0, w, h).deflate(pad * 0.55);
        c.drawRRect(
          ui.RRect.fromRectAndRadius(r, ui.Radius.circular(pad * 0.9)),
          ui.Paint()
            ..color = accent
            ..style = ui.PaintingStyle.stroke
            ..strokeWidth = stroke,
        );
        await _side(c, r.deflate(stroke), withStore: true, inset: pad * 0.6);
      case StickerLayout.banner:
        await _banner(c);
      case StickerLayout.qrCenter:
        await _center(c);
      case StickerLayout.qrOnly:
        final q = math.min(w, h) - pad * 2;
        await _qr(c, (w - q) / 2, (h - q) / 2, q);
    }
    final pic = rec.endRecording();
    final img = await pic.toImage(w.round(), h.round());
    pic.dispose();
    return RenderedReceipt(img, _logoRect);
  }

  // ---------------------------------------------------------------- الأجزاء

  Future<void> _qr(ui.Canvas c, double x, double y, double side) async {
    final img = await ReceiptRenderer.qrImage(
      data.url,
      design: d.qrDesign,
      side: side.floorToDouble(),
      monochrome: mono,
      logoBytes: d.qrLogo ? data.logoBytes : null,
    );
    c.drawImage(
      img,
      ui.Offset(x.roundToDouble(), y.roundToDouble()),
      ui.Paint(),
    );
    img.dispose();
  }

  /// الرمز في جهة والكتابة في الجهة الأخرى داخل [r].
  Future<void> _side(
    ui.Canvas c,
    ui.Rect r, {
    required bool withStore,
    bool withPlate = true,
    bool withLogo = true,
    double? inset,
  }) async {
    final p = inset ?? pad;
    final q = math.min(r.height - p * 2, r.width * 0.5);
    await _qr(c, r.left + p, r.top + (r.height - q) / 2, q);
    final col = ui.Rect.fromLTRB(
      r.left + p * 2 + q,
      r.top + p,
      r.right - p,
      r.bottom - p,
    );
    _stack(c, col, [
      if (withLogo && d.showLogo && logo != null) _Item.logo,
      if (withStore && d.showStoreName && store.isNotEmpty) _Item.store,
      if (withPlate && d.showPlate && plate.isNotEmpty) _Item.plate,
      if (d.showCaption && caption.isNotEmpty) _Item.caption,
    ]);
  }

  Future<void> _banner(ui.Canvas c) async {
    final bh = h * 0.27;
    c.drawRect(ui.Rect.fromLTWH(0, 0, w, bh), ui.Paint()..color = accent);
    final title = d.showStoreName && store.isNotEmpty
        ? store
        : (d.showPlate ? plate : '');
    var textLeft = pad;
    var textRight = w - pad;
    if (d.showLogo && logo != null) {
      final lh = bh - pad * 0.8;
      final lw = math.min(lh * logo!.width / logo!.height, w * 0.3);
      final lr = ui.Rect.fromLTWH(w - pad - lw, (bh - lh) / 2, lw, lh);
      _drawLogo(c, lr);
      textRight = lr.left - pad * 0.5;
    }
    if (title.isNotEmpty) {
      final para = _fit(
        title,
        width: textRight - textLeft,
        maxHeight: bh - pad * 0.6,
        size: bh * 0.55 * d.textSize.scale,
        bold: true,
        color: onAccent,
        maxLines: 1,
      );
      c.drawParagraph(para, ui.Offset(textLeft, (bh - para.height) / 2));
    }
    final plateInBanner = !(d.showStoreName && store.isNotEmpty);
    await _side(
      c,
      ui.Rect.fromLTRB(0, bh, w, h),
      withStore: false,
      withPlate: !plateInBanner,
      withLogo: false,
      inset: pad * 0.8,
    );
  }

  Future<void> _center(ui.Canvas c) async {
    final line = [
      if (d.showStoreName && store.isNotEmpty) store,
      if (d.showPlate && plate.isNotEmpty) plate,
    ].join(' · ');
    final tw = w - pad * 2;
    final paras = <ui.Paragraph>[];
    if (line.isNotEmpty) {
      paras.add(
        _fit(
          line,
          width: tw,
          maxHeight: h * 0.16,
          size: h * 0.12 * d.textSize.scale,
          bold: true,
          color: ink,
          maxLines: 1,
        ),
      );
    }
    if (d.showCaption && caption.isNotEmpty) {
      paras.add(
        _fit(
          caption,
          width: tw,
          maxHeight: h * 0.12,
          size: h * 0.08 * d.textSize.scale,
          color: ink,
          maxLines: 1,
        ),
      );
    }
    final gap = pad * 0.35;
    final textH =
        paras.fold<double>(0, (a, p) => a + p.height) + gap * paras.length;
    final q = math.min(h - pad * 2 - textH, w - pad * 2);
    final top = (h - q - textH) / 2;
    await _qr(c, (w - q) / 2, top, q);
    var y = top + q + gap;
    for (final p in paras) {
      c.drawParagraph(p, ui.Offset(pad, y));
      y += p.height + gap;
    }
  }

  // ---------------------------------------------------------------- الكتابة

  /// يرصّ الأجزاء عمودياً في وسط [r]، ويصغّرها معاً حتى تتسع.
  void _stack(ui.Canvas c, ui.Rect r, List<_Item> items) {
    if (items.isEmpty || r.width <= 4 || r.height <= 4) return;
    final gap = h * 0.035;
    for (var k = 1.0; k >= 0.4; k -= 0.05) {
      final built = [for (final it in items) _build(it, r.width, k)];
      final total =
          built.fold<double>(0, (a, b) => a + b.height) +
          gap * (built.length - 1);
      final cut = built.any((b) => b.cut);
      if ((total <= r.height && !cut) || k <= 0.41) {
        var y = r.top + math.max(0, (r.height - total) / 2);
        for (final b in built) {
          b.draw(c, ui.Offset(r.left, y), r.width);
          y += b.height + gap;
        }
        return;
      }
    }
  }

  _Built _build(_Item it, double width, double k) {
    final t = d.textSize.scale * k;
    switch (it) {
      case _Item.logo:
        final lh = h * 0.24 * k;
        final lw = math.min(lh * logo!.width / logo!.height, width);
        final realH = lw * logo!.height / logo!.width;
        return _Built(realH, (c, o, cw) {
          _drawLogo(c, ui.Rect.fromLTWH(o.dx + (cw - lw) / 2, o.dy, lw, realH));
        });
      case _Item.store:
        final p = _para(
          store,
          size: h * 0.14 * t,
          width: width,
          bold: true,
          color: ink,
          maxLines: 2,
        );
        return _Built(
          p.height,
          (c, o, _) => c.drawParagraph(p, o),
          cut: p.didExceedMaxLines,
        );
      case _Item.plate:
        final p = _para(
          plate,
          size: h * 0.12 * t,
          width: width - pad,
          bold: true,
          color: ink,
          maxLines: 1,
        );
        final box = p.height + pad * 0.5;
        return _Built(box, (c, o, cw) {
          final bw = math.min(cw, p.longestLine + pad * 1.2);
          final rr = ui.RRect.fromRectAndRadius(
            ui.Rect.fromLTWH(o.dx + (cw - bw) / 2, o.dy, bw, box),
            ui.Radius.circular(pad * 0.4),
          );
          c.drawRRect(
            rr,
            ui.Paint()
              ..color = accent
              ..style = ui.PaintingStyle.stroke
              ..strokeWidth = math.max(1, 0.3 * StickerSize.dotsPerMm * s),
          );
          c.drawParagraph(p, ui.Offset(o.dx + pad * 0.5, o.dy + pad * 0.25));
        }, cut: p.didExceedMaxLines);
      case _Item.caption:
        final p = _para(
          caption,
          size: h * 0.085 * t,
          width: width,
          color: ink,
          maxLines: 3,
        );
        return _Built(
          p.height,
          (c, o, _) => c.drawParagraph(p, o),
          cut: p.didExceedMaxLines,
        );
    }
  }

  void _drawLogo(ui.Canvas c, ui.Rect r) {
    final img = logo;
    if (img == null) return;
    c.drawImageRect(
      img,
      ui.Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble()),
      r,
      ui.Paint()..filterQuality = ui.FilterQuality.high,
    );
    _logoRect = _logoRect == null ? r : _logoRect!.expandToInclude(r);
  }

  ui.Paragraph _para(
    String text, {
    required double size,
    required double width,
    required ui.Color color,
    bool bold = false,
    int maxLines = 2,
  }) {
    final b =
        ui.ParagraphBuilder(
            ui.ParagraphStyle(
              textDirection: TextDirection.rtl,
              textAlign: TextAlign.center,
              maxLines: maxLines,
              ellipsis: '…',
              fontFamily: d.font.family,
              fontSize: size,
              height: 1.15,
            ),
          )
          ..pushStyle(
            ui.TextStyle(
              color: color,
              fontFamily: d.font.family,
              fontSize: size,
              fontWeight: bold ? ui.FontWeight.w800 : ui.FontWeight.w600,
            ),
          )
          ..addText(text);
    return b.build()..layout(ui.ParagraphConstraints(width: width));
  }

  /// أكبر خط يتسع في [maxHeight] بلا قطع.
  ui.Paragraph _fit(
    String text, {
    required double width,
    required double maxHeight,
    required double size,
    required ui.Color color,
    bool bold = false,
    int maxLines = 1,
  }) {
    var sz = size;
    var p = _para(
      text,
      size: sz,
      width: width,
      color: color,
      bold: bold,
      maxLines: maxLines,
    );
    while ((p.height > maxHeight || p.didExceedMaxLines) && sz > size * 0.4) {
      sz *= 0.92;
      p = _para(
        text,
        size: sz,
        width: width,
        color: color,
        bold: bold,
        maxLines: maxLines,
      );
    }
    return p;
  }
}

enum _Item { logo, store, plate, caption }

class _Built {
  _Built(this.height, this.draw, {this.cut = false});
  final double height;

  /// النص لم يتسع وقُطع بـ «…»: نصغّر الخط بدل القطع.
  final bool cut;
  final void Function(ui.Canvas c, ui.Offset o, double width) draw;
}

/// طباعة الملصق ومشاركته.
abstract final class CarStickerPrinter {
  /// لاستبدال الإرسال في الاختبارات.
  @visibleForTesting
  static Future<void> Function(LabelPrinterConnection, Uint8List) sendBytes =
      _sendBytes;

  /// أوامر الملصق بلغة الطابعة.
  ///
  /// [setup] ضبط الملصق في هذه الطابعة: الاتجاه، والفراغ، والإزاحة، وعرض
  /// الرأس. الصورة تُدار وتُزاح قبل الأوامر، فتعمل اللغات الثلاث بالطريقة
  /// نفسها.
  static Future<Uint8List> commands(
    RenderedReceipt rendered,
    CarStickerDesign design,
    PrinterLanguage language, {
    int copies = 1,
    LabelPrinterConnection setup = const LabelPrinterConnection(),
  }) async {
    final bmp = await MonoBitmap.fromRendered(rendered);
    return pageCommands(
      LabelPage(bmp.width, bmp.height, bmp.bits),
      design.dims,
      language,
      copies: copies,
      setup: setup,
    );
  }

  /// أوامر صفحة واحدة بمقاس [size] (ملصق السيارة أو صف ملصقات الباركود).
  static Uint8List pageCommands(
    LabelPage raw,
    StickerDims size,
    PrinterLanguage language, {
    int copies = 1,
    LabelPrinterConnection setup = const LabelPrinterConnection(),
  }) {
    final page = placePage(
      raw,
      setup,
      escpos: language == PrinterLanguage.escpos,
    );
    final continuous = setup.continuousFor(size);
    final (across, along) = setup.physicalFor(size);
    const dpm = StickerSize.dotsPerMm;
    return switch (language) {
      PrinterLanguage.tspl => LabelCommands.tspl(
        page,
        widthMm: across,
        heightMm: along,
        gapMm: continuous ? 0 : setup.gapMm,
        copies: copies,
      ),
      PrinterLanguage.zpl => LabelCommands.zpl(page, copies: copies),
      PrinterLanguage.escpos => LabelCommands.escpos(
        page,
        feed: continuous
            ? EscposFeed.roll
            : setup.media == LabelMedia.sensor
            ? EscposFeed.sensor
            : EscposFeed.gap,
        gapDots: (setup.gapMm * dpm).round(),
        copies: copies,
      ),
    };
  }

  /// صورة الملصق كما تخرج من الطابعة: مدارة، ثم مزاحة، ثم (لطابعة الوصل)
  /// بعرض رأسها.
  static LabelPage placePage(
    LabelPage page,
    LabelPrinterConnection setup, {
    bool escpos = false,
  }) {
    const dpm = StickerSize.dotsPerMm;
    var p = page
        .rotated(setup.turns)
        .shifted(
          (setup.shiftXMm * dpm).round(),
          (setup.shiftYMm * dpm).round(),
        );
    if (escpos && setup.headMm > 0) p = p.fittedToHead(setup.headMm * dpm);
    return p;
  }

  /// يطبع الملصق على طابعة الملصقات. لا يرمي أبداً.
  static Future<PrintResult> print(
    CarStickerData data,
    CarStickerDesign design,
    LabelPrinterConnection conn, {
    int copies = 1,
    bool calibration = false,
  }) async {
    if (!conn.isConfigured) {
      return const PrintResult(
        PrintOutcome.notConfigured,
        'لم تُربط طابعة ملصقات بهذا الجهاز.',
      );
    }
    try {
      if (conn.type == PrinterType.system) {
        final pdf = await pdfBytes(
          data,
          design,
          monochrome: false,
          turns: conn.turns,
          calibration: calibration,
        );
        await printing.Printing.layoutPdf(
          onLayout: (_) async => pdf,
          format: _pdfFormat(design, conn.turns),
          name: calibration ? 'sticker-calibration' : 'car-sticker',
        );
        return const PrintResult(PrintOutcome.printed);
      }
      final rendered = calibration
          ? await CarStickerRenderer.calibration(design)
          : await CarStickerRenderer.render(data, design);
      try {
        final bytes = await commands(
          rendered,
          design,
          conn.language,
          copies: copies,
          setup: conn,
        );
        await sendBytes(conn, bytes);
      } finally {
        rendered.dispose();
      }
      return const PrintResult(PrintOutcome.printed);
    } catch (e, st) {
      AppLogger.error('CarStickerPrinter', 'print', e, st);
      return PrintResult(PrintOutcome.failed, _friendly(e));
    }
  }

  /// يرسل أوامر جاهزة لطابعة الملصقات (يمر عبر [sendBytes] في الاختبارات).
  static Future<void> send(LabelPrinterConnection conn, Uint8List bytes) =>
      sendBytes(conn, bytes);

  static String friendlyError(Object e) => _friendly(e);

  static Future<void> _sendBytes(
    LabelPrinterConnection conn,
    Uint8List bytes,
  ) async {
    switch (conn.type) {
      case PrinterType.bluetooth:
        await BluetoothTransport.send(conn.btAddress, bytes);
      case PrinterType.lan:
        await ThermalNetworkPrinterService.instance.sendBytes(
          host: conn.lanHost,
          port: conn.lanPort,
          payload: bytes,
          timeoutMs: 6000,
        );
      case PrinterType.system:
      case PrinterType.none:
        return;
    }
  }

  static PdfPageFormat _pdfFormat(CarStickerDesign d, [int turns = 0]) =>
      turns.isOdd
      ? PdfPageFormat(
          d.dims.heightMm * PdfPageFormat.mm,
          d.dims.widthMm * PdfPageFormat.mm,
        )
      : PdfPageFormat(
          d.dims.paperWidth * PdfPageFormat.mm,
          d.dims.heightMm * PdfPageFormat.mm,
        );

  /// PDF بمقاس الملصق الحقيقي (للمشاركة ولطابعة النظام). [turns] يدير
  /// الصفحة كما تُركّب اللفّة في طابعة النظام.
  static Future<Uint8List> pdfBytes(
    CarStickerData data,
    CarStickerDesign design, {
    bool monochrome = false,
    int turns = 0,
    bool calibration = false,
  }) async {
    final rendered = calibration
        ? await CarStickerRenderer.calibration(design, scale: 4)
        : await CarStickerRenderer.render(
            data,
            design,
            scale: 4,
            monochrome: monochrome,
          );
    try {
      final image = pw.MemoryImage(await rendered.pngBytes());
      final doc = pw.Document();
      final size = design.dims;
      final t = turns % 4;
      final pic = pw.Image(
        image,
        width: size.widthMm * PdfPageFormat.mm,
        height: size.heightMm * PdfPageFormat.mm,
      );
      doc.addPage(
        pw.Page(
          pageFormat: _pdfFormat(design, t),
          margin: pw.EdgeInsets.zero,
          build: (_) => pw.Center(
            child: switch (t) {
              0 => pic,
              2 => pw.Transform.rotate(angle: math.pi, child: pic),
              // pdf يدور عكس عقارب الساعة بالزاوية الموجبة.
              1 => pw.Transform.rotateBox(angle: -math.pi / 2, child: pic),
              _ => pw.Transform.rotateBox(angle: math.pi / 2, child: pic),
            },
          ),
        ),
      );
      return doc.save();
    } finally {
      rendered.dispose();
    }
  }

  static Future<void> sharePdf(
    CarStickerData data,
    CarStickerDesign design,
  ) async {
    final bytes = await pdfBytes(data, design);
    await printing.Printing.sharePdf(bytes: bytes, filename: 'car-sticker.pdf');
  }

  static String _friendly(Object e) {
    if (e is StateError) return e.message;
    final s = e.toString();
    if (s.contains('SocketException') || s.contains('Connection refused')) {
      return 'تعذر الوصول لطابعة الملصقات. تأكد أنها مشغّلة وعلى نفس الشبكة.';
    }
    return 'تعذرت طباعة الملصق: $s';
  }
}
