import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:intl/intl.dart' hide TextDirection;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import '../../models/expense.dart';
import '../../services/database_helper.dart';
import '../../verticals/oil_change/widgets/oil_change_form_theme.dart';

/// نافذة اختيار فترة تقرير المصروفات.
class _ReportRangeQuickOption {
  const _ReportRangeQuickOption({
    required this.label,
    required this.compute,
  });
  final String label;
  final DateTimeRange Function() compute;
}

class _ReportRangePickerDialog extends StatefulWidget {
  const _ReportRangePickerDialog({required this.initial, this.share = false});
  final DateTimeRange initial;

  /// للمشاركة بدل الطباعة: يتغير العنوان والزر فقط.
  final bool share;

  @override
  State<_ReportRangePickerDialog> createState() => _ReportRangePickerDialogState();
}

class _ReportRangePickerDialogState extends State<_ReportRangePickerDialog> {
  late DateTimeRange _range = widget.initial;

  DateTime get _today => DateTime(DateTime.now().year, DateTime.now().month, DateTime.now().day);

  List<_ReportRangeQuickOption> _options() => [
        _ReportRangeQuickOption(
          label: 'يومي',
          compute: () {
            final d = _today;
            return DateTimeRange(start: d, end: d);
          },
        ),
        _ReportRangeQuickOption(
          label: 'أسبوعي',
          compute: () {
            final end = _today;
            final start = end.subtract(const Duration(days: 6));
            return DateTimeRange(start: start, end: end);
          },
        ),
        _ReportRangeQuickOption(
          label: 'شهري',
          compute: () {
            final now = DateTime.now();
            return DateTimeRange(
              start: DateTime(now.year, now.month, 1),
              end: _today,
            );
          },
        ),
        _ReportRangeQuickOption(
          label: 'سنوي',
          compute: () {
            final now = DateTime.now();
            return DateTimeRange(
              start: DateTime(now.year, 1, 1),
              end: _today,
            );
          },
        ),
      ];

