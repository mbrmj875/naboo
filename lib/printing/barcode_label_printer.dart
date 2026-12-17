/// طباعة ملصقات الباركود على طابعة الملصقات (نفس طريق ملصق السيارة).
///
/// كل منتج يُرسم مرة واحدة، ثم تُرتَّب الملصقات صفوفاً بعدد ملصقات الصف في
/// اللفّة، وكل صف صفحة واحدة تُدار وتُزاح بضبط الطابعة نفسه. الصفوف المتطابقة
/// المتتالية تُرسل صفحةً واحدة بعدد نسخ، والإرسال على دفعات مع تقدّم وإيقاف.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart' as printing;

import '../utils/app_logger.dart';
import 'barcode_label.dart';
import 'car_sticker.dart';
import 'car_sticker_printer.dart';
import 'escpos_raster.dart';
import 'label_commands.dart';
import 'printer_connection.dart';
import 'receipt_printer.dart' show PrintOutcome, PrintResult;

/// منتج وعدد ملصقاته.
class BarcodeLabelJob {
  const BarcodeLabelJob(this.data, this.copies);

  final BarcodeLabelData data;
  final int copies;
}

/// صف في اللفّة: فهارس المنتجات فيه، وكم مرة يتكرر متتالياً.
typedef LabelRow = ({List<int> items, int repeat});

abstract final class BarcodeLabelPrinter {
  /// صفحات أكثر من هذا تُرسل على دفعات حتى لا تنتظر الطابعة طويلاً.
  static const chunkPages = 12;

  /// أكثر نسخ تقبلها أوامر الملصقات للصفحة الواحدة.
  static const maxCopies = 20;

  static int totalLabels(List<BarcodeLabelJob> jobs) =>
      jobs.fold(0, (a, j) => a + math.max(0, j.copies));

  /// يرتّب الملصقات صفوفاً بطول [perRow]. الصفوف المتطابقة المتتالية تُجمع
  /// (مثلاً 10 نسخ من منتج واحد بصفين = صف واحد ×5).
  static List<LabelRow> rows(List<int> copies, int perRow) {
    final flat = <int>[
      for (var i = 0; i < copies.length; i++)
        for (var c = 0; c < copies[i]; c++) i,
    ];
    final out = <LabelRow>[];
    for (var i = 0; i < flat.length; i += perRow) {
      final row = flat.sublist(i, math.min(i + perRow, flat.length));
      if (out.isNotEmpty && _same(out.last.items, row)) {
        final last = out.removeLast();
        out.add((items: last.items, repeat: last.repeat + 1));
      } else {
        out.add((items: row, repeat: 1));
      }
    }
    return out;
  }

