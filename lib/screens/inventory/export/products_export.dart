import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:image/image.dart' as img;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart' as printing;
import 'package:share_plus/share_plus.dart';

import '../../../models/print_settings_data.dart';
import '../../../printing/escpos_raster.dart';
import '../../../printing/printer_connection.dart';
import '../../../printing/receipt_renderer.dart' show ReceiptPaper;
import '../../../printing/transports/bluetooth_transport.dart';
import '../../../services/print_settings_repository.dart';
import '../../../services/thermal_network_printer_service.dart';
import '../../../utils/app_logger.dart';
import '../../../utils/iraqi_currency_format.dart';
import '../../../utils/simple_xlsx.dart';
import '../../../utils/stock_qty_format.dart';
import 'products_export_rows.dart';

/// صيغ إخراج قائمة المنتجات (docs/specs/products_export_plan_ar.md).
enum ProductsExportFormat { print, pdf, xlsx }

/// ما يُطبع أو يُصدَّر: الأسطر، وهل يظهر سعر الشراء، وبيانات المحل.
class ProductsExportDoc {
  ProductsExportDoc({
    required this.rows,
    required this.showBuy,
    required this.storeName,
    this.logo,
    DateTime? at,
  }) : at = at ?? DateTime.now(),
       summary = ProductExportSummary.of(rows);

  final List<ProductExportRow> rows;

  /// سعر الشراء وقيمته: للمالك ومن يدير المنتجات فقط.
  final bool showBuy;
  final String storeName;
  final Uint8List? logo;
  final DateTime at;
  final ProductExportSummary summary;

  List<String> get headers => [
    'اسم المنتج',
    'التصنيف',
    'الماركة',
    'المخزن',
    if (showBuy) 'سعر الشراء',
    'سعر البيع',
    'الكمية',
  ];

  String get dateText =>
      '${at.year}/${at.month.toString().padLeft(2, '0')}/${at.day.toString().padLeft(2, '0')}';

  String get fileStem =>
      'products_${at.year}-${at.month.toString().padLeft(2, '0')}-${at.day.toString().padLeft(2, '0')}';
}

abstract final class ProductsExport {
  /// يبني المستند من أرقام المنتجات بترتيبها، بشعار المحل واسمه.
  static Future<ProductsExportDoc> prepare(
    List<int> ids, {
    required bool showBuy,
    PrintSettingsData? branding,
  }) async {
    final rows = await ProductsExportRows.load(ids);
    final s = branding ?? await PrintSettingsRepository.instance.load();
    return ProductsExportDoc(
      rows: rows,
      showBuy: showBuy,
      storeName: s.storeTitleLine.trim(),
      logo: s.storeLogoBytes,
    );
  }

  static String _m(double v) => IraqiCurrencyFormat.formatInt(v.round());

  // ───────────────────────── Excel ─────────────────────────

  /// الكمية رقماً للقطع (تُجمع في Excel)، ونصاً بوحدتها للتر والكيلو.
  static Object? _xQty(ProductExportRow r) {
    if (!r.tracked) return null;
    if (r.unit.isEmpty) return r.qty;
    return r.qtyText;
  }

  static List<List<Object?>> xlsxRows(ProductsExportDoc d) => [
    for (final r in d.rows)
      [
        r.name,
        r.category.isEmpty ? null : r.category,
        r.brand.isEmpty ? null : r.brand,
        r.place,
        if (d.showBuy) r.buyPrice,
        r.sellPrice,
        _xQty(r),
      ],
  ];

  static List<List<Object?>> summaryLines(ProductsExportDoc d) => [
    ['عدد المنتجات', d.summary.products],
    if (d.showBuy) ['قيمة المخزون بسعر الشراء', d.summary.buyValue.round()],
    ['قيمة المخزون بسعر البيع', d.summary.sellValue.round()],
  ];

  static Uint8List buildXlsx(ProductsExportDoc d) {
    final logo = _xlsxLogo(d.logo);
    // مع الشعار في A1 يُكتب الاسم في B1 فيمتد يساراً بلا تداخل.
    List<Object?> at(String v) => logo == null ? [v] : [null, v];
    return SimpleXlsx.build(
      sheetName: 'المنتجات',
      titleRows: [
        at(d.storeName.isEmpty ? 'قائمة المنتجات' : d.storeName),
        at('قائمة المنتجات · ${d.dateText}'),
        const [],
      ],
      headers: d.headers,
      rows: xlsxRows(d),
      footerRows: [const [], ...summaryLines(d)],
      columnWidths: [30, 16, 16, 14, if (d.showBuy) 13, 13, 12],
      image: logo,
    );
  }

