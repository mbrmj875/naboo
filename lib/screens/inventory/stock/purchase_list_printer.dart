import 'dart:typed_data';

import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../../services/stock/purchase_costs_repository.dart';
import '../../../services/stock/purchase_list_repository.dart';
import '../../../utils/iraqi_currency_format.dart';
import '../../../utils/stock_qty_format.dart';

/// طباعة قائمة المشتريات (المرحلة 5): ورقة A4 بالأصناف بوحداتها، والمجموع،
/// والمصاريف وطريقة دفعها، والكلفة الواصلة لكل صنف.
abstract final class PurchaseListPrinter {
  static Future<void> printList(String listGid) async {
    final bytes = await buildPdf(listGid);
    if (bytes == null) return;
    await Printing.layoutPdf(onLayout: (_) async => bytes);
  }

  static Future<Uint8List?> buildPdf(String listGid) async {
    final repo = PurchaseListRepository.instance;
    final list = await repo.getList(listGid);
    if (list == null) return null;
    final lines = await repo.lines(listGid);
    final costs = await PurchaseCostsRepository.instance.costs(listGid);
    final pre = costs.where((c) => c.phase == 'pre').toList();
    final landed = pre.isEmpty
        ? const <String, double>{}
        : PurchaseCostsRepository.landedUnitCosts(lines, pre);

    Future<pw.Font> font(String p) async =>
        pw.Font.ttf(await rootBundle.load('assets/fonts/$p'));
    final ar = await font('NotoNaskhArabic-Regular.ttf');
    final arBold = await font('NotoNaskhArabic-Bold.ttf');
    final la = await font('Tajawal-Regular.ttf');
    final laBold = await font('Tajawal-Bold.ttf');

    final doc = pw.Document();
    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(24),
        textDirection: pw.TextDirection.rtl,
        theme: pw.ThemeData.withFont(
          base: ar,
          bold: arBold,
          fontFallback: [la, laBold],
        ),
        footer: (ctx) => pw.Align(
          alignment: pw.Alignment.centerLeft,
          child: pw.Text(
            'صفحة ${ctx.pageNumber} من ${ctx.pagesCount}',
            style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700),
          ),
        ),
        build: (ctx) => [
          ..._header(list),
          pw.SizedBox(height: 10),
          _linesTable(lines),
          pw.SizedBox(height: 8),
          _totals(list),
          if (costs.isNotEmpty) ...[
            pw.SizedBox(height: 14),
            _costsTable(costs),
          ],
          if (landed.isNotEmpty) ...[
            pw.SizedBox(height: 14),
            _landedTable(lines, landed),
          ],
        ],
      ),
    );
    return doc.save();
  }

  static String _m(double v) => IraqiCurrencyFormat.formatInt(v);

  static String _date(DateTime d) =>
      '${d.year}/${d.month.toString().padLeft(2, '0')}/${d.day.toString().padLeft(2, '0')}';

  static List<pw.Widget> _header(PurchaseList l) => [
        pw.Text(
          'قائمة مشتريات',
          style: pw.TextStyle(fontSize: 18, fontWeight: pw.FontWeight.bold),
        ),
        pw.SizedBox(height: 6),
        _kv('المورد', l.supplierName.trim().isEmpty ? '—' : l.supplierName),
        _kv('التاريخ', _date(l.listDate)),
        if ((l.theirRef ?? '').trim().isNotEmpty)
          _kv('فاتورة المورد', l.theirRef!.trim()),
        _kv('تدخل إلى', l.place.label),
        _kv('الحالة', l.isDraft ? 'مسودة' : 'مستلمة'),
        _kv('الدفع', l.payMode.label),
      ];

  static pw.Widget _kv(String k, String v) => pw.Padding(
        padding: const pw.EdgeInsets.symmetric(vertical: 1),
        child: pw.Row(
          children: [
            pw.SizedBox(
              width: 90,
              child: pw.Text(k,
                  style: const pw.TextStyle(color: PdfColors.grey700)),
            ),
            pw.Expanded(
              child: pw.Align(
                alignment: pw.Alignment.centerRight,
                child: _txt(v),
              ),
            ),
          ],
        ),
      );

  static final _arabic = RegExp(r'[\u0600-\u06FF]');

  /// نص بلا حروف عربية (اسم إنجليزي، تاريخ، رقم) يُكتب من اليسار، وإلا انقلب.
  static pw.Text _txt(String v, {pw.TextStyle? style}) => pw.Text(
        v,
        style: style,
        textDirection: _arabic.hasMatch(v)
            ? pw.TextDirection.rtl
            : pw.TextDirection.ltr,
      );

  static pw.Widget _table(List<String> head, List<List<String>> rows) {
    pw.Widget cell(String v, {bool bold = false}) => pw.Container(
          alignment: pw.Alignment.centerRight,
          padding: const pw.EdgeInsets.symmetric(horizontal: 5, vertical: 4),
          child: _txt(
            v,
            style: pw.TextStyle(
              fontSize: 10,
              fontWeight: bold ? pw.FontWeight.bold : pw.FontWeight.normal,
            ),
          ),
        );
    return pw.Table(
      border: pw.TableBorder.all(color: PdfColors.grey400, width: 0.5),
      children: [
        pw.TableRow(
          decoration: const pw.BoxDecoration(color: PdfColors.grey200),
          children: [for (final h in head) cell(h, bold: true)],
        ),
        for (final r in rows)
          pw.TableRow(children: [for (final v in r) cell(v)]),
      ],
    );
  }

  static pw.Widget _linesTable(List<PurchaseLine> lines) => _table(
        ['الصنف', 'الكمية', 'سعر الوحدة', 'المجموع'],
        [
          for (final l in lines)
            [
              l.name,
              '${StockQtyFormat.format(l.enteredQty)} ${l.enteredUnit}'
                  '${l.boughtByUnit ? ' · ${StockQtyFormat.format(l.qty)} ${l.unitLabel}' : ''}',
              _m(l.enteredCost),
              _m(l.lineTotal),
            ],
        ],
      );

  static pw.Widget _totals(PurchaseList l) => pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          _kv('ثمن البضاعة', _m(l.total)),
          if (l.costsTotal > 0) ...[
            _kv('المصاريف', _m(l.costsTotal)),
            _kv('المجموع مع المصاريف', _m(l.total + l.costsTotal)),
          ],
          if (l.paidAmount > 0) _kv('المدفوع للمورد', _m(l.paidAmount)),
        ],
      );

  static pw.Widget _costsTable(List<PurchaseCost> costs) => pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text('مصاريف القائمة',
              style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
          pw.SizedBox(height: 4),
          _table(
            ['النوع', 'المبلغ', 'الدفع', 'ملاحظة'],
            [
              for (final c in costs)
                [
                  c.deletedAt == null ? c.typeName : '${c.typeName} · محذوف',
                  _m(c.amount),
                  c.payMode == CostPayMode.account &&
                          (c.creditorName ?? '').trim().isNotEmpty
                      ? '${c.payMode.label}: ${c.creditorName}'
                      : c.payMode.label,
                  c.phase == 'pre'
                      ? (c.note ?? '')
                      : 'بعد الاستلام${(c.note ?? '').isEmpty ? '' : ' · ${c.note}'}',
                ],
            ],
          ),
        ],
      );

  static pw.Widget _landedTable(
    List<PurchaseLine> lines,
    Map<String, double> landed,
  ) =>
      pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text('الكلفة الواصلة',
              style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
          pw.SizedBox(height: 4),
          _table(
            ['الصنف', 'الشراء', 'الواصلة', 'البيع'],
            [
              for (final l in lines)
                if (landed[l.globalId] != null)
                  [
                    l.name,
                    '${_m(l.unitCost)} / ${l.unitLabel}',
                    '${_m(landed[l.globalId]!)} / ${l.unitLabel}',
                    l.sellPrice == null ? '—' : _m(l.sellPrice!),
                  ],
            ],
          ),
        ],
      );
}