  static bool _same(List<int> a, List<int> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  /// صفحة صف: الملصقات جنباً إلى جنب يفصلها فراغ الأعمدة.
  static LabelPage rowPage(
    List<LabelPage> labels,
    List<int> items,
    BarcodeLabelPaper paper,
  ) {
    const dpm = StickerSize.dotsPerMm;
    final w = (paper.rowWidthMm * dpm).round();
    final h = (paper.heightMm * dpm).round();
    final bpr = (w + 7) >> 3;
    final bits = Uint8List(bpr * h);
    for (var col = 0; col < items.length; col++) {
      final src = labels[items[col]];
      final x0 = ((paper.widthMm + paper.columnGapMm) * col * dpm).round();
      for (var y = 0; y < math.min(h, src.height); y++) {
        for (var x = 0; x < src.width; x++) {
          final tx = x0 + x;
          if (tx >= w) break;
          if (src.isBlack(x, y)) bits[y * bpr + (tx >> 3)] |= 0x80 >> (tx & 7);
        }
      }
    }
    return LabelPage(w, h, bits);
  }

  /// أوامر الطباعة كاملة، دفعةً دفعة.
  static Future<List<Uint8List>> commandChunks(
    List<BarcodeLabelJob> jobs,
    BarcodeLabelDesign design,
    BarcodeLabelPaper paper,
    LabelPrinterConnection setup,
  ) async {
    final placed = design.onPaper(paper);
    final labels = <LabelPage>[];
    for (final j in jobs) {
      final r = await BarcodeLabelRenderer.render(j.data, placed);
      try {
        final bmp = await MonoBitmap.fromRendered(r);
        labels.add(LabelPage(bmp.width, bmp.height, bmp.bits));
      } finally {
        r.dispose();
      }
    }
    final chunks = <Uint8List>[];
    var b = BytesBuilder(copy: false);
    var pages = 0;
    for (final row in rows([for (final j in jobs) j.copies], paper.perRow)) {
      final page = rowPage(labels, row.items, paper);
      // أوامر الطابعات تقبل حتى [maxCopies] نسخة للصفحة الواحدة.
      for (var left = row.repeat; left > 0; left -= maxCopies) {
        b.add(
          CarStickerPrinter.pageCommands(
            page,
            paper.rowDims,
            setup.language,
            copies: math.min(left, maxCopies),
            setup: setup,
          ),
        );
        if (++pages >= chunkPages) {
          chunks.add(b.takeBytes());
          b = BytesBuilder(copy: false);
          pages = 0;
        }
      }
    }
    if (pages > 0) chunks.add(b.takeBytes());
    return chunks;
  }

  /// يطبع الملصقات. لا يرمي أبداً. [onProgress] بعدد الدفعات المرسلة،
  /// و[cancelled] يوقف قبل الدفعة التالية.
  static Future<PrintResult> print(
    List<BarcodeLabelJob> jobs,
    BarcodeLabelDesign design,
    BarcodeLabelPaper paper,
    LabelPrinterConnection conn, {
    void Function(int sent, int total)? onProgress,
    bool Function()? cancelled,
  }) async {
    if (!conn.isConfigured) {
      return const PrintResult(
        PrintOutcome.notConfigured,
        'لم تُربط طابعة ملصقات بهذا الجهاز.',
      );
    }
    final live = [for (final j in jobs) if (j.copies > 0) j];
    if (live.isEmpty) {
      return const PrintResult(PrintOutcome.failed, 'لا توجد ملصقات للطباعة.');
    }
    try {
      if (conn.type == PrinterType.system) {
        final pdf = await pdfBytes(live, design, paper, turns: conn.turns);
        final ok = await printing.Printing.layoutPdf(
          onLayout: (_) async => pdf,
          format: _pageFormat(paper, conn.turns),
          name: 'barcode-labels',
        );
        return ok
            ? const PrintResult(PrintOutcome.printed)
            : const PrintResult(PrintOutcome.failed, 'أُلغيت الطباعة.');
      }
      final chunks = await commandChunks(live, design, paper, conn);
      for (var i = 0; i < chunks.length; i++) {
        if (cancelled?.call() ?? false) {
          return PrintResult(
            PrintOutcome.failed,
            i == 0 ? 'أُلغيت الطباعة.' : 'أُوقفت الطباعة بعد جزء من الملصقات.',
          );
        }
        await CarStickerPrinter.send(conn, chunks[i]);
        onProgress?.call(i + 1, chunks.length);
      }
      return const PrintResult(PrintOutcome.printed);
    } catch (e, st) {
      AppLogger.error('BarcodeLabelPrinter', 'print', e, st);
      return PrintResult(PrintOutcome.failed, CarStickerPrinter.friendlyError(e));
    }
  }

  static PdfPageFormat _pageFormat(BarcodeLabelPaper p, int turns) {
    const mm = PdfPageFormat.mm;
    return turns.isOdd
        ? PdfPageFormat(p.heightMm * mm, p.rowWidthMm * mm)
        : PdfPageFormat(p.rowWidthMm * mm, p.heightMm * mm);
  }

  /// PDF بصفحة لكل صف (لطابعة النظام وللمشاركة).
  static Future<Uint8List> pdfBytes(
    List<BarcodeLabelJob> jobs,
    BarcodeLabelDesign design,
    BarcodeLabelPaper paper, {
    int turns = 0,
  }) async {
    const mm = PdfPageFormat.mm;
    final placed = design.onPaper(paper);
    final images = <pw.MemoryImage>[];
    for (final j in jobs) {
      final r = await BarcodeLabelRenderer.render(j.data, placed, scale: 4);
      try {
        images.add(pw.MemoryImage(await r.pngBytes()));
      } finally {
        r.dispose();
      }
    }
    final t = turns % 4;
    final doc = pw.Document();
    for (final row in rows([for (final j in jobs) j.copies], paper.perRow)) {
      final strip = pw.SizedBox(
        width: paper.rowWidthMm * mm,
        height: paper.heightMm * mm,
        child: pw.Row(
          children: [
            for (var i = 0; i < row.items.length; i++) ...[
              if (i > 0) pw.SizedBox(width: paper.columnGapMm * mm),
              pw.Image(
                images[row.items[i]],
                width: paper.widthMm * mm,
                height: paper.heightMm * mm,
              ),
            ],
          ],
        ),
      );
      for (var c = 0; c < row.repeat; c++) {
        doc.addPage(
          pw.Page(
            pageFormat: _pageFormat(paper, t),
            margin: pw.EdgeInsets.zero,
            build: (_) => pw.Center(
              child: switch (t) {
                0 => strip,
                2 => pw.Transform.rotate(angle: math.pi, child: strip),
                1 => pw.Transform.rotateBox(angle: -math.pi / 2, child: strip),
                _ => pw.Transform.rotateBox(angle: math.pi / 2, child: strip),
              },
            ),
          ),
        );
      }
    }
    return doc.save();
  }

  static Future<void> sharePdf(
    List<BarcodeLabelJob> jobs,
    BarcodeLabelDesign design,
    BarcodeLabelPaper paper,
  ) async {
    final bytes = await pdfBytes(jobs, design, paper);
    await printing.Printing.sharePdf(
      bytes: bytes,
      filename: 'barcode-labels.pdf',
    );
  }
}