  /// الشعار PNG بارتفاع ثابت للورقة؛ صيغة لا تُقرأ = بلا شعار.
  static XlsxImage? _xlsxLogo(Uint8List? bytes) {
    if (bytes == null || bytes.isEmpty) return null;
    try {
      final src = img.decodeImage(bytes);
      if (src == null) return null;
      final small = src.height > 160 ? img.copyResize(src, height: 160) : src;
      const h = 44.0;
      return XlsxImage(
        bytes: Uint8List.fromList(img.encodePng(small)),
        ext: 'png',
        widthPt: h * small.width / small.height,
        heightPt: h,
      );
    } catch (e) {
      AppLogger.warn('ProductsExport', 'xlsx logo skipped: $e');
      return null;
    }
  }

  // ───────────────────────── PDF ─────────────────────────

  static Future<pw.ThemeData> _theme() async {
    Future<pw.Font> font(String p) async =>
        pw.Font.ttf(await rootBundle.load('assets/fonts/$p'));
    final ar = await font('NotoNaskhArabic-Regular.ttf');
    final arBold = await font('NotoNaskhArabic-Bold.ttf');
    final la = await font('Tajawal-Regular.ttf');
    final laBold = await font('Tajawal-Bold.ttf');
    _la = la;
    _laBold = laBold;
    return pw.ThemeData.withFont(
      base: ar,
      bold: arBold,
      fontFallback: [la, laBold],
    );
  }

  static final _arabic = RegExp(r'[؀-ۿ]');

  static pw.Font? _la;
  static pw.Font? _laBold;

  /// نص بلا حروف عربية (اسم إنجليزي، رقم) يُكتب من اليسار بخط لاتيني كامل
  /// (خط النسخ بلا حروف لاتينية فيختلط العريض بالعادي)، وإلا انقلب.
  static pw.Text _txt(String v, {pw.TextStyle? style, int? maxLines}) {
    final ar = _arabic.hasMatch(v);
    var st = style;
    if (!ar && _la != null) {
      final bold = style?.fontWeight == pw.FontWeight.bold;
      st = (style ?? const pw.TextStyle()).copyWith(
        font: bold ? _laBold : _la,
        fontBold: _laBold,
      );
    }
    return pw.Text(
      v,
      style: st,
      maxLines: maxLines,
      textDirection: ar ? pw.TextDirection.rtl : pw.TextDirection.ltr,
    );
  }

  /// أجزاء مفصولة بـ« · »، كل جزء باتجاهه (اسم الماركة الإنجليزي لا ينقلب).
  /// الجزء نص أو ودجت جاهز.
  static pw.Widget _parts(List<Object> parts, pw.TextStyle style) {
    final xs = [
      for (final p in parts)
        if (p is pw.Widget) p else if ('$p'.trim().isNotEmpty) '$p',
    ];
    return pw.Wrap(
      children: [
        for (var k = 0; k < xs.length; k++) ...[
          if (k > 0) pw.Text(' · ', style: style),
          xs[k] is pw.Widget
              ? xs[k] as pw.Widget
              : _txt(xs[k] as String, style: style),
        ],
      ],
    );
  }

  /// الكمية: الرقم من اليسار (−1 لا ينقلب «1-») ثم الوحدة.
  static pw.Widget _qty(
    ProductExportRow r,
    pw.TextStyle style, {
    String? label,
  }) {
    final neg = r.tracked && r.qty < 0;
    final n = r.tracked ? StockQtyFormat.format(r.qty.abs()) : '—';
    // صفّ من اليمين: الرقم ثم علامة السالب على يساره، فيُقرأ «-1» دائماً.
    return pw.Row(
      mainAxisSize: pw.MainAxisSize.min,
      children: [
        if (label != null) pw.Text('$label ', style: style),
        _txt(n, style: style),
        if (neg) _txt('-', style: style),
        if (r.tracked && r.unit.isNotEmpty) pw.Text(' ${r.unit}', style: style),
      ],
    );
  }