  Future<void> _pickCustom() async {
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2018),
      lastDate: _today,
      initialDateRange: _range,
      builder: (ctx, child) => Directionality(
        textDirection: TextDirection.rtl,
        child: child!,
      ),
    );
    if (picked != null) setState(() => _range = picked);
  }

  /// الخيار المظلَّل: ما يطابق الفترة الحالية من الخيارات الجاهزة، وإلا «مخصص».
  String get _selectedLabel {
    for (final o in _options()) {
      final r = o.compute();
      if (DateUtils.isSameDay(r.start, _range.start) &&
          DateUtils.isSameDay(r.end, _range.end)) {
        return o.label;
      }
    }
    return 'مخصص';
  }

  Widget _option(
    BuildContext context, {
    required String label,
    required IconData icon,
    required bool selected,
    required VoidCallback onTap,
    required double width,
  }) {
    final gold = OilChangeFormTheme.goldOf(context);
    final radius = OilChangeFormTheme.radiusOf(context);
    final text = OilChangeFormTheme.emphasisText(context);
    final sub = OilChangeFormTheme.secondaryText(context);
    return SizedBox(
      width: width,
      height: 48,
      child: Material(
        color: selected ? gold.withValues(alpha: 0.16) : Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(
            color: selected ? gold : gold.withValues(alpha: 0.35),
            width: selected ? 1.6 : 1,
          ),
        ),
        child: InkWell(
          borderRadius: radius,
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              children: [
                Icon(icon, size: 18, color: selected ? gold : sub),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: text,
                      fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                    ),
                  ),
                ),
                if (selected)
                  Icon(Icons.check_circle_rounded, size: 18, color: gold),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final dateFmt = DateFormat('yyyy/MM/dd', 'en');
    final gold = OilChangeFormTheme.goldOf(context);
    final radius = OilChangeFormTheme.radiusOf(context);
    final sub = OilChangeFormTheme.secondaryText(context);
    final text = OilChangeFormTheme.emphasisText(context);
    final selected = _selectedLabel;

    return Directionality(
      textDirection: TextDirection.rtl,
      child: AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: radius),
        title: Row(
          children: [
            Icon(
              widget.share ? Icons.picture_as_pdf_outlined : Icons.print_outlined,
              color: gold,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                widget.share ? 'مشاركة تقرير المصروفات' : 'طباعة تقرير المصروفات',
                style: TextStyle(
                  color: text,
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 420,
          child: LayoutBuilder(
            builder: (context, c) {
              final half = (c.maxWidth - 8) / 2;
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text('اختر فترة التقرير', style: TextStyle(color: sub)),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final opt in _options())
                        _option(
                          context,
                          label: opt.label,
                          icon: Icons.event_rounded,
                          selected: selected == opt.label,
                          width: half,
                          onTap: () => setState(() => _range = opt.compute()),
                        ),
                      _option(
                        context,
                        label: 'مخصص (من – إلى)',
                        icon: Icons.edit_calendar_rounded,
                        selected: selected == 'مخصص',
                        width: c.maxWidth,
                        onTap: _pickCustom,
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: gold.withValues(alpha: 0.08),
                      borderRadius: radius,
                      border: Border.all(color: gold.withValues(alpha: 0.35)),
                    ),
                    // يلتف السطر على الهاتف بدل أن يخرج من الإطار.
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.date_range_rounded, color: gold),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Wrap(
                            spacing: 6,
                            runSpacing: 2,
                            children: [
                              Text('الفترة:',
                                  style: TextStyle(
                                      color: sub, fontWeight: FontWeight.w700)),
                              Text('من', style: TextStyle(color: sub)),
                              Text(dateFmt.format(_range.start),
                                  textDirection: TextDirection.ltr,
                                  style: TextStyle(
                                      color: text, fontWeight: FontWeight.w800)),
                              Text('إلى', style: TextStyle(color: sub)),
                              Text(dateFmt.format(_range.end),
                                  textDirection: TextDirection.ltr,
                                  style: TextStyle(
                                      color: text, fontWeight: FontWeight.w800)),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            style: TextButton.styleFrom(foregroundColor: sub),
            child: const Text('إلغاء'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.of(context).pop(_range),
            style: FilledButton.styleFrom(
              backgroundColor: gold,
              foregroundColor: Colors.black,
              minimumSize: const Size(120, 46),
              shape: RoundedRectangleBorder(borderRadius: radius),
            ),
            icon: Icon(
              widget.share ? Icons.share_rounded : Icons.print_rounded,
              size: 18,
            ),
            label: Text(
              widget.share ? 'مشاركة' : 'طباعة',
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
    );
  }
}

Future<DateTimeRange?> showExpenseReportRangePicker(
  BuildContext context,
  DateTimeRange initial, {
  bool share = false,
}) {
  return showDialog<DateTimeRange>(
    context: context,
    builder: (_) => _ReportRangePickerDialog(initial: initial, share: share),
  );
}

/// مُولّد تقرير المصروفات (PDF) مع دعم RTL العربية.
class ExpenseReportPrinter {
  ExpenseReportPrinter._();

  static final _moneyFmt = NumberFormat('#,##0', 'en');
  static final _dateFmt = DateFormat('yyyy/MM/dd', 'en');

  static Future<pw.Font> _loadAsset(String path) async {
    final data = await rootBundle.load(path);
    return pw.Font.ttf(data);
  }

  static Future<void> show({
    required BuildContext context,
    required DateTime from,
    required DateTime to,
  }) async {
    final bytes = await buildPdf(from: from, to: to);
    await Printing.layoutPdf(onLayout: (_) async => bytes);
  }

  /// يشارك التقرير ملف PDF (واتساب وغيره) بدل نافذة الطباعة.
  static Future<void> share({
    required DateTime from,
    required DateTime to,
  }) async {
    final bytes = await buildPdf(from: from, to: to);
    await Printing.sharePdf(
      bytes: bytes,
      filename:
          'مصروفات ${_dateFmt.format(from).replaceAll('/', '-')} إلى ${_dateFmt.format(to).replaceAll('/', '-')}.pdf',
    );
  }

  static Future<Uint8List> buildPdf({
    required DateTime from,
    required DateTime to,
  }) async {
    final db = DatabaseHelper();

    // نعيد استخدام نفس استعلامات قاعدة البيانات الحالية للمصروفات.
    final rows = await db.getExpenses(
      from: from,
      to: to,
      status: 'all',
      limit: 10000,
    );
    final items = rows.map(ExpenseEntry.fromJoinedRow).toList();
    // المجموع = المدفوع فقط؛ المستحق سطر منفصل (خطة المصروفات م1).
    final paid = items
        .where((e) => e.status == ExpenseStatus.paid)
        .fold<double>(0, (a, b) => a + b.amount);
    final pending = items
        .where((e) => e.status != ExpenseStatus.paid)
        .fold<double>(0, (a, b) => a + b.amount);
    final total = paid;

    final byCategory = <String, List<ExpenseEntry>>{};
    for (final e in items) {
      byCategory.putIfAbsent(e.categoryName, () => <ExpenseEntry>[]).add(e);
    }
    final sortedCategoryKeys = byCategory.keys.toList()
      ..sort((a, b) => _paidOf(byCategory[b]!).compareTo(_paidOf(byCategory[a]!)));

    final arFont = await _loadAsset('assets/fonts/NotoNaskhArabic-Regular.ttf');
    final arBold = await _loadAsset('assets/fonts/NotoNaskhArabic-Bold.ttf');
    final latinFont = await _loadAsset('assets/fonts/Tajawal-Regular.ttf');
    final latinBold = await _loadAsset('assets/fonts/Tajawal-Bold.ttf');

    final doc = pw.Document();
    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(24),
        textDirection: pw.TextDirection.rtl,
        theme: pw.ThemeData.withFont(
          base: arFont,
          bold: arBold,
          fontFallback: [latinFont, latinBold],
        ),
        header: (ctx) => _pdfHeader(from, to),
        footer: (ctx) => _pdfFooter(ctx),
        build: (ctx) => [
          _pdfSummary(
            total: total,
            paid: paid,
            pending: pending,
            count: items.length,
            capitalized: items
                .where((e) => e.status == ExpenseStatus.paid)
                .fold<double>(0, (a, b) => a + b.capitalizedAmount),
          ),
          pw.SizedBox(height: 10),
          _pdfCategoryBreakdownTable(
            categoriesOrder: sortedCategoryKeys,
            byCategory: byCategory,
            total: total,
          ),
          pw.SizedBox(height: 14),
          ..._pdfCategoriesDetails(
            categoriesOrder: sortedCategoryKeys,
            byCategory: byCategory,
          ),
        ],
      ),
    );

    return doc.save();
  }

  static pw.Widget _pdfHeader(DateTime from, DateTime to) {
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.stretch,
      children: [
        pw.Center(
          child: pw.Text(
            'تقرير المصروفات',
            style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold),
          ),
        ),
        pw.SizedBox(height: 2),
        pw.Center(
          child: _mixedLine(
            ['الفترة: من', _dateFmt.format(from), 'إلى', _dateFmt.format(to)],
            const pw.TextStyle(fontSize: 10, color: PdfColors.grey700),
          ),
        ),
        pw.SizedBox(height: 6),
        pw.Divider(thickness: 0.6, color: PdfColors.grey500),
      ],
    );
  }

  static pw.Widget _pdfFooter(pw.Context ctx) {
    return pw.Padding(
      padding: const pw.EdgeInsets.only(top: 6),
      child: pw.Row(
        children: [
          _mixedLine(
            ['تم الإنشاء:', _dateFmt.format(DateTime.now())],
            const pw.TextStyle(fontSize: 9, color: PdfColors.grey600),
          ),
          pw.Spacer(),
          _mixedLine(
            ['صفحة', '${ctx.pageNumber}/${ctx.pagesCount}'],
            const pw.TextStyle(fontSize: 9, color: PdfColors.grey600),
          ),
        ],
      ),
    );
  }

  static pw.Widget _pdfSummary({
    required double total,
    required double paid,
    required double pending,
    required int count,
    double capitalized = 0,
  }) {
    pw.Widget box(String label, String value, {PdfColor? color}) {
      return pw.Expanded(
        child: pw.Container(
          padding: const pw.EdgeInsets.all(10),
          margin: const pw.EdgeInsets.symmetric(horizontal: 3),
          decoration: pw.BoxDecoration(
            color: PdfColors.grey100,
            borderRadius: pw.BorderRadius.circular(6),
          ),
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text(label,
                  style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey700)),
              pw.SizedBox(height: 3),
              pw.Text(
                value,
                textDirection: _dirFor(value, ltr: true),
                style: pw.TextStyle(
                  fontSize: 12,
                  fontWeight: pw.FontWeight.bold,
                  color: color,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return pw.Row(
      children: [
        // المجموع = المدفوع فقط، فلا تُكرَّر خانة «الإجمالي» بنفس الرقم.
        box('المدفوع', '${_moneyFmt.format(paid)} د.ع', color: PdfColors.indigo900),
        box('مستحق غير مدفوع', '${_moneyFmt.format(pending)} د.ع', color: PdfColors.amber900),
        if (capitalized > 0)
          box('منه في كلفة البضاعة', '${_moneyFmt.format(capitalized)} د.ع', color: PdfColors.green800),
        box('عدد العمليات', '$count'),
      ],
    );
  }

  static pw.Widget _pdfCategoryBreakdownTable({
    required List<String> categoriesOrder,
    required Map<String, List<ExpenseEntry>> byCategory,
    required double total,
  }) {
    // جدول PDF يُرسم من اليسار، فتُكتب الأعمدة معكوسة لتبدأ «الفئة» من اليمين
    // مثل جداول التفاصيل تحته.
    return pw.Table(
      border: pw.TableBorder.all(color: PdfColors.grey300, width: 0.4),
      columnWidths: {
        0: const pw.FlexColumnWidth(2),
        1: const pw.FlexColumnWidth(2),
        2: const pw.FlexColumnWidth(2),
        3: const pw.FlexColumnWidth(3),
      },
      children: [
        pw.TableRow(
          decoration: const pw.BoxDecoration(color: PdfColors.grey200),
          children: [
            _pdfCell('عدد العمليات', isHeader: true, ltr: true),
            _pdfCell('النسبة', isHeader: true, ltr: true),
            _pdfCell('المدفوع', isHeader: true, ltr: true),
            _pdfCell('الفئة', isHeader: true),
          ],
        ),
        for (final key in categoriesOrder)
          pw.TableRow(children: [
            _pdfCell('${byCategory[key]!.length}', ltr: true),
            _pdfCell(
              total <= 0
                  ? '0%'
                  : '${(_paidOf(byCategory[key]!) / total * 100).toStringAsFixed(1)}%',
              ltr: true,
            ),
            _pdfCell(
              '${_moneyFmt.format(_paidOf(byCategory[key]!))} د.ع',
              ltr: true,
            ),
            _pdfCell(key),
          ]),
      ],
    );
  }

  static List<pw.Widget> _pdfCategoriesDetails({
    required List<String> categoriesOrder,
    required Map<String, List<ExpenseEntry>> byCategory,
  }) {
    final widgets = <pw.Widget>[];
    for (final key in categoriesOrder) {
      final list = byCategory[key]!;
      widgets.add(
        pw.Padding(
          padding: const pw.EdgeInsets.only(top: 10, bottom: 4),
          child: pw.Text(
            key,
            style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold),
          ),
        ),
      );

      if (key == 'رواتب') {
        widgets.add(_pdfSalariesTable(list));
      } else if (key == 'مصاريف متنوعة') {
        widgets.add(_pdfMiscTableWithNotes(list));
      } else {
        widgets.add(_pdfStandardCategoryTable(list));
      }
    }
    return widgets;
  }

  static pw.Widget _pdfStandardCategoryTable(List<ExpenseEntry> list) {
    return pw.Table(
      border: pw.TableBorder.all(color: PdfColors.grey300, width: 0.4),
      columnWidths: {
        0: const pw.FlexColumnWidth(2),
        1: const pw.FlexColumnWidth(2),
        2: const pw.FlexColumnWidth(3),
      },
      children: [
        pw.TableRow(
          decoration: const pw.BoxDecoration(color: PdfColors.grey100),
          children: [
            _pdfCell('التاريخ', isHeader: true, ltr: true),
            _pdfCell('المبلغ', isHeader: true, ltr: true),
            _pdfCell('الوصف', isHeader: true),
          ],
        ),
        for (final e in list)
          pw.TableRow(children: [
            _pdfCell(_dateFmt.format(e.occurredAt), ltr: true),
            _pdfCell('${_moneyFmt.format(e.amount)} د.ع${e.status == ExpenseStatus.paid ? '' : ' • مستحق'}', ltr: true),
            _pdfCell(e.description.isEmpty ? '-' : e.description),
          ]),
      ],
    );
  }

  static pw.Widget _pdfSalariesTable(List<ExpenseEntry> list) {
    return pw.Table(
      border: pw.TableBorder.all(color: PdfColors.grey300, width: 0.4),
      columnWidths: {
        0: const pw.FlexColumnWidth(2.5),
        1: const pw.FlexColumnWidth(2),
        2: const pw.FlexColumnWidth(2),
        3: const pw.FlexColumnWidth(2.5),
      },
      children: [
        pw.TableRow(
          decoration: const pw.BoxDecoration(color: PdfColors.grey100),
          children: [
            _pdfCell('الموظف', isHeader: true),
            _pdfCell('التاريخ', isHeader: true, ltr: true),
            _pdfCell('المبلغ', isHeader: true, ltr: true),
            _pdfCell('الوصف', isHeader: true),
          ],
        ),
        for (final e in list)
          pw.TableRow(children: [
            _pdfCell(e.employeeName.isEmpty ? '-' : e.employeeName),
            _pdfCell(_dateFmt.format(e.occurredAt), ltr: true),
            _pdfCell('${_moneyFmt.format(e.amount)} د.ع${e.status == ExpenseStatus.paid ? '' : ' • مستحق'}', ltr: true),
            _pdfCell(e.description.isEmpty ? '-' : e.description),
          ]),
      ],
    );
  }

  static pw.Widget _pdfMiscTableWithNotes(List<ExpenseEntry> list) {
    return pw.Table(
      border: pw.TableBorder.all(color: PdfColors.grey300, width: 0.4),
      columnWidths: {
        0: const pw.FlexColumnWidth(2),
        1: const pw.FlexColumnWidth(2),
        2: const pw.FlexColumnWidth(6),
      },
      children: [
        pw.TableRow(
          decoration: const pw.BoxDecoration(color: PdfColors.grey100),
          children: [
            _pdfCell('التاريخ', isHeader: true, ltr: true),
            _pdfCell('المبلغ', isHeader: true, ltr: true),
            _pdfCell('سبب الصرف (تعليق)', isHeader: true),
          ],
        ),
        for (final e in list)
          pw.TableRow(children: [
            _pdfCell(_dateFmt.format(e.occurredAt), ltr: true),
            _pdfCell('${_moneyFmt.format(e.amount)} د.ع${e.status == ExpenseStatus.paid ? '' : ' • مستحق'}', ltr: true),
            _pdfCell(
              e.description.isEmpty
                  ? 'بدون تعليق - يُنصح بإضافة سبب الصرف.'
                  : e.description,
            ),
          ]),
      ],
    );
  }

  /// النص العربي يُرسم من اليمين دائماً، وإلا تتقطع حروفه (عناوين الأعمدة و«د.ع»).
  /// اتجاه اليسار يبقى للأرقام والتواريخ الخالصة فقط.
  static final _arabic = RegExp(r'[\u0600-\u06FF]');
  static pw.TextDirection _dirFor(String value, {required bool ltr}) =>
      ltr && !_arabic.hasMatch(value) ? pw.TextDirection.ltr : pw.TextDirection.rtl;

  /// المدفوع فقط من قائمة، فلا تتجاوز النسب 100% حين يكون في التصنيف مستحق.
  static double _paidOf(List<ExpenseEntry> list) => list
      .where((e) => e.status == ExpenseStatus.paid)
      .fold<double>(0, (s, e) => s + e.amount);

  /// سطر فيه عربي وأرقام: كل جزء نص مستقل، فلا تنقلب التواريخ داخل الجملة.
  static pw.Widget _mixedLine(List<String> parts, pw.TextStyle style) {
    return pw.Row(
      mainAxisSize: pw.MainAxisSize.min,
      children: [
        for (var i = 0; i < parts.length; i++) ...[
          if (i > 0) pw.SizedBox(width: 4),
          pw.Text(parts[i], style: style, textDirection: _dirFor(parts[i], ltr: true)),
        ],
      ],
    );
  }

  static pw.Widget _pdfCell(
    String value, {
    bool isHeader = false,
    bool ltr = false,
  }) {
    return pw.Padding(
      padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: pw.Text(
        value,
        textDirection: _dirFor(value, ltr: ltr),
        textAlign: pw.TextAlign.right,
        style: pw.TextStyle(
          fontSize: isHeader ? 10 : 9.5,
          fontWeight: isHeader ? pw.FontWeight.bold : pw.FontWeight.normal,
        ),
      ),
    );
  }
}