  static pw.ImageProvider? _pdfLogo(Uint8List? bytes) {
    if (bytes == null || bytes.isEmpty) return null;
    try {
      return pw.MemoryImage(bytes);
    } catch (e) {
      AppLogger.warn('ProductsExport', 'pdf logo skipped: $e');
      return null;
    }
  }

  static const _gold = PdfColor.fromInt(0xFFB8860B);
  static const _head = PdfColor.fromInt(0xFFF3E7B3);

  /// ورقة A4 أو A5: جدول كامل. لفافة حرارية: بطاقة مضغوطة لكل سطر.
  static Future<Uint8List> buildPdf(
    ProductsExportDoc d, {
    ReceiptPaper paper = ReceiptPaper.a4,
  }) async {
    final theme = await _theme();
    final logo = _pdfLogo(d.logo);
    final doc = pw.Document(title: 'قائمة المنتجات');
    if (paper.isRoll) {
      doc.addPage(_rollPage(d, paper, theme, logo));
    } else {
      doc.addPage(_sheetPage(d, paper, theme, logo));
    }
    return doc.save();
  }

  static pw.Widget _header(
    ProductsExportDoc d,
    pw.ImageProvider? logo, {
    required double logoH,
    required double titleSize,
    bool center = false,
  }) {
    final texts = pw.Column(
      crossAxisAlignment: center
          ? pw.CrossAxisAlignment.center
          : pw.CrossAxisAlignment.start,
      children: [
        if (d.storeName.isNotEmpty)
          _txt(
            d.storeName,
            style: pw.TextStyle(
              fontSize: titleSize,
              fontWeight: pw.FontWeight.bold,
            ),
          ),
        pw.Text(
          'قائمة المنتجات',
          style: pw.TextStyle(
            fontSize: titleSize - 3,
            fontWeight: pw.FontWeight.bold,
            color: _gold,
          ),
        ),
        _parts([
          '${d.summary.products} منتج',
          d.dateText,
        ], pw.TextStyle(fontSize: titleSize - 6, color: PdfColors.grey700)),
      ],
    );
    if (center) {
      return pw.Column(
        children: [
          if (logo != null)
            pw.Image(logo, height: logoH, fit: pw.BoxFit.contain),
          pw.SizedBox(height: 4),
          texts,
        ],
      );
    }
    return pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.center,
      children: [
        if (logo != null) ...[
          pw.Image(logo, height: logoH, fit: pw.BoxFit.contain),
          pw.SizedBox(width: 12),
        ],
        pw.Expanded(child: texts),
      ],
    );
  }

  static pw.Page _sheetPage(
    ProductsExportDoc d,
    ReceiptPaper paper,
    pw.ThemeData theme,
    pw.ImageProvider? logo,
  ) {
    final small = paper == ReceiptPaper.a5;
    final fs = small ? 7.5 : 9.0;
    final format = PdfPageFormat(
      paper.widthMm * PdfPageFormat.mm,
      paper.sheetHeightMm! * PdfPageFormat.mm,
    );
    pw.Widget cell(String v, {bool bold = false, PdfColor? color}) =>
        pw.Container(
          alignment: pw.Alignment.centerRight,
          padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 3),
          child: _txt(
            v,
            style: pw.TextStyle(
              fontSize: fs,
              fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
              color: color,
            ),
          ),
        );
    final widths = <int, pw.TableColumnWidth>{
      0: const pw.FlexColumnWidth(3.2),
      1: const pw.FlexColumnWidth(1.5),
      2: const pw.FlexColumnWidth(1.5),
      3: const pw.FlexColumnWidth(1.3),
    };
    var c = 4;
    if (d.showBuy) widths[c++] = const pw.FlexColumnWidth(1.3);
    widths[c++] = const pw.FlexColumnWidth(1.3);
    widths[c] = const pw.FlexColumnWidth(1.2);
    final table = pw.Table(
      columnWidths: widths,
      border: const pw.TableBorder(
        horizontalInside: pw.BorderSide(color: PdfColors.grey300, width: .5),
        bottom: pw.BorderSide(color: PdfColors.grey400, width: .5),
      ),
      children: [
        pw.TableRow(
          repeat: true,
          decoration: const pw.BoxDecoration(color: _head),
          children: [for (final h in d.headers) cell(h, bold: true)],
        ),
        for (var i = 0; i < d.rows.length; i++)
          pw.TableRow(
            decoration: i.isOdd
                ? const pw.BoxDecoration(color: PdfColors.grey100)
                : null,
            children: [
              cell(d.rows[i].name, bold: true),
              cell(d.rows[i].category.isEmpty ? '—' : d.rows[i].category),
              cell(d.rows[i].brand.isEmpty ? '—' : d.rows[i].brand),
              cell(d.rows[i].place),
              if (d.showBuy) cell(_m(d.rows[i].buyPrice)),
              cell(_m(d.rows[i].sellPrice)),
              pw.Container(
                alignment: pw.Alignment.centerRight,
                padding: const pw.EdgeInsets.symmetric(
                  horizontal: 4,
                  vertical: 3,
                ),
                child: _qty(
                  d.rows[i],
                  pw.TextStyle(
                    fontSize: fs,
                    color: d.rows[i].tracked && d.rows[i].qty <= 0
                        ? PdfColors.red700
                        : null,
                  ),
                ),
              ),
            ],
          ),
      ],
    );
    return pw.MultiPage(
      pageFormat: format,
      margin: pw.EdgeInsets.all(small ? 16 : 24),
      textDirection: pw.TextDirection.rtl,
      theme: theme,
      footer: (ctx) => pw.Align(
        alignment: pw.Alignment.centerLeft,
        child: pw.Text(
          'صفحة ${ctx.pageNumber} من ${ctx.pagesCount}',
          style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey700),
        ),
      ),
      build: (ctx) => [
        _header(d, logo, logoH: small ? 40 : 54, titleSize: small ? 14 : 17),
        pw.SizedBox(height: 4),
        pw.Divider(color: _gold, thickness: 1),
        pw.SizedBox(height: 6),
        table,
        pw.SizedBox(height: 10),
        _summaryBox(d, fs + 1),
      ],
    );
  }

  static pw.Widget _summaryBox(ProductsExportDoc d, double fs) => pw.Container(
    padding: const pw.EdgeInsets.all(8),
    decoration: pw.BoxDecoration(
      border: pw.Border.all(color: _gold, width: .8),
      borderRadius: pw.BorderRadius.circular(6),
    ),
    child: pw.Column(
      children: [
        for (final l in summaryLines(d))
          pw.Padding(
            padding: const pw.EdgeInsets.symmetric(vertical: 1.5),
            child: pw.Row(
              children: [
                pw.Expanded(
                  child: pw.Text('${l[0]}', style: pw.TextStyle(fontSize: fs)),
                ),
                pw.Text(
                  l[0] == 'عدد المنتجات'
                      ? '${l[1]}'
                      : '${_m((l[1] as num).toDouble())} د.ع',
                  style: pw.TextStyle(
                    fontSize: fs,
                    fontWeight: pw.FontWeight.bold,
                  ),
                ),
              ],
            ),
          ),
      ],
    ),
  );

  /// لفافة حرارية: صفحة واحدة بطول المحتوى، لكل سطر بطاقة من سطرين.
  static pw.Page _rollPage(
    ProductsExportDoc d,
    ReceiptPaper paper,
    pw.ThemeData theme,
    pw.ImageProvider? logo,
  ) {
    final narrow = paper == ReceiptPaper.mm58;
    final fs = narrow ? 7.0 : 8.5;
    return pw.Page(
      pageFormat: PdfPageFormat(
        paper.widthMm * PdfPageFormat.mm,
        double.infinity,
        marginAll: 3 * PdfPageFormat.mm,
      ),
      textDirection: pw.TextDirection.rtl,
      theme: theme,
      build: (ctx) => pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          _header(
            d,
            logo,
            logoH: narrow ? 34 : 44,
            titleSize: narrow ? 11 : 13,
            center: true,
          ),
          pw.Divider(thickness: .8),
          for (final r in d.rows)
            pw.Container(
              padding: const pw.EdgeInsets.symmetric(vertical: 3),
              decoration: const pw.BoxDecoration(
                border: pw.Border(
                  bottom: pw.BorderSide(color: PdfColors.grey500, width: .4),
                ),
              ),
              child: pw.Column(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  _txt(
                    r.name,
                    style: pw.TextStyle(
                      fontSize: fs + 1,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                  _parts([
                    r.category,
                    r.brand,
                    r.place,
                  ], pw.TextStyle(fontSize: fs)),
                  _parts([
                    if (d.showBuy) 'شراء ${_m(r.buyPrice)}',
                    'بيع ${_m(r.sellPrice)}',
                    _qty(r, pw.TextStyle(fontSize: fs), label: 'الكمية'),
                  ], pw.TextStyle(fontSize: fs)),
                ],
              ),
            ),
          pw.SizedBox(height: 6),
          _summaryBox(d, fs),
          pw.SizedBox(height: 10),
        ],
      ),
    );
  }

  // ───────────────────────── الإخراج ─────────────────────────

  /// يشارك الملف، وعلى نظام بلا نافذة مشاركة يحفظه في التنزيلات.
  /// يرجع مسار الحفظ إن حُفظ، و`null` إن شورك.
  static Future<String?> share(
    ProductsExportDoc d,
    ProductsExportFormat f,
  ) async {
    final xlsx = f == ProductsExportFormat.xlsx;
    final bytes = xlsx ? buildXlsx(d) : await buildPdf(d);
    final name = '${d.fileStem}.${xlsx ? 'xlsx' : 'pdf'}';
    final mime = xlsx
        ? 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet'
        : 'application/pdf';
    final desktop =
        !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);
    if (!desktop) {
      try {
        await SharePlus.instance.share(
          ShareParams(
            files: [XFile.fromData(bytes, name: name, mimeType: mime)],
            fileNameOverrides: [name],
          ),
        );
        return null;
      } catch (e) {
        AppLogger.warn('ProductsExport', 'share failed, saving: $e');
      }
    }
    final dir =
        await getDownloadsDirectory() ??
        await getApplicationDocumentsDirectory();
    var f0 = File('${dir.path}${Platform.pathSeparator}$name');
    for (var i = 2; await f0.exists(); i++) {
      f0 = File(
        '${dir.path}${Platform.pathSeparator}${d.fileStem} ($i).${xlsx ? 'xlsx' : 'pdf'}',
      );
    }
    await f0.writeAsBytes(bytes);
    return f0.path;
  }

  /// يطبع على طابعة الجهاز بمقاس ورقها (إعدادات الطباعة). بلا طابعة
  /// مربوطة: نافذة الطباعة بورقة A4. يرجع رسالة خطأ أو `null`.
  static Future<String?> printDoc(ProductsExportDoc d) async {
    try {
      final settings = await PrintSettingsRepository.instance.load();
      final conn = await PrinterConnection.load(legacy: settings);
      final paper = conn.isConfigured ? conn.effectivePaper : ReceiptPaper.a4;
      final bytes = await buildPdf(d, paper: paper);
      if (conn.isConfigured && conn.isThermal) {
        final payload = await _escPos(bytes, paper);
        if (conn.type == PrinterType.bluetooth) {
          await BluetoothTransport.send(conn.btAddress, payload);
        } else {
          await ThermalNetworkPrinterService.instance.sendBytes(
            host: conn.lanHost,
            port: conn.lanPort,
            payload: payload,
            timeoutMs: 8000,
          );
        }
        return null;
      }
      await printing.Printing.layoutPdf(
        onLayout: (_) async => bytes,
        format: PdfPageFormat(
          paper.widthMm * PdfPageFormat.mm,
          paper.sheetHeightMm == null
              ? double.infinity
              : paper.sheetHeightMm! * PdfPageFormat.mm,
        ),
        name: 'قائمة المنتجات',
      );
      return null;
    } catch (e, st) {
      AppLogger.error('ProductsExport', 'print', e, st);
      final s = e.toString();
      if (s.contains('SocketException') || s.contains('Connection refused')) {
        return 'تعذر الوصول لطابعة الشبكة. تأكد أنها مشغّلة وعلى نفس الشبكة.';
      }
      return 'تعذرت الطباعة: $s';
    }
  }

  /// PDF اللفافة إلى نقاط الطابعة الحرارية (ESC/POS).
  static Future<Uint8List> _escPos(Uint8List pdf, ReceiptPaper paper) async {
    final dpi = paper.dots / (paper.widthMm / 25.4);
    final out = BytesBuilder(copy: false);
    await for (final page in printing.Printing.raster(pdf, dpi: dpi)) {
      final bmp = MonoBitmap.fromRgba(page.pixels, page.width, page.height);
      out.add(EscPosRaster.encode(bmp));
    }
    return out.toBytes();
  }
}
